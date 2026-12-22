#import "MSConfig.h"
#import "MSLogger.h"

#import <CoreFoundation/CoreFoundation.h>
#import <notify.h>

NSString *const MSPrefsDomain = @"com.msgsender";
const char *const MSReloadNotification = "com.msgsender.prefs.changed";

static const NSTimeInterval kCacheLifetime = 15.0;
static NSString *const MSPrefsPath = @"/var/mobile/Library/Preferences/com.msgsender.plist";

/// 设置面板 / 状态 App 写入的全部键，集中管理避免拼写不一致。
/// WebhookURL、SigningSecret 故意不给内置默认值：留空就是不推送，必须在软件里自己填。
static NSArray<NSString *> *MSAllKeys(void) {
    return @[ @"Enabled", @"VerboseLog", @"WebhookURL", @"SigningSecret", @"KeywordPrefix",
              @"CardLayout", @"DeviceName", @"ExtractVerificationCode", @"IncludeBody", @"SendMessagesFromMe", @"IncludeSMS",
              @"IncludeiMessage", @"IncludeOtherServices", @"IncludeGroupName", @"MaxTextLength",
              @"AllowedSendersRaw", @"BlockedSendersRaw", @"RequiredKeywordsRaw",
              @"RetryCount", @"MinSendInterval" ];
}

@interface MSConfig ()
@property (nonatomic, assign, readwrite) BOOL enabled;
@property (nonatomic, assign, readwrite) BOOL verboseLog;
@property (nonatomic, copy, readwrite) NSString *webhookURL;
@property (nonatomic, copy, readwrite) NSString *signingSecret;
@property (nonatomic, copy, readwrite) NSString *keywordPrefix;
@property (nonatomic, assign, readwrite) BOOL cardLayout;
@property (nonatomic, copy, readwrite) NSString *deviceName;
@property (nonatomic, assign, readwrite) BOOL extractVerificationCode;
@property (nonatomic, assign, readwrite) BOOL includeBody;
@property (nonatomic, assign, readwrite) BOOL sendMessagesFromMe;
@property (nonatomic, assign, readwrite) BOOL includeSMS;
@property (nonatomic, assign, readwrite) BOOL includeiMessage;
@property (nonatomic, assign, readwrite) BOOL includeOtherServices;
@property (nonatomic, assign, readwrite) BOOL includeGroupName;
@property (nonatomic, assign, readwrite) NSInteger maxTextLength;
@property (nonatomic, copy, readwrite) NSArray<NSString *> *allowedSenders;
@property (nonatomic, copy, readwrite) NSArray<NSString *> *blockedSenders;
@property (nonatomic, copy, readwrite) NSArray<NSString *> *requiredKeywords;
@property (nonatomic, assign, readwrite) NSInteger retryCount;
@property (nonatomic, assign, readwrite) NSTimeInterval minSendInterval;
@end

static MSConfig *sCached = nil;
static NSTimeInterval sCachedAt = 0;
static volatile BOOL sDirty = YES;

static NSMutableArray<void (^)(void)> *sChangeObservers = nil;

static void MSPrefsChangedObserver(CFNotificationCenterRef center,
                                   void *observer,
                                   CFStringRef name,
                                   const void *object,
                                   CFDictionaryRef userInfo) {
    sDirty = YES;
    @synchronized(sChangeObservers) {
        NSArray<void (^)(void)> *snapshot = [sChangeObservers copy];
        dispatch_async(dispatch_get_main_queue(), ^{
            for (void (^block)(void) in snapshot) {
                block();
            }
        });
    }
}

#pragma mark - 取值辅助

static BOOL MSBoolValue(NSDictionary *d, NSString *key, BOOL fallback) {
    id v = d[key];
    if ([v isKindOfClass:[NSNumber class]]) {
        return [v boolValue];
    }
    if ([v isKindOfClass:[NSString class]]) {
        NSString *s = [(NSString *)v lowercaseString];
        return [s isEqualToString:@"1"] || [s isEqualToString:@"yes"] || [s isEqualToString:@"true"];
    }
    return fallback;
}

