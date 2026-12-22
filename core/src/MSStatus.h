#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 运行状态快照：文件事件服务 每干一件事就写到这里，
/// 桌面 App 只负责读，从而能回答「插件现在到底有没有在工作」。
/// 路径 /var/mobile/Library/Caches/MsgSender/status.json —— App 和服务都以 mobile 身份运行，
/// 但 App 的 NSHomeDirectory() 是它的容器目录，所以共享文件一律走 sharedHome 的绝对路径。
@interface MSStatus : NSObject

/// 共享文件的用户根目录：能访问 /var/mobile 就用它，否则退回 NSHomeDirectory()
+ (NSString *)sharedHome;

+ (NSString *)directoryPath;
+ (NSString *)statusFilePath;
+ (NSString *)logFilePath;

/// 读快照；文件不存在或损坏时返回空字典
+ (NSDictionary *)snapshot;

/// 在同一个锁里完成「读旧值 → 改 → 原子写回」，block 里可直接改 dict
+ (void)mutate:(void (^)(NSMutableDictionary *status))block;

/// 合并写入若干键；值为 NSNull 表示删掉这个键
+ (void)merge:(NSDictionary<NSString *, id> *)values;

/// 进程启动时声明自己是当前干活的那个（文件事件模式）
+ (void)claimWithMode:(NSString *)mode;

/// 推送结果计数（按自然日累计，跨天自动清零；总量单独存 sentTotal/failTotal）
+ (void)recordSendSuccessWithTitle:(nullable NSString *)title detail:(nullable NSString *)detail;
+ (void)recordSendFailure:(NSString *)reason;

/// 时间格式化，状态 App 用
+ (NSString *)sinceText:(NSTimeInterval)epoch;
+ (NSString *)timeText:(NSTimeInterval)epoch;

@end

NS_ASSUME_NONNULL_END
