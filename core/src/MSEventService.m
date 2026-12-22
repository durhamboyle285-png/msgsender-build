#import "MSEventService.h"
#import "MSConfig.h"
#import "MSMessage.h"
#import "MSValueReader.h"
#import "MSLogger.h"
#import "MSStatus.h"
#import <sqlite3.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <dlfcn.h>

static NSString *const MSEventMode = @"sms.db 文件事件（无轮询）";

// IOKit exposes these functions on iOS, but the public iPhone SDK omits their headers.
typedef int (*MSAssertionCreate)(CFStringRef, uint32_t, CFStringRef, uint32_t *);
typedef int (*MSAssertionRelease)(uint32_t);

@interface MSEventService () {
    NSString *_databasePath;
    NSString *_statePath;
    dispatch_queue_t _queue;
    NSMutableDictionary<NSString *, dispatch_source_t> *_watches;
    NSMutableDictionary<NSString *, NSString *> *_inodes;
    NSMutableArray<NSDictionary *> *_outbox;
    int64_t _cursor;
    BOOL _hasCursor;
    BOOL _scanScheduled;
    BOOL _sending;
    BOOL _retryScheduled;
    BOOL _started;
    BOOL _stopped;
    NSUInteger _scanAttempt;
    NSUInteger _sendAttempt;
    MSEventSender _sender;
    uint32_t _powerAssertion;
    MSAssertionCreate _createAssertion;
    MSAssertionRelease _releaseAssertion;
    NSUInteger _powerGeneration;
}
@end

@implementation MSEventService

- (instancetype)initWithDatabasePath:(NSString *)databasePath statePath:(NSString *)statePath
                              sender:(MSEventSender)sender {
    if ((self = [super init])) {
        _databasePath = [databasePath copy];
        _statePath = [statePath copy];
        _sender = [sender copy];
        _configurationProvider = ^{ return [MSConfig current]; };
        _reportStatus = YES;
        _queue = dispatch_queue_create("com.msgsender.events", DISPATCH_QUEUE_SERIAL);
        _watches = [NSMutableDictionary dictionary];
        _inodes = [NSMutableDictionary dictionary];
        _outbox = [NSMutableArray array];
        NSDictionary *state = [NSDictionary dictionaryWithContentsOfFile:_statePath];
        _hasCursor = [state[@"cursor"] isKindOfClass:[NSNumber class]];
        _cursor = [state[@"cursor"] longLongValue];
        if ([state[@"outbox"] isKindOfClass:[NSArray class]]) {
            for (NSDictionary *entry in state[@"outbox"]) {
                if ([entry isKindOfClass:[NSDictionary class]] &&
                    [entry[@"body"] isKindOfClass:[NSString class]] &&
                    [entry[@"title"] isKindOfClass:[NSString class]]) {
                    [_outbox addObject:entry];
                }
            }
        }
        if (!_hasCursor) {
            NSString *legacyPath = [[statePath stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"pending.json"];
            NSData *legacy = [NSData dataWithContentsOfFile:legacyPath];
            id entries = legacy ? [NSJSONSerialization JSONObjectWithData:legacy options:0 error:nil] : nil;
            if ([entries isKindOfClass:[NSArray class]]) {
                for (NSDictionary *entry in entries) {
                    if ([entry isKindOfClass:[NSDictionary class]] && [entry[@"body"] isKindOfClass:[NSString class]]) {
                        [_outbox addObject:@{ @"body": entry[@"body"], @"title": entry[@"title"] ?: @"MsgSender 重试" }];
                    }
                }
            }
        }
        void *iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
        _createAssertion = (MSAssertionCreate)dlsym(iokit ?: RTLD_DEFAULT, "IOPMAssertionCreateWithName");
        _releaseAssertion = (MSAssertionRelease)dlsym(iokit ?: RTLD_DEFAULT, "IOPMAssertionRelease");
    }
    return self;
}

- (void)start {
    if (_started) return;
    _started = YES;
    __weak typeof(self) weakSelf = self;
    [MSConfig addChangeObserver:^{
        typeof(self) self = weakSelf;
        if (!self) return;
        dispatch_async(self->_queue, ^{
            if (!self->_stopped) {
                [self scheduleScanAfter:0 attempt:0];
                [self drainOutbox];
            }
        });
    }];
    dispatch_async(_queue, ^{
        if (self.reportStatus) [MSStatus claimWithMode:MSEventMode];
        [self recordStatus:@{ @"lastTickAt": [NSNull null], @"lastScanned": [NSNull null],
                               @"hooksReport": [NSNull null], @"lastHeartbeatAt": [NSNull null],
                               @"powerAssertionAvailable": @(self->_createAssertion != NULL && self->_releaseAssertion != NULL) }];
        [self refreshWatches];
        // Attach BEFORE taking the initial snapshot: an arrival during startup is not missed.
        [self scheduleScanAfter:0 attempt:0];
    });
}

- (void)stop {
    dispatch_sync(_queue, ^{
        self->_stopped = YES;
        for (dispatch_source_t source in self->_watches.allValues) dispatch_source_cancel(source);
        [self->_watches removeAllObjects];
        [self releasePower];
    });
}

- (void)recordStatus:(NSDictionary *)values {
    if (self.reportStatus) [MSStatus merge:values];
}

- (void)holdPowerBriefly {
    if (_powerAssertion || !_createAssertion || !_releaseAssertion) return;
    uint32_t assertion = 0;
    int rc = _createAssertion(CFSTR("PreventUserIdleSystemSleep"), 255,
                             CFSTR("MsgSender incoming SMS delivery"), &assertion);
    if (rc != 0) {
        [self recordStatus:@{ @"powerAssertionError": @(rc) }];
        return;
    }
    _powerAssertion = assertion;
    NSUInteger generation = ++_powerGeneration;
    // Never keep the phone awake indefinitely for an unreachable webhook.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_SEC), _queue, ^{
        if (generation == self->_powerGeneration) [self releasePower];
    });
}

