// MsgSender — 短信/iMessage 新消息转发到飞书机器人
// Shared iOS 12 / iOS 15 event-service configuration

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 配置与运行状态共用的 plist 域（/var/mobile/Library/Preferences/com.msgsender.plist）
extern NSString *const MSPrefsDomain;

/// Darwin 通知名：设置面板改动后通知文件事件服务立刻重新读配置
extern const char *const MSReloadNotification;

@interface MSConfig : NSObject

/// —— 开关 ——
@property (nonatomic, assign, readonly) BOOL enabled;
@property (nonatomic, assign, readonly) BOOL verboseLog;

/// —— 飞书 ——
@property (nonatomic, copy, readonly) NSString *webhookURL;
/// 机器人安全设置里的“签名校验”，留空表示不签名
@property (nonatomic, copy, readonly) NSString *signingSecret;
/// 机器人安全设置里的“自定义关键词”，会拼在正文最前面
@property (nonatomic, copy, readonly) NSString *keywordPrefix;
/// YES = 卡片(interactive)消息，NO = 纯文本(text)
@property (nonatomic, assign, readonly) BOOL cardLayout;

/// —— 内容 ——
@property (nonatomic, copy, readonly) NSString *deviceName;
@property (nonatomic, assign, readonly) BOOL extractVerificationCode;
@property (nonatomic, assign, readonly) BOOL includeBody;
@property (nonatomic, assign, readonly) BOOL sendMessagesFromMe;
@property (nonatomic, assign, readonly) BOOL includeSMS;
@property (nonatomic, assign, readonly) BOOL includeiMessage;
@property (nonatomic, assign, readonly) BOOL includeOtherServices;
@property (nonatomic, assign, readonly) BOOL includeGroupName;
@property (nonatomic, assign, readonly) NSInteger maxTextLength;

/// —— 过滤（小写，子串匹配；空数组表示不过滤）——
@property (nonatomic, copy, readonly) NSArray<NSString *> *allowedSenders;
@property (nonatomic, copy, readonly) NSArray<NSString *> *blockedSenders;
@property (nonatomic, copy, readonly) NSArray<NSString *> *requiredKeywords;

/// —— 发送可靠性 ——
@property (nonatomic, assign, readonly) NSInteger retryCount;
@property (nonatomic, assign, readonly) NSTimeInterval minSendInterval;

/// 每次事件都会取一次最新配置（带缓存，设置变更或 15s 后自动失效）
+ (instancetype)current;
+ (void)invalidateCache;
/// 注册一个在配置变化时（设置面板改动 / 15 秒过期）于主线程执行的回调
+ (void)addChangeObserver:(void (^)(void))block;
/// 设置面板读取显示值时用：没有存过就回落到代码里的默认值
+ (nullable id)defaultValueForKey:(NSString *)key;
/// 状态 App 回填输入框用：只看用户真正存过的值（AllowedSendersRaw 这类没有属性的原始键）
+ (nullable id)storedValueForKey:(NSString *)key;
/// 状态 App / 设置面板保存配置：写 plist、清缓存，并发通知让插件立刻重读。
/// 传空字符串或 NSNull 表示删掉这个键（回落到默认值）。
+ (BOOL)writeValues:(NSDictionary<NSString *, id> *)values;

/// 前台 App 首次打开时，将旧容器内的 suite 配置迁移到共享文件（不覆盖已有共享配置）。
+ (BOOL)migrateLegacyPreferences;

/// 过滤判断：这条消息是否应该发送
- (BOOL)shouldSendText:(nullable NSString *)text
              senderKey:(nullable NSString *)senderKey
                service:(nullable NSString *)service
                 fromMe:(BOOL)fromMe
                   note:(NSString * __autoreleasing _Nullable * _Nullable)reason;

@end

NS_ASSUME_NONNULL_END
