#import "MSStatus.h"
#import "MSLogger.h"
#import "MsgSender.h"

@implementation MSStatus

+ (NSString *)sharedHome {
    static NSString *home = nil;
    if (home == nil) {
        home = NSHomeDirectory();
        // SpringBoard 给每个前台 App 的 $HOME 都是它的容器，签了 platform-application 也不会
        // 变回 /var/mobile。能读到 /var/mobile/Library 就说明没被沙盒挡住，直接走绝对路径，
        // 和独立的短信事件服务读写同一份文件。
        if ([home hasPrefix:@"/var/mobile/Containers"]
            && [[NSFileManager defaultManager] isReadableFileAtPath:@"/var/mobile/Library"]) {
            home = @"/var/mobile";
        }
    }
    return home;
}

+ (NSString *)directoryPath {
    NSString *dir = [[self sharedHome] stringByAppendingPathComponent:@"Library/Caches/MsgSender"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return dir;
}

+ (NSString *)statusFilePath {
    return [[self directoryPath] stringByAppendingPathComponent:@"status.json"];
}

+ (NSString *)logFilePath {
    return [[self sharedHome] stringByAppendingPathComponent:@"Library/Logs/MsgSender.log"];
}

+ (NSDictionary *)snapshot {
    NSData *data = [NSData dataWithContentsOfFile:[self statusFilePath]];
    if (data.length == 0) {
        return @{};
    }
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [json isKindOfClass:[NSDictionary class]] ? json : @{};
}

+ (void)mutate:(void (^)(NSMutableDictionary *status))block {
    if (block == nil) {
        return;
    }
    @synchronized(self) {
        NSMutableDictionary *status = [[self snapshot] mutableCopy];
        block(status);
        status[@"updatedAt"] = @((long long)[[NSDate date] timeIntervalSince1970]);

        NSError *jsonError = nil;
        NSData *data = [NSJSONSerialization dataWithJSONObject:status options:0 error:&jsonError];
        if (data == nil) {
            MSLogError(@"状态序列化失败: %@", jsonError.localizedDescription);
            return;
        }
        NSError *writeError = nil;
        [data writeToFile:[self statusFilePath] options:NSDataWritingAtomic error:&writeError];
        if (writeError) {
            MSLogError(@"写状态文件失败(%@): %@", [self statusFilePath], writeError.localizedDescription);
        }
    }
}

+ (void)merge:(NSDictionary<NSString *, id> *)values {
    if (values.count == 0) {
        return;
    }
    [self mutate:^(NSMutableDictionary *status) {
        [values enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
            if ([value isKindOfClass:[NSNull class]]) {
                [status removeObjectForKey:key];
            } else {
                status[key] = value;
            }
        }];
    }];
}

+ (void)claimWithMode:(NSString *)mode {
    [self merge:@{ @"mode": mode,
                   @"modePid": @((long long)[[NSProcessInfo processInfo] processIdentifier]),
                   @"modeSince": @((long long)[[NSDate date] timeIntervalSince1970]),
                   @"version": @(MS_PACKAGE_VERSION) }];
}

#pragma mark - 事件计数

/// sentToday/failToday 只在同一天内累加；进程可能一直跑着跨过午夜，所以每次都要比对日期
+ (void)rollDayIfNeeded:(NSMutableDictionary *)status {
    static NSDateFormatter *fmt = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fmt = [[NSDateFormatter alloc] init];
        fmt.dateFormat = @"yyyy-MM-dd";
    });
    NSString *today = [fmt stringFromDate:[NSDate date]];
    if (![status[@"day"] isEqual:today]) {
        status[@"day"] = today;
        status[@"sentToday"] = @0;
        status[@"failToday"] = @0;
    }
    if (status[@"sentTotal"] == nil) {
        status[@"sentTotal"] = @0;
        status[@"failTotal"] = @0;
    }
}

+ (void)recordSendSuccessWithTitle:(NSString *)title detail:(NSString *)detail {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSString *brief = nil;
    if (detail.length > 160) {
        brief = [[detail substringToIndex:160] stringByAppendingString:@"…"];
    } else {
        brief = detail;
    }
    [self mutate:^(NSMutableDictionary *status) {
        [self rollDayIfNeeded:status];
        status[@"sentToday"] = @([status[@"sentToday"] longLongValue] + 1);
        status[@"sentTotal"] = @([status[@"sentTotal"] longLongValue] + 1);
        status[@"lastSentAt"] = @((long long)now);
        if (title.length) {
            status[@"lastSentTitle"] = title;
        }
        if (brief.length) {
            status[@"lastSentDetail"] = brief;
        }
        [status removeObjectForKey:@"lastError"];
    }];
}

+ (void)recordSendFailure:(NSString *)reason {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    [self mutate:^(NSMutableDictionary *status) {
        [self rollDayIfNeeded:status];
        status[@"failToday"] = @([status[@"failToday"] longLongValue] + 1);
        status[@"failTotal"] = @([status[@"failTotal"] longLongValue] + 1);
        status[@"lastFailAt"] = @((long long)now);
        status[@"lastError"] = reason ?: @"未知错误";
    }];
}

#pragma mark - 文案

+ (NSString *)sinceText:(NSTimeInterval)epoch {
    if (epoch <= 0) {
        return @"从未";
    }
    NSTimeInterval dt = [[NSDate date] timeIntervalSince1970] - epoch;
    if (dt < 0) {
        dt = 0;
    }
    if (dt < 60) {
        return [NSString stringWithFormat:@"%.0f 秒前", dt];
    }
    if (dt < 3600) {
        return [NSString stringWithFormat:@"%d 分钟前", (int)(dt / 60)];
    }
    if (dt < 86400) {
        return [NSString stringWithFormat:@"%.1f 小时前", dt / 3600.0];
    }
    return [NSString stringWithFormat:@"%.1f 天前", dt / 86400.0];
}

+ (NSString *)timeText:(NSTimeInterval)epoch {
    if (epoch <= 0) {
        return @"—";
    }
    static NSDateFormatter *fmt = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fmt = [[NSDateFormatter alloc] init];
        fmt.dateFormat = @"MM-dd HH:mm:ss";
    });
    return [fmt stringFromDate:[NSDate dateWithTimeIntervalSince1970:epoch]];
}

@end
