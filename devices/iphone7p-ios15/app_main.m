#import <UIKit/UIKit.h>

#import "MSAppDelegate.h"
#import "MSLogger.h"
#import "MSNetworkPolicy.h"

int main(int argc, char *argv[]) {
    @autoreleasepool {
        // 自建 bundle 在 CommCenter 里没有数据使用策略记录，进程出不去公网；
        // 这条记录必须在第一个网络请求之前补上，所以写在 UIApplicationMain 外面。
        NSString *bundleID = [[NSBundle mainBundle] bundleIdentifier];
        MSLog(@"联网策略：要补的是 %@", bundleID ?: @"（拿不到 bundle id）");
        MSLog(@"%@", [MSNetworkPolicy ensureAlwaysAllowedForBundle:bundleID]);

        return UIApplicationMain(argc, argv, nil, NSStringFromClass([MSAppDelegate class]));
    }
}