static double MSDoubleValue(NSDictionary *d, NSString *key, double fallback) {
    id v = d[key];
    if ([v respondsToSelector:@selector(doubleValue)]) {
        if ([v isKindOfClass:[NSNull class]]) {
            return fallback;
        }
        NSString *s = [[v description] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (s.length == 0) {
            return fallback;
        }
        return [v doubleValue];
    }
    return fallback;
}

static NSInteger MSIntegerValue(NSDictionary *d, NSString *key, NSInteger fallback) {
    id v = d[key];
    if ([v respondsToSelector:@selector(longLongValue)] && ![v isKindOfClass:[NSNull class]]) {
        return (NSInteger)[v longLongValue];
    }
    return fallback;
}

static NSString *MSStringValue(NSDictionary *d, NSString *key, NSString *fallback) {
    id v = d[key];
    if ([v isKindOfClass:[NSString class]]) {
        NSString *s = [(NSString *)v stringByTrimmingCharactersInSet:
                       [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        return s.length ? s : (fallback ?: @"");
    }
    return fallback ?: @"";
}

/// 逗号/顿号/分号/换行分隔 -> 小写数组；也接受数组
static NSArray<NSString *> *MSListValue(NSDictionary *d, NSString *key) {
    id v = d[key];
    NSMutableArray<NSString *> *raw = [NSMutableArray array];
    if ([v isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)v) {
            if ([item isKindOfClass:[NSString class]]) {
                [raw addObject:item];
            }
        }
    } else if ([v isKindOfClass:[NSString class]]) {
        NSCharacterSet *seps = [NSCharacterSet characterSetWithCharactersInString:@",，;；、\n\r"];
        [raw addObjectsFromArray:[(NSString *)v componentsSeparatedByCharactersInSet:seps]];
    }

    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (NSString *part in raw) {
        NSString *s = [[part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] lowercaseString];
        if (s.length) {
            [out addObject:s];
        }
    }
    return out;
}

static NSDictionary *MSRegistrationDefaults(void) {
    static NSDictionary *values = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        values = @{
            @"Enabled": @YES,
            @"VerboseLog": @NO,
            @"CardLayout": @NO,
            @"DeviceName": @"",
            @"ExtractVerificationCode": @YES,
            @"IncludeBody": @YES,
            @"SendMessagesFromMe": @NO,
            @"IncludeSMS": @YES,
            @"IncludeiMessage": @YES,
            @"IncludeOtherServices": @YES,
            @"IncludeGroupName": @YES,
            @"MaxTextLength": @2000,
            @"RetryCount": @3,
            @"MinSendInterval": @0.35,
        };
    });
    return values;
}

@implementation MSConfig

+ (void)invalidateCache {
    sDirty = YES;
}

+ (void)addChangeObserver:(void (^)(void))block {
    if (block == nil) {
        return;
    }
    if (sChangeObservers == nil) {
        sChangeObservers = [NSMutableArray array];
    }
    @synchronized(sChangeObservers) {
        [sChangeObservers addObject:block];
    }
}

+ (id)defaultValueForKey:(NSString *)key {
    return MSRegistrationDefaults()[key];
}

+ (id)storedValueForKey:(NSString *)key {
    id v = [NSDictionary dictionaryWithContentsOfFile:MSPrefsPath][key];
    return ([v isKindOfClass:[NSNull class]] ? nil : v);
}

+ (instancetype)current {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                        NULL,
                                        MSPrefsChangedObserver,
                                        CFSTR("com.msgsender.prefs.changed"),
                                        NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
    });

    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    if (sCached != nil && !sDirty && (now - sCachedAt) < kCacheLifetime) {
        return sCached;
    }

    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    // A LaunchDaemon has no app container; don't rely on cfprefsd's per-process domain cache.
    // The UI and daemon share the same mobile-owned, on-disk plist.
    NSDictionary *disk = [NSDictionary dictionaryWithContentsOfFile:MSPrefsPath];
    for (NSString *key in MSAllKeys()) {
        id v = disk[key] ?: MSRegistrationDefaults()[key];
        if (v && ![v isKindOfClass:[NSNull class]]) {
            dict[key] = v;
        }
    }

    MSConfig *cfg = [[MSConfig alloc] init];
    cfg.enabled = MSBoolValue(dict, @"Enabled", YES);
    cfg.verboseLog = MSBoolValue(dict, @"VerboseLog", NO);

    cfg.webhookURL = MSStringValue(dict, @"WebhookURL", @"");
    cfg.signingSecret = MSStringValue(dict, @"SigningSecret", @"");
    cfg.keywordPrefix = MSStringValue(dict, @"KeywordPrefix", @"");
    cfg.cardLayout = MSBoolValue(dict, @"CardLayout", NO);
    cfg.deviceName = MSStringValue(dict, @"DeviceName", @"");
    cfg.extractVerificationCode = MSBoolValue(dict, @"ExtractVerificationCode", YES);

    cfg.includeBody = MSBoolValue(dict, @"IncludeBody", YES);
    cfg.sendMessagesFromMe = MSBoolValue(dict, @"SendMessagesFromMe", NO);
    cfg.includeSMS = MSBoolValue(dict, @"IncludeSMS", YES);
    cfg.includeiMessage = MSBoolValue(dict, @"IncludeiMessage", YES);
    cfg.includeOtherServices = MSBoolValue(dict, @"IncludeOtherServices", YES);
    cfg.includeGroupName = MSBoolValue(dict, @"IncludeGroupName", YES);
    cfg.maxTextLength = MAX(40, MSIntegerValue(dict, @"MaxTextLength", 2000));
    cfg.allowedSenders = MSListValue(dict, @"AllowedSendersRaw");
    cfg.blockedSenders = MSListValue(dict, @"BlockedSendersRaw");
    cfg.requiredKeywords = MSListValue(dict, @"RequiredKeywordsRaw");

    cfg.retryCount = MAX(0, MIN(10, MSIntegerValue(dict, @"RetryCount", 3)));
    cfg.minSendInterval = MAX(0.0, MIN(5.0, MSDoubleValue(dict, @"MinSendInterval", 0.35)));

    sCached = cfg;
    sCachedAt = now;
    sDirty = NO;
    return cfg;
}

