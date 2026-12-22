// Pure template/extraction tests. No SMS database, preferences, network or status writes.
#import "MSMessage.h"
#import "MSConfig.h"
#import "MSFeishuClient.h"
#import <stdio.h>

@interface MSTemplateTestConfig : MSConfig
@property (nonatomic, copy) NSString *testDevice;
@property (nonatomic, assign) BOOL testCard;
@property (nonatomic, assign) BOOL testBody;
@property (nonatomic, assign) BOOL testExtract;
@property (nonatomic, assign) NSInteger testLimit;
@end
@implementation MSTemplateTestConfig
- (NSString *)deviceName { return self.testDevice; }
- (BOOL)cardLayout { return self.testCard; }
- (BOOL)includeBody { return self.testBody; }
- (BOOL)extractVerificationCode { return self.testExtract; }
- (NSInteger)maxTextLength { return self.testLimit; }
@end

static void MSTemplateCheck(BOOL condition, const char *name) {
    printf("%s: %s\n", condition ? "PASS" : "FAIL", name);
    fflush(stdout);
    if (!condition) exit(1);
}

void MSRunMessageSelfTests(void) {
    MSMessage *message = [[MSMessage alloc] init];
    message.service = @"SMS";
    message.senderAddress = @"test-sender";
    message.date = [NSDate dateWithTimeIntervalSince1970:1700000000];
    NSArray *cases = @[
        @[@"【测试】您的验证码为：785064（5分钟内有效）", @"785064"],
        @[@"验证码0123，请勿泄露", @"0123"],
        @[@"Your verification code is 2468.", @"2468"],
        @[@"012345 is your verification code", @"012345"],
        @[@"  0123\n", @"0123"],
        @[@"2026年11月3日，电话13800138000，验证码：8642", @"8642"],
        @[@"验证码：2026年使用；实际验证码：2468", @"2468"],
        @[@"订单号123456，余额1234元", [NSNull null]],
        @[@"code: 12345 / 1234567 / 13800138000", [NSNull null]],
        @[@"code ABC1234 or 123456XYZ", [NSNull null]],
        @[@"验证码余额1234.56，订单12345678", [NSNull null]],
        @[@"验证码：1357；验证码：2468", [NSNull null]],
        @[@"code: １２３４", [NSNull null]],
        @[@"", [NSNull null]],
    ];
    NSUInteger index = 0;
    for (NSArray *test in cases) {
        message.text = test[0];
        NSString *actual = [message verificationCode];
        BOOL ok = test[1] == [NSNull null] ? actual == nil : [actual isEqual:test[1]];
        NSString *name = [NSString stringWithFormat:@"OTP extraction case %lu", (unsigned long)++index];
        MSTemplateCheck(ok, name.UTF8String);
    }

    MSTemplateTestConfig *config = [[MSTemplateTestConfig alloc] init];
    config.testDevice = @"7P";
    config.testCard = YES;
    config.testBody = YES;
    config.testExtract = YES;
    config.testLimit = 2000;
    message.text = @"【测试】验证码：785064，请勿泄露。";
    NSString *title = [message feishuCardTitleWithConfig:config];
    NSString *body = [message feishuTextWithConfig:config];
    MSTemplateCheck([title isEqual:@"📩 新消息 · 7P"] && ![title containsString:@"SMS"], "device name replaces service in title");
    MSTemplateCheck(![body containsString:@"📩 新消息"] && [body containsString:@"\n🔑 验证码：785064\n"], "canonical body has standalone OTP and no duplicate heading");
    NSDictionary *card = [MSFeishuClient payloadForBody:body title:title config:config];
    MSTemplateCheck([card[@"card"][@"header"][@"title"][@"content"] isEqual:title] &&
        ![card[@"card"][@"elements"][0][@"text"][@"content"] containsString:title], "card payload renders heading once");
    MSTemplateCheck([card[@"card"][@"elements"][1][@"elements"][0][@"content"] isEqual:@"MsgSender · 7P"], "card footer identifies the configured device");
    config.testDevice = @"7P 新名称";
    NSDictionary *renamedCard = [MSFeishuClient payloadForBody:body title:title config:config];
    MSTemplateCheck([renamedCard[@"card"][@"header"][@"title"][@"content"] isEqual:@"📩 新消息 · 7P 新名称"] &&
        [renamedCard[@"card"][@"elements"][1][@"elements"][0][@"content"] isEqual:@"MsgSender · 7P 新名称"], "renaming a device updates queued heading and footer consistently");
    config.testDevice = @"7P";
    config.testCard = NO;
    NSDictionary *plain = [MSFeishuClient payloadForBody:body title:title config:config];
    MSTemplateCheck([plain[@"content"][@"text"] hasPrefix:[title stringByAppendingString:@"\n"]] &&
        [plain[@"content"][@"text"] componentsSeparatedByString:title].count == 2, "text payload adds heading exactly once after mode switch");
    NSString *legacyTitle = @"📩 新消息 · SMS";
    NSString *legacyBody = [NSString stringWithFormat:@"%@\n%@", legacyTitle, body];
    config.testCard = YES;
    NSDictionary *legacyCard = [MSFeishuClient payloadForBody:legacyBody title:legacyTitle config:config];
    MSTemplateCheck([legacyCard[@"card"][@"header"][@"title"][@"content"] isEqual:title] &&
        [legacyCard[@"card"][@"elements"][0][@"text"][@"content"] isEqual:body], "legacy queued card removes duplicated service heading");
    config.testCard = NO;
    NSDictionary *legacyPlain = [MSFeishuClient payloadForBody:legacyBody title:legacyTitle config:config];
    MSTemplateCheck([legacyPlain[@"content"][@"text"] isEqual:plain[@"content"][@"text"]], "legacy queue remains consistent in text mode");
    config.testBody = NO;
    NSString *hidden = [message feishuTextWithConfig:config];
    MSTemplateCheck(![hidden containsString:@"785064"] && ![hidden containsString:@"🔑"], "hidden body never leaks extracted OTP");
    config.testBody = YES;
    config.testExtract = NO;
    MSTemplateCheck(![[message feishuTextWithConfig:config] containsString:@"🔑"], "extraction can be disabled independently");
    config.testExtract = YES;
    config.testLimit = 40;
    message.text = [[@"说明文本" stringByPaddingToLength:80 withString:@"说明文本" startingAtIndex:0]
                    stringByAppendingString:@"验证码：012345"];
    MSTemplateCheck([[message feishuTextWithConfig:config] containsString:@"🔑 验证码：012345"], "extraction precedes body truncation");
    config.testDevice = @"  7P\n测试设备  ";
    MSTemplateCheck([[message feishuCardTitleWithConfig:config] isEqual:@"📩 新消息 · 7P 测试设备"], "device name is normalized to a single line");
    config.testCard = YES;
    NSDictionary *normalizedCard = [MSFeishuClient payloadForBody:body title:[message feishuCardTitleWithConfig:config] config:config];
    MSTemplateCheck([normalizedCard[@"card"][@"elements"][1][@"elements"][0][@"content"] isEqual:@"MsgSender · 7P 测试设备"], "footer uses the same normalized device name as the heading");
    config.testDevice = @"";
    MSTemplateCheck([[message feishuCardTitleWithConfig:config] isEqual:@"📩 新消息"], "empty device name has no dangling separator");
    NSDictionary *unnamedCard = [MSFeishuClient payloadForBody:body title:[message feishuCardTitleWithConfig:config] config:config];
    MSTemplateCheck([unnamedCard[@"card"][@"elements"][1][@"elements"][0][@"content"] isEqual:@"MsgSender"], "unnamed device footer has no fixed iPhone label or dangling separator");
    config.testDevice = @"5S";
    message.fromMe = YES;
    MSTemplateCheck([[message feishuCardTitleWithConfig:config] isEqual:@"📤 我发出的消息 · 5S"], "outgoing message also identifies the device");
    printf("All message template tests passed (no webhook used).\n");
}
