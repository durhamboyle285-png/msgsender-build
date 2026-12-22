#import "MSNetProbe.h"

#import <arpa/inet.h>
#import <errno.h>
#import <fcntl.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <netinet/in.h>
#import <poll.h>
#import <string.h>
#import <sys/socket.h>
#import <unistd.h>

#import <SystemConfiguration/SystemConfiguration.h>

/// 一次探测最多等多久（毫秒）
static const int kProbeWaitMS = 5000;

static NSString *ErrnoText(int code) {
    return [NSString stringWithUTF8String:strerror(code)];
}

static NSString *FlagText(SCNetworkReachabilityFlags flags) {
    NSMutableArray *parts = [NSMutableArray array];
    if (flags & kSCNetworkReachabilityFlagsReachable) [parts addObject:@"可达"];
    if (flags & kSCNetworkReachabilityFlagsConnectionRequired) [parts addObject:@"要先建连接"];
    if (flags & kSCNetworkReachabilityFlagsTransientConnection) [parts addObject:@"临时连接"];
    if (flags & kSCNetworkReachabilityFlagsIsWWAN) [parts addObject:@"蜂窝"];
    NSString *named = parts.count ? [parts componentsJoinedByString:@"|"] : @"一个标志都没置上";
    // 数字一并打出来：iOS 上还有几个 macOS 才有的标志位，光看上面的名字会漏
    return [NSString stringWithFormat:@"%@（0x%lx）", named, (unsigned long)flags];
}

/// 非阻塞 connect + poll，得到「能不能连上」以及连不上时内核给的理由
static NSString *ConnectAndDescribe(int fd, const struct sockaddr *addr, socklen_t len) {
    fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK);
    NSString *why;
    if (connect(fd, addr, len) == 0) {
        why = @"立刻连上";
    } else if (errno == EINPROGRESS) {
        struct pollfd pfd;
        memset(&pfd, 0, sizeof(pfd));
        pfd.fd = fd;
        pfd.events = POLLOUT;
        int pr = poll(&pfd, 1, kProbeWaitMS);
        if (pr == 0) {
            why = [NSString stringWithFormat:@"%d 秒没响应", kProbeWaitMS / 1000];
        } else if (pr < 0) {
            why = [NSString stringWithFormat:@"poll 出错（%@）", ErrnoText(errno)];
        } else {
            int err = 0;
            socklen_t elen = sizeof(err);
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &elen);
            why = err == 0 ? [NSString stringWithFormat:@"%d 秒内连上", kProbeWaitMS / 1000]
                           : [NSString stringWithFormat:@"连不上（errno %d %@）", err, ErrnoText(err)];
        }
    } else {
        why = [NSString stringWithFormat:@"连不上（errno %d %@）", errno, ErrnoText(errno)];
    }
    close(fd);
    return why;
}

@implementation MSNetProbe

+ (NSString *)interfaces {
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0) {
        return [NSString stringWithFormat:@"网卡：枚举失败（errno %d %@）", errno, ErrnoText(errno)];
    }

    NSMutableString *text = [NSMutableString string];
    for (struct ifaddrs *p = list; p != NULL; p = p->ifa_next) {
        if (p->ifa_addr == NULL || p->ifa_addr->sa_family != AF_INET) {
            continue;
        }
        char ipRaw[INET_ADDRSTRLEN] = {0};
        inet_ntop(AF_INET, &((struct sockaddr_in *)p->ifa_addr)->sin_addr, ipRaw, sizeof(ipRaw));
        BOOL running = (p->ifa_flags & IFF_UP) && (p->ifa_flags & IFF_RUNNING);
        [text appendFormat:@"%s=%@%@ ", p->ifa_name, [NSString stringWithUTF8String:ipRaw],
                           running ? @"" : @"(没跑)"];
    }
    freeifaddrs(list);
    return text.length
        ? [NSString stringWithFormat:@"网卡：%@", text]
        : @"网卡：这个进程一个 IPv4 地址都看不到";
}

+ (NSString *)connectAndReport:(const struct sockaddr *)addr length:(socklen_t)length label:(NSString *)label {
    int fd = socket(addr->sa_family, SOCK_STREAM, 0);
    if (fd < 0) {
        return [NSString stringWithFormat:@"TCP %@：建套接字失败（errno %d %@）", label, errno, ErrnoText(errno)];
    }
    return [NSString stringWithFormat:@"TCP %@：%@", label, ConnectAndDescribe(fd, addr, length)];
}

+ (NSString *)tcpConnectToIP:(NSString *)ip port:(int)port {
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)port);
    if (inet_pton(AF_INET, ip.UTF8String, &addr.sin_addr) != 1) {
        return [NSString stringWithFormat:@"TCP %@:%d：IP 写法不对", ip, port];
    }
    return [self connectAndReport:(struct sockaddr *)&addr length:sizeof(addr)
                            label:[NSString stringWithFormat:@"%@:%d", ip, port]];
}