- (void)releasePower {
    if (_powerAssertion) _releaseAssertion(_powerAssertion);
    _powerAssertion = 0;
    _powerGeneration++;
}

- (void)refreshWatches {
    // Do NOT watch -shm: our own SQLite readers update reader marks there.
    NSArray *paths = @[ [_databasePath stringByDeletingLastPathComponent], _databasePath,
                        [_databasePath stringByAppendingString:@"-wal"] ];
    NSMutableDictionary *errors = [NSMutableDictionary dictionary];
    for (NSString *path in paths) {
        struct stat st;
        int statRC = stat(path.fileSystemRepresentation, &st);
        int statError = statRC == 0 ? 0 : errno;
        NSString *inode = statRC == 0
            ? [NSString stringWithFormat:@"%llu:%llu", (unsigned long long)st.st_dev,
                                                     (unsigned long long)st.st_ino] : nil;
        if (inode && [inode isEqualToString:_inodes[path]]) continue;
        dispatch_source_t old = _watches[path];
        if (old) dispatch_source_cancel(old);
        [_watches removeObjectForKey:path];
        [_inodes removeObjectForKey:path];
        if (!inode) {
            // A missing WAL is normal; inaccessible SMS storage is not.
            if (statError != ENOENT) errors[path.lastPathComponent] = @(statError);
            continue; // Directory watch notices subsequent DB / WAL creation.
        }
        int fd = open(path.fileSystemRepresentation, O_EVTONLY | O_CLOEXEC);
        if (fd < 0) {
            errors[path.lastPathComponent] = @(errno);
            MSLogError(@"监听文件失败 %@ errno=%d", path, errno);
            continue;
        }
        unsigned long mask = DISPATCH_VNODE_WRITE | DISPATCH_VNODE_EXTEND | DISPATCH_VNODE_ATTRIB |
                             DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_REVOKE;
        dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, fd, mask, _queue);
        __weak typeof(self) weakSelf = self;
        dispatch_source_set_event_handler(source, ^{
            typeof(self) self = weakSelf;
            if (!self || self->_stopped) return;
            [self holdPowerBriefly];
            [self refreshWatches]; // Rebind after checkpoint, unlink, rename, DB replacement.
            [self recordStatus:@{ @"lastEventAt": @((long long)[NSDate date].timeIntervalSince1970),
                                @"lastEventFile": path.lastPathComponent }];
            [self scheduleScanAfter:0.15 attempt:0];
        });
        dispatch_source_set_cancel_handler(source, ^{ close(fd); });
        _watches[path] = source;
        _inodes[path] = inode;
        dispatch_resume(source);
    }
    [self recordStatus:@{ @"watchCount": @(_watches.count),
                          @"watchErrors": errors.count ? errors : (id)[NSNull null] }];
}

