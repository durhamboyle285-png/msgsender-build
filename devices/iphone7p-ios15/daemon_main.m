#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <notify.h>
#import <string.h>
#import "MsgSender.h"
#import "MSEventService.h"

int MSEventRunSelfTest(void);

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc == 2 && strcmp(argv[1], "--self-test") == 0) return MSEventRunSelfTest();
        MSLog(@"msgsender-events 启动 v%s，iOS15 rootless vnode 文件事件，无定时轮询", MS_PACKAGE_VERSION);
        for (NSString *identity in @[ @"com.msgsender.events", @"msgsender-events" ]) {
            MSLog(@"%@", [MSNetworkPolicy ensureAlwaysAllowedForBundle:identity]);
        }
        NSString *statePath = [[MSStatus directoryPath] stringByAppendingPathComponent:@"events.plist"];
        __attribute__((objc_precise_lifetime)) MSEventService *service = [[MSEventService alloc]
            initWithDatabasePath:@"/var/mobile/Library/SMS/sms.db" statePath:statePath
            sender:^(NSString *body, NSString *title, void (^done)(NSError *)) {
                [[MSFeishuClient sharedClient] sendText:body title:title completion:done];
            }];
        [MSStatus merge:@{ @"jbroot": @"/var/jb" }];
        [service start];
        // Protected SMS files become readable after first unlock. This is an event, not a timer.
        int unlockToken = 0;
        notify_register_dispatch("com.apple.springboard.lockstate", &unlockToken,
                                 dispatch_get_main_queue(), ^(int token) {
            notify_post(MSReloadNotification);
        });
        CFRunLoopRun();
        (void)service; // Retain the service for the lifetime of the process.
    }
    return 0;
}