+ (NSString *)reachabilityForIP:(NSString *)ip {
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(443);
    if (inet_pton(AF_INET, ip.UTF8String, &addr.sin_addr) != 1) {
        return [NSString stringWithFormat:@"可达性：%@ 不是合法 IP", ip];
    }
    SCNetworkReachabilityRef ref = SCNetworkReachabilityCreateWithAddress(kCFAllocatorDefault,
                                                                          (const struct sockaddr *)&addr);
    if (ref == NULL) {
        return @"可达性：建不出来查询句柄";
    }
    SCNetworkReachabilityFlags flags = 0;
    BOOL ok = SCNetworkReachabilityGetFlags(ref, &flags);
    CFRelease(ref);
    return ok ? [NSString stringWithFormat:@"可达性：%@", FlagText(flags)]
              : [NSString stringWithFormat:@"可达性：问不出来（errno %d %@）", errno, ErrnoText(errno)];
}

#pragma mark - 自己发 DNS 包

/// Procursus 底座会写一份静态 /etc/resolv.conf；系统的 mDNSResponder 通道不通时，
/// 这几个服务器就是自备解析的入口
static NSData *DNSServerList(void) {
    NSMutableData *servers = [NSMutableData data];
    NSString *resolv = [NSString stringWithContentsOfFile:@"/etc/resolv.conf"
                                                   encoding:NSUTF8StringEncoding
                                                      error:nil];
    for (NSString *line in [resolv componentsSeparatedByString:@"\n"]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (![trimmed hasPrefix:@"nameserver"]) {
            continue;
        }
        NSString *ip = [[trimmed substringFromIndex:@"nameserver".length]
                            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        struct in_addr a;
        if (ip.length && inet_pton(AF_INET, ip.UTF8String, &a) == 1) {
            [servers appendBytes:&a length:sizeof(a)];
        }
    }
    return servers;
}

static NSData *BuildQuery(NSString *host, NSString **badName) {
    NSMutableData *q = [NSMutableData data];
    uint16_t header[6] = { htons(0x4d53), htons(0x0100), htons(1), 0, 0, 0 };
    [q appendBytes:header length:sizeof(header)];
    for (NSString *label in [host componentsSeparatedByString:@"."]) {
        if (label.length == 0 || label.length > 63 || ![label canBeConvertedToEncoding:NSASCIIStringEncoding]) {
            *badName = [NSString stringWithFormat:@"DNS：域名 %@ 没法自己查", host];
            return nil;
        }
        uint8_t size = (uint8_t)label.length;
        [q appendBytes:&size length:1];
        [q appendBytes:label.UTF8String length:size];
    }
    uint8_t end = 0;
    [q appendBytes:&end length:1];
    uint16_t typeAndClass[2] = { htons(1), htons(1) };  // A + IN
    [q appendBytes:typeAndClass length:sizeof(typeAndClass)];
    return q;
}

/// 跳过一段 DNS 名字（含 0xC0 压缩指针，遇到指针就到此为止）
static void SkipName(const uint8_t *buf, size_t length, size_t *off) {
    while (*off < length) {
        uint8_t size = buf[*off];
        if (size == 0) {
            *off += 1;
            return;
        }
        if ((size & 0xC0) == 0xC0) {
            *off += 2;
            return;
        }
        *off += (size_t)size + 1;
    }
}

static NSString *AskOneServer(NSString *host, const struct in_addr *server, NSData *query, NSString **answer) {
    char serverRaw[INET_ADDRSTRLEN] = {0};
    inet_ntop(AF_INET, server, serverRaw, sizeof(serverRaw));
    NSString *serverText = [NSString stringWithUTF8String:serverRaw];
    *answer = nil;

    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) {
        return [NSString stringWithFormat:@"向 %@ 查 %@：建套接字失败（%@）", serverText, host, ErrnoText(errno)];
    }
    struct sockaddr_in to;
    memset(&to, 0, sizeof(to));
    to.sin_family = AF_INET;
    to.sin_port = htons(53);
    to.sin_addr = *server;

    NSString *head = [NSString stringWithFormat:@"向 %@ 查 %@：", serverText, host];
    NSMutableString *result = [head mutableCopy];
    if (sendto(fd, query.bytes, query.length, 0, (struct sockaddr *)&to, sizeof(to)) < 0) {
        [result appendFormat:@"发不出去（errno %d %@）", errno, ErrnoText(errno)];
        close(fd);
        return result;
    }

    struct pollfd pfd;
    memset(&pfd, 0, sizeof(pfd));
    pfd.fd = fd;
    pfd.events = POLLIN;
    int pr = poll(&pfd, 1, kProbeWaitMS);
    if (pr == 0) {
        [result appendFormat:@"%d 秒没回音（UDP 53 被挡或服务器不响应）", kProbeWaitMS / 1000];
        close(fd);
        return result;
    }
    if (pr < 0) {
        [result appendFormat:@"poll 出错（%@）", ErrnoText(errno)];
        close(fd);
        return result;
    }

    uint8_t buf[1024];
    ssize_t got = recv(fd, buf, sizeof(buf), 0);
    close(fd);
    if (got < 12) {
        [result appendFormat:@"回来的包太短（%zd 字节）", got];
        return result;
    }

    uint16_t flagsWord = (uint16_t)((buf[2] << 8) | buf[3]);
    static const char *rcodes[] = { "无错", "格式错", "服务器拒了", "域名不存在", "不支持", "没被授权" };
    const char *rcode = rcodes[(flagsWord & 0xF) < 6 ? (flagsWord & 0xF) : 0];
    NSUInteger answers = (NSUInteger)((buf[6] << 8) | buf[7]);

    size_t off = 12;
    SkipName(buf, (size_t)got, &off);
    off += 4;  // 问题段的 type + class
    NSMutableArray *records = [NSMutableArray array];
    for (NSUInteger i = 0; i < answers && off + 10 <= (size_t)got; i++) {
        SkipName(buf, (size_t)got, &off);
        if (off + 10 > (size_t)got) {
            break;  // 名字段越界，剩下的别猜
        }
        uint16_t type = (uint16_t)((buf[off] << 8) | buf[off + 1]);
        uint16_t dataLen = (uint16_t)((buf[off + 8] << 8) | buf[off + 9]);
        off += 10;
        if (off + dataLen > (size_t)got) {
            break;
        }
        if (type == 1 && dataLen == 4) {
            char ip[INET_ADDRSTRLEN] = {0};
            inet_ntop(AF_INET, buf + off, ip, sizeof(ip));
            [records addObject:[NSString stringWithUTF8String:ip]];
        }
        off += dataLen;
    }
    if (records.count) {
        *answer = records.firstObject;
    }

    [result appendFormat:@"%s，%lu 条答案%@", rcode, (unsigned long)answers,
     records.count ? [NSString stringWithFormat:@"：%@", [records componentsJoinedByString:@", "]] : @""];
    return result;
}

