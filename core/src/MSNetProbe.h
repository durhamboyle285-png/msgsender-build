#import <Foundation/Foundation.h>
#import <sys/socket.h>

NS_ASSUME_NONNULL_BEGIN

/// 越狱机上 App/守护进程的联网问题，光看 NSURLSession 的错误码分不出是哪一层被挡。
/// 这里把链路拆开：网卡看得到吗 → 自己发 UDP 问 DNS → 裸 TCP 连得上去吗 → CFNetwork 走不走得通。
@interface MSNetProbe : NSObject

/// 进程能看到的 IPv4 网卡（en0 没有地址说明这个进程没被放进网络命名空间）
+ (NSString *)interfaces;

/// 自己造 DNS 查询包直接问 /etc/resolv.conf 里的服务器，绕开系统的 mDNSResponder 通道。
/// 返回第一个 A 记录（查不到返回 nil），detail 带出每台服务器的回话。
+ (nullable NSString *)resolve:(NSString *)host detail:(NSString * _Nonnull * _Nonnull)detail;

/// 拿已经解析好的 IP 做裸 connect()，不经过任何解析
+ (NSString *)tcpConnectToIP:(NSString *)ip port:(int)port;

/// SystemConfiguration 认为的这个 IP 的可达性（CFNetwork 报 -1009 时它的判断是关键）
+ (NSString *)reachabilityForIP:(NSString *)ip;

/// 用 IP 直连发一次 HTTPS 请求：证书名不匹配会报 -1200/-1202，那恰好证明链路是通的
+ (NSString *)httpsGETToIP:(NSString *)ip;

/// 对外的 TCP 连接（非阻塞 + poll 5 秒），DNS 解析出来的地址也走这里
+ (NSString *)connectAndReport:(const struct sockaddr *)addr length:(socklen_t)length label:(NSString *)label;

@end

NS_ASSUME_NONNULL_END
