// Temporary WAL database + fake transport; no real SMS, preferences, status or webhook.
#import "MSEventService.h"
#import "MSConfig.h"
#import <sqlite3.h>
#import <stdio.h>
void MSRunMessageSelfTests(void);

@interface MSEventTestConfig : MSConfig
@end
@implementation MSEventTestConfig
- (BOOL)enabled { return YES; }
- (NSString *)webhookURL { return @"https://invalid.test/self-test"; }
- (BOOL)includeBody { return YES; }
- (NSInteger)maxTextLength { return 2000; }
- (BOOL)includeGroupName { return YES; }
- (BOOL)shouldSendText:(NSString *)text senderKey:(NSString *)key service:(NSString *)service
               fromMe:(BOOL)fromMe note:(NSString **)reason { return !fromMe; }
@end

static void MSEventTestSQL(sqlite3 *db, const char *sql) {
    // The fixture's writer can race a real vnode-triggered reader during WAL re-creation.
    // Wait for that short read instead of failing a correct service with SQLITE_BUSY.
    sqlite3_busy_timeout(db, 3000);
    char *error = NULL;
    if (sqlite3_exec(db, sql, NULL, NULL, &error) != SQLITE_OK) {
        fprintf(stderr, "SELF-TEST SQL failure: %s\n", error);
        sqlite3_free(error);
        exit(1);
    }
}

