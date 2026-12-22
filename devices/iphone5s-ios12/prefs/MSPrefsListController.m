#import "MSPrefsListController.h"

#import "MSConfig.h"
#import "MSFeishuClient.h"
#import "MSLogger.h"
#import "MSStatus.h"

#import <Preferences/PSSpecifier.h>
#import <UIKit/UIKit.h>
#import <notify.h>

// readValueForSpecifier: 在 theos 自带的 Preferences 头文件里缺失（运行时是有的），
// 补个声明只为了让 [super …] 能编译通过
@interface PSListController (MSValueAccess)
- (id)readValueForSpecifier:(PSSpecifier *)specifier;
@end

@implementation MSPrefsListController

- (BOOL)isBundle {
    return YES;
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"MsgSenderPrefs" target:self];
    }
    return _specifiers;
}

#pragma mark - 读写 com.msgsender 域

- (id)readValueForSpecifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (key.length) {
        id value = [MSConfig storedValueForKey:key];
        return value ?: [MSConfig defaultValueForKey:key];
    }
    return [super readValueForSpecifier:specifier];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (key.length) {
        if (![MSConfig writeValues:@{key: value ?: [NSNull null]}]) {
            [self showAlert:@"保存失败" message:@"无法写入共享配置，请检查文件权限。"];
        }
    } else {
        [super setPreferenceValue:value specifier:specifier];
    }
}

#pragma mark - 按钮

- (void)showAlert:(NSString *)title message:(NSString *)message {
    UIAlertView *alert = [[UIAlertView alloc] initWithTitle:title message:message delegate:nil
                                          cancelButtonTitle:@"好" otherButtonTitles:nil];
    [alert show];
}

/// 用当前填写的 Webhook 发一条测试消息，不用先知道手机号
- (void)sendTestMessage:(id)sender {
    [MSConfig invalidateCache];
    MSConfig *cfg = [MSConfig current];
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = @"yyyy-MM-dd HH:mm:ss";

    NSString *body = [NSString stringWithFormat:
        @"✅ MsgSender 测试消息\n"
        @"📱 iPhone · iOS %@\n"
        @"🕒 %@\n"
        @"🔗 %@\n"
        @"💬 看到这条说明 Webhook 已连通，之后新短信会自动推到这里",
        [[UIDevice currentDevice] systemVersion], [fmt stringFromDate:[NSDate date]], cfg.webhookURL];

    __weak typeof(self) weakSelf = self;
    [[MSFeishuClient sharedClient] sendText:body title:@"MsgSender 测试" completion:^(NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSString *message = error
                ? [NSString stringWithFormat:@"失败：%@", error.localizedDescription]
                : @"已发送，去飞书群看一眼～";
            [weakSelf showAlert:@"测试消息" message:message];
        });
    }];
    [self showAlert:@"测试消息" message:@"正在通过 Webhook 发送，稍候…"];
}

/// 通知文件事件服务立刻重新读配置
- (void)reloadConfig:(id)sender {
    [MSConfig invalidateCache];
    notify_post(MSReloadNotification);
    MSLog(@"设置面板触发了配置重载");
    [self showAlert:@"已生效" message:@"已通知事件服务重新读取配置。"];
}

/// 请求事件服务重试，无需重启信息 App。
- (void)retryEventService:(id)sender {
    notify_post(MSReloadNotification);
    [self showAlert:@"已请求重试" message:@"事件服务会重新读取配置和待发记录，无需重启信息 App。"];
}

- (void)showDiagnostics:(id)sender {
    NSString *logPath = [MSStatus logFilePath];
    NSDictionary *status = [MSStatus snapshot];
    NSUInteger pending = [status[@"pending"] unsignedIntegerValue];
    NSString *mode = status[@"mode"] ?: @"文件事件服务尚未写状态";
    NSString *message = [NSString stringWithFormat:@"监听方式：%@\n待重发：%lu 条\n日志：%@\n配置：%@",
                         mode, (unsigned long)pending, logPath, MSPrefsDomain];
    [self showAlert:@"诊断信息" message:message];
}

@end
