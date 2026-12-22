#import "MSNetworkPolicy.h"

#import <dlfcn.h>

/// CoreTelephony 里这两个函数没有公开头文件，签名按社区通行的写法取
typedef void *(*CTConnectionCreate)(CFAllocatorRef allocator, void *callback, void *runloopSource);
typedef int64_t (*CTUsagePolicyWrite)(void *connection, NSString *bundleIdentifier, NSDictionary *policies);

static NSString *const kCTPolicyKeyCellular = @"kCTCellularDataUsagePolicy";
static NSString *const kCTPolicyKeyWiFi = @"kCTWiFiDataUsagePolicy";
static NSString *const kCTPolicyValueAllow = @"kCTCellularDataUsagePolicyAlwaysAllow";

@implementation MSNetworkPolicy

+ (NSString *)ensureAlwaysAllowedForBundle:(NSString *)bundleIdentifier {
    if (bundleIdentifier.length == 0) {
        return @"联网策略：没有 bundle id，补不了";
    }

    void *telephony = dlopen("/System/Library/Frameworks/CoreTelephony.framework/CoreTelephony", RTLD_LAZY);
    if (telephony == NULL) {
        return [NSString stringWithFormat:@"联网策略：打不开 CoreTelephony（%s）", dlerror() ?: "未知原因"];
    }

    CTConnectionCreate create = (CTConnectionCreate)dlsym(telephony, "_CTServerConnectionCreate");
    CTUsagePolicyWrite write = (CTUsagePolicyWrite)dlsym(telephony, "_CTServerConnectionSetCellularUsagePolicy");
    if (create == NULL || write == NULL) {
        return @"联网策略：CoreTelephony 里没有 _CTServerConnectionCreate/SetCellularUsagePolicy";
    }

    void *connection = create(kCFAllocatorDefault, NULL, NULL);
    if (connection == NULL) {
        return @"联网策略：建 CTServerConnection 失败";
    }

    // 这个连接没有公开的关闭函数，留着让进程退出时一起回收
    int64_t result = write(connection, bundleIdentifier,
                           @{ kCTPolicyKeyCellular: kCTPolicyValueAllow, kCTPolicyKeyWiFi: kCTPolicyValueAllow });
    return [NSString stringWithFormat:@"联网策略：给 %@ 写了 AlwaysAllow，CommCenter 回 %lld",
                                      bundleIdentifier, result];
}

@end