+ (NSString *)resolve:(NSString *)host detail:(NSString * _Nonnull * _Nonnull)detail {
    NSString *badName = nil;
    NSData *query = BuildQuery(host, &badName);
    if (query == nil) {
        *detail = badName;
        return nil;
    }
    NSData *servers = DNSServerList();
    if (servers.length == 0) {
        *detail = @"自建 DNS 查询：这个进程读不到 /etc/resolv.conf 里的 nameserver";
        return nil;
    }

    NSMutableString *text = [NSMutableString string];
    const struct in_addr *list = servers.bytes;
    NSUInteger count = servers.length / sizeof(struct in_addr);
    NSString *answer = nil;
    for (NSUInteger i = 0; i < count && i < 2; i++) {
        [text appendFormat:@"%@\n", AskOneServer(host, list + i, query, &answer)];
        if (answer.length) {
            break;  // 有一台答了就够了，剩下的只会把报告拖长
        }
    }
    *detail = [text substringToIndex:text.length - 1];
    return answer;
}

#pragma mark - CFNetwork 层

+ (NSString *)httpsGETToIP:(NSString *)ip {
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://%@/", ip]];
    if (url == nil) {
        return [NSString stringWithFormat:@"HTTPS 直连：%@ 拼不出地址", ip];
    }

    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 12;
    config.timeoutIntervalForResource = 20;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.cachePolicy = NSURLRequestReloadIgnoringLocalAndRemoteCacheData;
    request.timeoutInterval = 12;

    __block NSString *result = [NSString stringWithFormat:@"HTTPS 直连 %@：没结果", ip];
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [[session dataTaskWithRequest:request
               completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
                   if (error) {
                       result = [NSString stringWithFormat:@"HTTPS 直连 %@：%@（%@ 码 %ld）", ip,
                                 error.localizedDescription, error.domain, (long)error.code];
                   } else if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
                       result = [NSString stringWithFormat:@"HTTPS 直连 %@：HTTP %ld（TLS 走通了）", ip,
                                 (long)[(NSHTTPURLResponse *)response statusCode]];
                   } else {
                       result = [NSString stringWithFormat:@"HTTPS 直连 %@：回来的不是 HTTP 响应", ip];
                   }
                   dispatch_semaphore_signal(sem);
               }] resume];

    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)25 * NSEC_PER_SEC)) != 0) {
        [session invalidateAndCancel];
        result = [NSString stringWithFormat:@"HTTPS 直连 %@：25 秒没回音", ip];
    } else {
        [session finishTasksAndInvalidate];
    }
    return result;
}

@end
