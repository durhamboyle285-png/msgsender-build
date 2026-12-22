#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// iOS 给每个 bundle 存了一条「蜂窝/无线局域网数据使用」策略。CommCenter 里查不到这条记录的
/// 进程会被留在本网段里出不去公网：getaddrinfo 报 nodename nor servname provided、
/// NSURLSession 报 -1009、往外发 UDP 直接 errno 65（No route to host）。
/// 自己签的 App 和守护进程恰好没有这条记录，所以启动时自己补一次。
@interface MSNetworkPolicy : NSObject

/// 给某个 bundle id 写「一直允许」，返回一行中文结果，直接进日志和自检报告
+ (NSString *)ensureAlwaysAllowedForBundle:(NSString *)bundleIdentifier;

@end

NS_ASSUME_NONNULL_END