int MSEventRunSelfTest(void) {
    MSRunMessageSelfTests();
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                     [@"msgsender-selftest-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *dbPath = [dir stringByAppendingPathComponent:@"sms.db"];
    NSString *statePath = [dir stringByAppendingPathComponent:@"events.plist"];
    __block sqlite3 *db = NULL;
    sqlite3_open(dbPath.fileSystemRepresentation, &db);
    MSEventTestSQL(db, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;"
                "CREATE TABLE message(guid TEXT,text TEXT,date INTEGER,is_from_me INTEGER,service TEXT,handle_id INTEGER);"
                "CREATE TABLE handle(id TEXT); INSERT INTO handle VALUES('test-sender');"
                "CREATE TABLE message_attachment_join(message_id INTEGER,attachment_id INTEGER);"
                "CREATE TABLE chat(display_name TEXT); CREATE TABLE chat_message_join(chat_id INTEGER,message_id INTEGER);"
                "INSERT INTO message VALUES('history','history',800000000,0,'SMS',1);");
    __block NSUInteger sent = 0;
    __block BOOL fail = NO;
    __block NSUInteger failures = 0;
    MSEventSender transport = ^(NSString *body, NSString *title, void (^done)(NSError *)) {
        if (fail) {
            failures++;
            done([NSError errorWithDomain:@"MSEventSelfTest" code:1 userInfo:nil]);
        } else {
            sent++;
            done(nil);
        }
    };
    MSEventTestConfig *config = [[MSEventTestConfig alloc] init];
    MSEventService *(^newService)(void) = ^{
        MSEventService *s = [[MSEventService alloc] initWithDatabasePath:dbPath statePath:statePath sender:transport];
        s.reportStatus = NO;
        s.configurationProvider = ^{ return config; };
        [s start];
        return s;
    };
    __block MSEventService *service = newService();
    void (^check)(BOOL, const char *) = ^(BOOL condition, const char *name) {
        printf("%s: %s\n", condition ? "PASS" : "FAIL", name);
        fflush(stdout);
        if (!condition) exit(1);
    };
    NSDictionary *(^state)(void) = ^{ return [NSDictionary dictionaryWithContentsOfFile:statePath]; };
    void (^later)(double, dispatch_block_t) = ^(double seconds, dispatch_block_t block) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
    };
    later(1, ^{
        check(sent == 0 && [state()[@"cursor"] integerValue] == 1, "first start skips history");
        MSEventTestSQL(db, "INSERT INTO message VALUES('new','vnode arrival',800000001,0,'SMS',1);");
        later(1, ^{
            check(sent == 1 && [state()[@"cursor"] integerValue] == 2, "committed WAL write sends immediately");
            MSEventTestSQL(db, "BEGIN IMMEDIATE; INSERT INTO message VALUES('tx','not committed',800000002,0,'SMS',1);");
            later(0.7, ^{
                check(sent == 1 && [state()[@"cursor"] integerValue] == 2, "uncommitted transaction does not advance cursor");
                MSEventTestSQL(db, "COMMIT; PRAGMA wal_checkpoint(TRUNCATE);");
                later(1, ^{
                    check(sent == 2, "commit after earlier file event is delivered once");
                    sqlite3_close(db);
                    sqlite3_open(dbPath.fileSystemRepresentation, &db);
                    MSEventTestSQL(db, "PRAGMA journal_mode=WAL; INSERT INTO message VALUES('rotated','new WAL inode',800000003,0,'SMS',1);");
                    later(1, ^{
                        check(sent == 3, "deleted and recreated WAL is reattached");
                        fail = YES;
                        MSEventTestSQL(db, "INSERT INTO message VALUES('offline','durable pending',800000004,0,'SMS',1);");
                        later(1, ^{
                            check(failures > 0 && [state()[@"cursor"] integerValue] == 5 &&
                                  [state()[@"outbox"] count] == 1, "failure preserves durable outbox and cursor together");
                            [service stop];
                            fail = NO;
                            MSEventTestSQL(db, "INSERT INTO message VALUES('stopped','arrived while stopped',800000005,0,'SMS',1);"
                                        "INSERT INTO message VALUES('outgoing','filtered outgoing',800000006,1,'SMS',1);");
                            service = newService();
                            later(1, ^{
                                check(sent == 5 && [state()[@"cursor"] integerValue] == 7 &&
                                      [state()[@"outbox"] count] == 0, "restart restores delivery, catches up and filters outgoing");
                                MSEventTestSQL(db, "PRAGMA wal_checkpoint(TRUNCATE);");
                                later(1, ^{
                                    check(sent == 5, "duplicate file events do not resend messages");
                                    [service stop];
                                    sqlite3_close(db);
                                    // Simulate unavailable SMS storage at startup. A bounded retry
                                    // must attach watches as well as recover the initial DB read.
                                    NSString *recoveryDB = [dir stringByAppendingPathComponent:@"unavailable/SMS/sms.db"];
                                    NSString *recoveryState = [dir stringByAppendingPathComponent:@"recovery.plist"];
                                    __block NSUInteger recoveredSent = 0;
                                    MSEventService *recovery = [[MSEventService alloc]
                                        initWithDatabasePath:recoveryDB statePath:recoveryState
                                        sender:^(NSString *body, NSString *title, void (^done)(NSError *)) {
                                            recoveredSent++;
                                            done(nil);
                                        }];
                                    recovery.reportStatus = NO;
                                    recovery.configurationProvider = ^{ return config; };
                                    [recovery start];
                                    later(0.2, ^{
                                        [[NSFileManager defaultManager] createDirectoryAtPath:
                                            recoveryDB.stringByDeletingLastPathComponent
                                            withIntermediateDirectories:YES attributes:nil error:nil];
                                        __block sqlite3 *writer = NULL;
                                        sqlite3_open(recoveryDB.fileSystemRepresentation, &writer);
                                        MSEventTestSQL(writer, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;"
                                            "CREATE TABLE message(guid TEXT,text TEXT,date INTEGER,is_from_me INTEGER,service TEXT,handle_id INTEGER);"
                                            "CREATE TABLE handle(id TEXT); INSERT INTO handle VALUES('test-sender');"
                                            "CREATE TABLE message_attachment_join(message_id INTEGER,attachment_id INTEGER);"
                                            "CREATE TABLE chat(display_name TEXT); CREATE TABLE chat_message_join(chat_id INTEGER,message_id INTEGER);");
                                        later(1.5, ^{
                                            check([NSDictionary dictionaryWithContentsOfFile:recoveryState] != nil,
                                                  "bounded retry recovers unavailable startup storage");
                                            MSEventTestSQL(writer, "INSERT INTO message VALUES('recovered','watch restored',800000008,0,'SMS',1);");
                                            later(1, ^{
                                                check(recoveredSent == 1, "recovered storage reattaches watches for subsequent arrivals");
                                                [recovery stop];
                                                sqlite3_close(writer);
                                                [[NSFileManager defaultManager] removeItemAtPath:dir error:nil];
                                                printf("All vnode integration tests passed (no webhook used).\n");
                                                exit(0);
                                            });
                                        });
                                    });
                                });
                            });
                        });
                    });
                });
            });
        });
    });
    later(30, ^{ check(NO, "integration test timeout"); });
    CFRunLoopRun();
    return 1;
}