#pragma mark - 写入（状态 App 和设置面板共用）

/// 空字符串按“没填”处理：删掉键，读的时候回落到内置默认值
+ (BOOL)writeValues:(NSDictionary<NSString *, id> *)values {
    if (values.count == 0) {
        return YES;
    }
    // Suite defaults may live inside the foreground App's container on iOS15.
    // Write the exact file the daemon reads; never depend on cfprefsd's container routing.
    @synchronized(self) {
        NSMutableDictionary *disk = [[NSDictionary dictionaryWithContentsOfFile:MSPrefsPath] mutableCopy]
                                     ?: [NSMutableDictionary dictionary];
        [values enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
            BOOL empty = (value == nil) || [value isKindOfClass:[NSNull class]] ||
                         ([value isKindOfClass:[NSString class]] && [(NSString *)value length] == 0);
            if (empty) [disk removeObjectForKey:key];
            else disk[key] = value;
        }];
        NSError *error = nil;
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:disk
                       format:NSPropertyListBinaryFormat_v1_0 options:0 error:&error];
        if (!data || ![data writeToFile:MSPrefsPath options:NSDataWritingAtomic error:&error]) {
            MSLogError(@"共享配置保存失败: %@", error.localizedDescription);
            return NO;
        }
        [[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions: @0600}
                                         ofItemAtPath:MSPrefsPath error:nil];
    }
    [MSConfig invalidateCache];
    notify_post(MSReloadNotification);
    return YES;
}

+ (BOOL)migrateLegacyPreferences {
    if ([[NSFileManager defaultManager] fileExistsAtPath:MSPrefsPath]) return YES;
    NSUserDefaults *legacy = [[NSUserDefaults alloc] initWithSuiteName:MSPrefsDomain];
    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    for (NSString *key in MSAllKeys()) {
        id value = [legacy objectForKey:key];
        if (value) values[key] = value;
    }
    return [self writeValues:values];
}

- (BOOL)shouldSendText:(NSString *)text
             senderKey:(NSString *)senderKey
               service:(NSString *)service
                fromMe:(BOOL)fromMe
                  note:(NSString * __autoreleasing *)reason {
    NSString *sender = senderKey.lowercaseString ?: @"";

    if (!self.enabled) {
        if (reason) *reason = @"插件已关闭";
        return NO;
    }
    if (fromMe && !self.sendMessagesFromMe) {
        if (reason) *reason = @"自己发出的消息（设置里可开启）";
        return NO;
    }

    NSString *svc = service.uppercaseString ?: @"";
    BOOL isSMS = (svc.length == 0) || [svc containsString:@"SMS"];
    BOOL isIM = [svc containsString:@"IM"];
    if (isSMS && !self.includeSMS) {
        if (reason) *reason = @"已排除 SMS";
        return NO;
    }
    if (isIM && !self.includeiMessage) {
        if (reason) *reason = @"已排除 iMessage";
        return NO;
    }
    if (!isSMS && !isIM && !self.includeOtherServices) {
        if (reason) *reason = [NSString stringWithFormat:@"已排除 %@ 服务", service];
        return NO;
    }

    for (NSString *blocked in self.blockedSenders) {
        if (blocked.length && [sender containsString:blocked]) {
            if (reason) *reason = [NSString stringWithFormat:@"命中黑名单: %@", blocked];
            return NO;
        }
    }
    if (self.allowedSenders.count) {
        BOOL matched = NO;
        for (NSString *allow in self.allowedSenders) {
            if (allow.length && [sender containsString:allow]) {
                matched = YES;
                break;
            }
        }
        if (!matched) {
            if (reason) *reason = @"不在白名单里";
            return NO;
        }
    }

    if (self.requiredKeywords.count) {
        NSString *body = text.lowercaseString ?: @"";
        BOOL matched = NO;
        for (NSString *kw in self.requiredKeywords) {
            if (kw.length && [body containsString:kw]) {
                matched = YES;
                break;
            }
        }
        if (!matched) {
            if (reason) *reason = @"正文没有命中任何关键词";
            return NO;
        }
    }

    return YES;
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<MSConfig enabled=%d webhook=%@ card=%d body=%d events=1>",
            self.enabled, self.webhookURL.length ? @"已配置" : @"未配置", self.cardLayout, self.includeBody];
}

@end