- (BOOL)persist {
    NSError *error = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:
                   @{ @"cursor": @(_cursor), @"outbox": _outbox, @"schema": @1 }
                   format:NSPropertyListBinaryFormat_v1_0 options:0 error:&error];
    BOOL ok = data && [data writeToFile:_statePath options:NSDataWritingAtomic error:&error];
    if (!ok) MSLogError(@"无法保存事件状态，停止推进/发送: %@", error.localizedDescription);
    return ok;
}

- (void)scheduleScanAfter:(NSTimeInterval)delay attempt:(NSUInteger)attempt {
    if (_scanScheduled) return;
    _scanScheduled = YES;
    _scanAttempt = attempt;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), _queue, ^{
        self->_scanScheduled = NO;
        if (self->_stopped) return;
        @autoreleasepool {
            [self scan];
        }
    });
}

- (void)scan {
    // Startup/unlock retries must also recover watches that could not be attached earlier.
    [self refreshWatches];
    [self holdPowerBriefly];
    sqlite3 *db = NULL;
    sqlite3_stmt *stmt = NULL;
    int rc = sqlite3_open_v2(_databasePath.fileSystemRepresentation, &db,
                            SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, NULL);
    int openError = rc == SQLITE_OK ? 0 : errno;
    int64_t latest = -1;
    if (rc == SQLITE_OK) {
        sqlite3_busy_timeout(db, 250);
        rc = sqlite3_prepare_v2(db, "SELECT IFNULL(MAX(ROWID),0) FROM message", -1, &stmt, NULL);
        if (rc == SQLITE_OK) {
            rc = sqlite3_step(stmt);
            if (rc == SQLITE_ROW) latest = sqlite3_column_int64(stmt, 0);
        }
        sqlite3_finalize(stmt);
        stmt = NULL;
    }
    if (latest < 0) {
        NSString *detail = [NSString stringWithFormat:@"SQLite rc=%d errno=%d: %@", rc,
                            openError, db ? @(sqlite3_errmsg(db)) : @"open failed"];
        MSLogError(@"短信库暂不可读 %@", detail);
        if (db) sqlite3_close(db);
        [self recordStatus:@{ @"dbReadable": @NO, @"lastDbError": detail }];
        [self retryScan];
        return;
    }
    [self recordStatus:@{ @"dbReadable": @YES, @"latestRowId": @(latest) }];
    if (!_hasCursor || latest < _cursor) {
        // First installation (or a replaced DB) skips history. Existing outbox is preserved.
        int64_t previous = _cursor;
        _cursor = latest;
        if (![self persist]) {
            _cursor = previous;
            sqlite3_close(db);
            [self retryScan];
            return;
        }
        _hasCursor = YES;
        MSLog(@"事件监听初始化至 #%lld，不转发此前历史", _cursor);
    }

    const char *sql = "SELECT m.ROWID,m.guid,m.text,m.date,m.is_from_me,m.service,"
                      "IFNULL(h.id,''),(SELECT COUNT(*) FROM message_attachment_join a WHERE a.message_id=m.ROWID),"
                      "IFNULL((SELECT c.display_name FROM chat c JOIN chat_message_join j ON j.chat_id=c.ROWID "
                      "WHERE j.message_id=m.ROWID LIMIT 1),'') "
                      "FROM message m LEFT JOIN handle h ON h.ROWID=m.handle_id WHERE m.ROWID>? ORDER BY m.ROWID LIMIT 100";
    rc = sqlite3_prepare_v2(db, sql, -1, &stmt, NULL);
    if (rc != SQLITE_OK) {
        MSLogError(@"短信查询失败 %@", @(sqlite3_errmsg(db)));
        [self recordStatus:@{ @"dbReadable": @NO, @"lastDbError": @(sqlite3_errmsg(db)) }];
        sqlite3_close(db);
        [self retryScan];
        return;
    }
    sqlite3_bind_int64(stmt, 1, _cursor);
    NSMutableArray *entries = [NSMutableArray array];
    int64_t nextCursor = _cursor;
    NSUInteger scanned = 0;
    MSConfig *cfg = self.configurationProvider();
    while ((rc = sqlite3_step(stmt)) == SQLITE_ROW) {
        MSMessage *msg = [[MSMessage alloc] init];
        msg.rowId = sqlite3_column_int64(stmt, 0);
        msg.guid = [self text:stmt column:1];
        msg.text = [self text:stmt column:2];
        msg.date = MSDateFromNumericValue(sqlite3_column_int64(stmt, 3));
        msg.fromMe = sqlite3_column_int(stmt, 4) != 0;
        msg.service = [self text:stmt column:5] ?: @"SMS";
        msg.senderAddress = [self text:stmt column:6];
        msg.attachmentCount = (NSUInteger)MAX(0, sqlite3_column_int64(stmt, 7));
        msg.groupName = cfg.includeGroupName ? [self text:stmt column:8] : nil;
        msg.source = @"vnode";
        nextCursor = msg.rowId;
        scanned++;
        if (cfg.enabled && [msg isSendable] &&
            [cfg shouldSendText:msg.text senderKey:msg.senderMatchKey service:msg.service fromMe:msg.fromMe note:nil]) {
            [entries addObject:@{ @"rowId": @(msg.rowId), @"body": [msg feishuTextWithConfig:cfg],
                                   @"title": [msg feishuCardTitleWithConfig:cfg] }];
        }
    }
    sqlite3_finalize(stmt);
    sqlite3_close(db);
    if (rc != SQLITE_DONE) {
        // A failed/partial read must never advance the durable cursor.
        MSLogError(@"短信读取未完成 rc=%d，保留原水位线", rc);
        [self recordStatus:@{ @"dbReadable": @NO, @"lastDbError": @(rc) }];
        [self retryScan];
        return;
    }
    int64_t previous = _cursor;
    NSUInteger oldCount = _outbox.count;
    _cursor = nextCursor;
    [_outbox addObjectsFromArray:entries];
    if (![self persist]) {
        _cursor = previous;
        [_outbox removeObjectsInRange:NSMakeRange(oldCount, _outbox.count - oldCount)];
        [self retryScan];
        return;
    }
    [self recordStatus:@{ @"watermark": @(_cursor), @"pending": @(_outbox.count),
                           @"dbReadable": @YES, @"lastDbError": [NSNull null] }];
    if (scanned) MSLog(@"文件事件读取 %lu 条，新入队 %lu 条，水位线 #%lld",
                       (unsigned long)scanned, (unsigned long)entries.count, _cursor);
    [self drainOutbox];
    if (scanned == 100) [self scheduleScanAfter:0 attempt:0];
    // A vnode WRITE can arrive just before the WAL commit frame. A single settling read
    // covers that race; retries are bounded and exist only as part of this event burst.
    else if (_scanAttempt == 0) [self scheduleScanAfter:0.35 attempt:1];
}

