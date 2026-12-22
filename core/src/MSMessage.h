#import <Foundation/Foundation.h>

@class MSConfig;

NS_ASSUME_NONNULL_BEGIN

@interface MSMessage : NSObject

@property (nonatomic, assign) int64_t rowId;
@property (nonatomic, copy, nullable) NSString *guid;
@property (nonatomic, copy, nullable) NSString *text;
@property (nonatomic, copy, nullable) NSString *senderAddress;   // 手机号 / Apple ID
@property (nonatomic, copy, nullable) NSString *senderName;      // 通讯录显示名（可能拿不到）
@property (nonatomic, copy, nullable) NSString *groupName;       // 群聊名（可能拿不到）
@property (nonatomic, strong, nullable) NSDate *date;
@property (nonatomic, assign) BOOL fromMe;
@property (nonatomic, copy, nullable) NSString *service;         // SMS / iMessage / …
@property (nonatomic, assign) NSUInteger attachmentCount;
/// 来源，仅日志用：hook:Chat / hook:SMSAccount / db
@property (nonatomic, copy) NSString *source;

/// ChatKit / MobileSMS 的私有消息对象 -> 我们的模型；读不到关键字段返回 nil
+ (nullable instancetype)messageFromPrivateObject:(id)raw
                                     assumedFromMe:(BOOL)fromMeHint
                                            source:(NSString *)source;

/// 去重键：优先 guid
- (NSString *)dedupeKey;
/// 黑名单/白名单匹配用的字符串（地址 + 名字 + 群名）
- (NSString *)senderMatchKey;
/// 正文是否值得发送（空消息且无附件时不发）
- (BOOL)isSendable;
/// 拼装正文（不含标题；传输层根据卡片/纯文本样式放置标题）。
- (NSString *)feishuTextWithConfig:(MSConfig *)config;
- (NSString *)feishuCardTitleWithConfig:(MSConfig *)config;
/// 只识别独立的 4/6 位 ASCII 数字，优先验证码语境；有歧义时返回 nil。
- (nullable NSString *)verificationCode;
/// 标题设备名统一成单行，留空时不加后缀。
+ (NSString *)notificationTitleForDeviceName:(nullable NSString *)deviceName fromMe:(BOOL)fromMe;
+ (NSString *)normalizedDeviceName:(nullable NSString *)deviceName;
- (NSString *)shortDescription;

@end

NS_ASSUME_NONNULL_END