- (NSString *)text:(sqlite3_stmt *)stmt column:(int)column {
    const unsigned char *value = sqlite3_column_text(stmt, column);
    return value ? [NSString stringWithUTF8String:(const char *)value] : nil;
}

- (void)retryScan {
    if (_scanAttempt < 5) {
        [self scheduleScanAfter:MIN(8.0, (double)(1 << _scanAttempt)) attempt:_scanAttempt + 1];
    } else {
        MSLogError(@"本次文件事件读库重试耗尽，等待下一次文件事件/解锁/配置变化");
        [self releasePower];
    }
}

- (void)drainOutbox {
    if (_stopped || _sending || _retryScheduled) return;
    MSConfig *cfg = self.configurationProvider();
    if (!cfg.enabled || !cfg.webhookURL.length || !_outbox.count) {
        [self releasePower];
        return;
    }
    // Persist before every attempt, including retries after a previous disk failure.
    if (![self persist]) { [self scheduleSendRetry]; return; }
    [self holdPowerBriefly];
    _sending = YES;
    NSDictionary *entry = _outbox.firstObject;
    _sender(entry[@"body"], entry[@"title"], ^(NSError *error) {
        dispatch_async(self->_queue, ^{
            self->_sending = NO;
            if (self->_stopped) return;
            if (error) {
                MSLogError(@"事件队列发送失败，保留 #%@: %@", entry[@"rowId"], error.localizedDescription);
                [self scheduleSendRetry];
                return;
            }
            [self->_outbox removeObjectAtIndex:0];
            if (![self persist]) {
                [self->_outbox insertObject:entry atIndex:0];
                [self scheduleSendRetry];
                return;
            }
            self->_sendAttempt = 0;
            [self recordStatus:@{ @"pending": @(self->_outbox.count) }];
            [self drainOutbox];
        });
    });
}

- (void)scheduleSendRetry {
    if (_retryScheduled) return;
    _retryScheduled = YES;
    // Only a nonempty outbox has a retry timer. No timer reads the SMS database.
    NSTimeInterval delay = MIN(300.0, 5.0 * (1 << MIN(_sendAttempt++, (NSUInteger)6)));
    [self releasePower];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), _queue, ^{
        self->_retryScheduled = NO;
        [self drainOutbox];
    });
}
@end
