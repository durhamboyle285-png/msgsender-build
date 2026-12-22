#import "MSHomeViewController.h"

#import "MsgSender.h"
#import "MSLogViewController.h"
#import "MSNetProbe.h"

#import <notify.h>

// 自检要直接问内核：文件开不开得动、域名解析得到吗
#import <arpa/inet.h>
#import <errno.h>
#import <fcntl.h>
#import <math.h>
#import <netdb.h>
#import <stdio.h>
#import <string.h>
#import <sys/socket.h>
#import <unistd.h>

typedef NS_ENUM(NSInteger, MSRowKind) {
    MSRowKindInfo = 0,   // 只读：标题 + 值
    MSRowKindSwitch,     // 标题 + 开关，绑定 prefs 键
    MSRowKindText,       // 标题 + 输入框，绑定 prefs 键
    MSRowKindAction,     // 可点击
};

@interface MSRow : NSObject
@property (nonatomic, assign) MSRowKind kind;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *key;           // prefs 键 或 action 标识
@property (nonatomic, copy) NSString *value;         // info 行显示的内容
@property (nonatomic, copy) NSString *placeholder;
@property (nonatomic, assign) UIKeyboardType keyboardType;
@property (nonatomic, assign) BOOL warning;          // info 行标红
+ (instancetype)info:(NSString *)title value:(NSString *)value warning:(BOOL)warning;
+ (instancetype)switchRow:(NSString *)title key:(NSString *)key;
+ (instancetype)textRow:(NSString *)title key:(NSString *)key placeholder:(NSString *)placeholder
                   type:(UIKeyboardType)type;
+ (instancetype)action:(NSString *)title key:(NSString *)key;
@end

@implementation MSRow
+ (instancetype)info:(NSString *)title value:(NSString *)value warning:(BOOL)warning {
    MSRow *row = [[MSRow alloc] init];
    row.title = title; row.value = value; row.warning = warning; row.kind = MSRowKindInfo;
    return row;
}
+ (instancetype)switchRow:(NSString *)title key:(NSString *)key {
    MSRow *row = [[MSRow alloc] init];
    row.title = title; row.key = key; row.kind = MSRowKindSwitch;
    return row;
}
+ (instancetype)textRow:(NSString *)title key:(NSString *)key placeholder:(NSString *)placeholder
                   type:(UIKeyboardType)type {
    MSRow *row = [[MSRow alloc] init];
    row.title = title; row.key = key; row.placeholder = placeholder;
    row.keyboardType = type; row.kind = MSRowKindText;
    return row;
}
+ (instancetype)action:(NSString *)title key:(NSString *)key {
    MSRow *row = [[MSRow alloc] init];
    row.title = title; row.key = key; row.kind = MSRowKindAction;
    return row;
}
@end

@interface MSHomeViewController () <UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate> {
    UITableView *_table;
    UILabel *_buildLabel;
    NSMutableArray<MSRow *> *_statusRows;
    NSArray<MSRow *> *_configRows;
    NSArray<MSRow *> *_actionRows;
    NSMutableDictionary<NSString *, UITextField *> *_fields;
    NSMutableDictionary<NSString *, UISwitch *> *_switches;
    NSTimer *_timer;
}
@end

@implementation MSHomeViewController

#pragma mark - 生命周期

- (void)viewDidLoad {
    [super viewDidLoad];
    [MSConfig migrateLegacyPreferences];
    self.title = [NSString stringWithFormat:@"MsgSender v%s", MS_PACKAGE_VERSION];
    self.navigationItem.backBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"返回"
                                                                           style:UIBarButtonItemStylePlain
                                                                          target:nil action:NULL];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"保存"
                                                                              style:UIBarButtonItemStyleDone
                                                                             target:self
                                                                             action:@selector(saveTapped)];

    _fields = [NSMutableDictionary dictionary];
    _switches = [NSMutableDictionary dictionary];
    _configRows = [self buildConfigRows];
    NSMutableArray<MSRow *> *actions = [NSMutableArray arrayWithObject:
                                        [MSRow action:@"发送测试消息到飞书" key:@"test"]];
    [actions addObjectsFromArray:@[
        [MSRow action:@"查看运行日志" key:@"log"],
        [MSRow action:@"清空运行日志" key:@"clearlog"],
        [MSRow action:@"一键自检（文件 → 网卡 → DNS → TCP → HTTPS）" key:@"diag"],
        [MSRow action:@"请求事件服务重试" key:@"restart"],
    ]];
    _actionRows = [actions copy];
    _statusRows = [[self buildStatusRows] mutableCopy];

    _table = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStyleGrouped];
    _table.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _table.dataSource = self;
    _table.delegate = self;
    _table.estimatedSectionHeaderHeight = 0;
    // Runtime-check the iOS 15 property without @available's compiler runtime dependency
    // (the iOS 12 Linux toolchain does not provide __isOSVersionAtLeast).
    if ([_table respondsToSelector:@selector(setSectionHeaderTopPadding:)]) {
        [_table setValue:@0 forKey:@"sectionHeaderTopPadding"];
    }
    UIView *buildHeader = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 1)];
    buildHeader.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    UILabel *buildLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    _buildLabel = buildLabel;
    buildLabel.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    buildLabel.numberOfLines = 0;
    buildLabel.textAlignment = NSTextAlignmentCenter;
    buildLabel.font = [UIFont systemFontOfSize:13];
    buildLabel.textColor = [UIColor darkGrayColor];
    NSString *buildTime = @"未提供编译时间";
    if (MS_BUILD_EPOCH > 0) {
        NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
        formatter.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"zh_CN"];
        formatter.timeZone = [NSTimeZone timeZoneWithName:@"Asia/Shanghai"];
        formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss";
        buildTime = [NSString stringWithFormat:@"编译于 %@（北京时间）",
                     [formatter stringFromDate:[NSDate dateWithTimeIntervalSince1970:MS_BUILD_EPOCH]]];
    }
    // Use this binary's metadata, not the daemon's cached status or the device clock.
    buildLabel.text = [NSString stringWithFormat:@"当前 App 版本：%s\n%@", MS_PACKAGE_VERSION, buildTime];
    [buildHeader addSubview:buildLabel];
    _table.tableHeaderView = buildHeader;
    [self layoutBuildHeader];
    [self.view addSubview:_table];

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                          action:@selector(dismissKeyboard)];
    tap.cancelsTouchesInView = NO;
    [_table addGestureRecognizer:tap];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutBuildHeader];
}

- (void)layoutBuildHeader {
    if (!_table || !_buildLabel) return;
    UIView *header = _table.tableHeaderView;
    CGFloat width = CGRectGetWidth(_table.bounds);
    if (!header || width <= 24) return;
    // Fit the actual two-line metadata instead of centering it in a fixed 60pt label.
    // Re-measure on width changes so narrow screens can wrap without clipping.
    CGFloat labelHeight = ceil([_buildLabel sizeThatFits:CGSizeMake(width - 24, CGFLOAT_MAX)].height);
    CGFloat headerHeight = labelHeight + 12; // Only 6pt above/below the text.
    _buildLabel.frame = CGRectMake(12, 6, width - 24, labelHeight);
    if (fabs(CGRectGetHeight(header.frame) - headerHeight) > 0.5) {
        header.frame = CGRectMake(0, 0, width, headerHeight);
        // UITableView caches tableHeaderView's height; reassign only when it changes.
        _table.tableHeaderView = header;
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshStatus];
    _timer = [NSTimer scheduledTimerWithTimeInterval:2.0 target:self selector:@selector(refreshStatus)
                                            userInfo:nil repeats:YES];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_timer invalidate];
    _timer = nil;
}

- (void)dealloc {
    [_timer invalidate];
}

- (void)dismissKeyboard {
    [self.view endEditing:YES];
}

#pragma mark - 数据源

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 3; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return (NSInteger)_statusRows.count;
    if (section == 1) return (NSInteger)_configRows.count;
    return (NSInteger)_actionRows.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return (@[ @"运行状态", @"配置", @"操作" ])[section];
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    // Grouped tables otherwise add their default first-section gap after the build header.
    return section == 0 ? 28.0 : UITableViewAutomaticDimension;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return [self sandboxNote];
    }
    if (section == 1) {
        return @"改完点右上角「保存」，插件最多 15 秒内生效（不保存就退出会丢改动）。"
               @"Webhook 留空表示不推送。";
    }
    return @"测试消息用的是当前填好的配置：点它之前先保存。";
}

- (NSString *)sandboxNote {
    NSString *home = NSHomeDirectory();
    BOOL containerHome = [home hasPrefix:@"/var/mobile/Containers"];
    if (containerHome && ![[MSStatus sharedHome] isEqualToString:@"/var/mobile"]) {
        return @"⚠️ 这个 App 真的被沙盒挡住了：/var/mobile/Library 读不了，所以看不到短信库和运行日志。"
               @"请点下面的「一键自检」，把报告发给开发者。";
    }
    if (containerHome) {
        return @"App 的 HOME 是它自己的容器（系统给前台 App 都这样），"
               @"共享文件按绝对路径 /var/mobile/… 读写，和守护进程看到的是同一份。";
    }
    return @"App 与守护进程读写同一份配置和状态文件。";
}

- (MSRow *)rowAtSection:(NSInteger)section index:(NSInteger)index {
    if (section == 0) return _statusRows[index];
    if (section == 1) return _configRows[index];
    return _actionRows[index];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    MSRow *row = [self rowAtSection:indexPath.section index:indexPath.row];

    if (row.kind == MSRowKindSwitch) {
        NSString *ident = [@"switch-" stringByAppendingString:row.key];
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:ident];
        if (cell == nil) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                          reuseIdentifier:ident];
            UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectMake(0, 0, 79, 27)];
            sw.center = CGPointMake(cell.bounds.size.width - 46, cell.bounds.size.height / 2.0);
            sw.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleTopMargin
                                | UIViewAutoresizingFlexibleBottomMargin;
            [sw addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
            [cell.contentView addSubview:sw];
            _switches[row.key] = sw;
        }
        cell.textLabel.text = row.title;
        cell.textLabel.font = [UIFont systemFontOfSize:14];
        [_switches[row.key] setOn:[self boolForPrefsKey:row.key]];
        _switches[row.key].accessibilityIdentifier = row.key;
        return cell;
    }

    if (row.kind == MSRowKindText) {
        NSString *ident = [@"text-" stringByAppendingString:row.key];
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:ident];
        if (cell == nil) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                          reuseIdentifier:ident];
            CGFloat width = cell.contentView.bounds.size.width;
            UILabel *name = [[UILabel alloc] initWithFrame:CGRectMake(10, 0, 92, cell.bounds.size.height)];
            name.font = [UIFont systemFontOfSize:13];
            name.textColor = [UIColor darkGrayColor];
            name.autoresizingMask = UIViewAutoresizingFlexibleHeight;
            name.tag = 1;
            [cell.contentView addSubview:name];

            UITextField *field = [[UITextField alloc] initWithFrame:CGRectMake(106, 7, width - 116, 30)];
            field.borderStyle = UITextBorderStyleRoundedRect;
            field.font = [UIFont systemFontOfSize:12];
            field.autocorrectionType = UITextAutocorrectionTypeNo;
            field.autocapitalizationType = UITextAutocapitalizationTypeNone;
            field.clearButtonMode = UITextFieldViewModeWhileEditing;
            field.returnKeyType = UIReturnKeyDone;
            field.delegate = self;
            field.keyboardType = row.keyboardType;
            field.placeholder = row.placeholder;
            field.autoresizingMask = UIViewAutoresizingFlexibleWidth;
            field.adjustsFontSizeToFitWidth = NO;
            [cell.contentView addSubview:field];
            _fields[row.key] = field;
        }
        ((UILabel *)[cell.contentView viewWithTag:1]).text = row.title;
        UITextField *field = _fields[row.key];
        field.keyboardType = row.keyboardType;
        if (!field.editing) {
            field.text = [self textForPrefsKey:row.key];
        }
        return cell;
    }

    NSString *ident = row.kind == MSRowKindAction ? @"action" : @"info";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:ident];
    if (cell == nil) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1
                                      reuseIdentifier:ident];
    }
    cell.textLabel.text = row.title;
    cell.detailTextLabel.text = row.kind == MSRowKindAction ? @"" : row.value;
    cell.textLabel.textColor = row.kind == MSRowKindAction ? [UIColor colorWithRed:0 green:0.48 blue:1 alpha:1]
                                                           : [UIColor blackColor];
    cell.textLabel.font = [UIFont systemFontOfSize:row.kind == MSRowKindAction ? 15 : 13];
    cell.detailTextLabel.font = [UIFont systemFontOfSize:12];
    cell.detailTextLabel.numberOfLines = 3;
    cell.detailTextLabel.textColor = row.warning ? [UIColor colorWithRed:0.85 green:0.2 blue:0.2 alpha:1]
                                                 : [UIColor darkGrayColor];
    cell.accessoryType = row.kind == MSRowKindAction ? UITableViewCellAccessoryDisclosureIndicator
                                                     : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 2) {
        return;
    }
    [self runAction:[self rowAtSection:2 index:indexPath.row].key];
    [tableView reloadSections:[NSIndexSet indexSetWithIndex:0] withRowAnimation:UITableViewRowAnimationNone];
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    MSRow *row = [self rowAtSection:indexPath.section index:indexPath.row];
    if (row.kind == MSRowKindInfo) {
        return 56;
    }
    return 44;
}

#pragma mark - 取值 / 存值

- (NSArray<MSRow *> *)buildConfigRows {
    NSMutableArray<MSRow *> *rows = [NSMutableArray array];
    [rows addObject:[MSRow textRow:@"设备名称" key:@"DeviceName"
                       placeholder:@"例如：7P / 5S；显示在消息标题，留空不显示"
                              type:UIKeyboardTypeDefault]];
    [rows addObject:[MSRow textRow:@"Webhook" key:@"WebhookURL"
                       placeholder:@"https://open.feishu.cn/open-apis/bot/v2/hook/xxxx"
                              type:UIKeyboardTypeDefault]];
    [rows addObject:[MSRow textRow:@"签名密钥" key:@"SigningSecret"
                       placeholder:@"安全设置里「签名校验」的密钥，留空表示不签名"
                              type:UIKeyboardTypeDefault]];
    [rows addObject:[MSRow textRow:@"关键词" key:@"KeywordPrefix"
                       placeholder:@"安全设置里的「自定义关键词」，留空表示不用"
                              type:UIKeyboardTypeDefault]];

    [rows addObject:[MSRow switchRow:@"总开关" key:@"Enabled"]];
    [rows addObject:[MSRow switchRow:@"带上短信正文" key:@"IncludeBody"]];
    [rows addObject:[MSRow switchRow:@"单独展示验证码" key:@"ExtractVerificationCode"]];
    [rows addObject:[MSRow switchRow:@"也转发我自己发的" key:@"SendMessagesFromMe"]];
    [rows addObject:[MSRow switchRow:@"转发 SMS" key:@"IncludeSMS"]];
    [rows addObject:[MSRow switchRow:@"转发 iMessage" key:@"IncludeiMessage"]];
    [rows addObject:[MSRow switchRow:@"转发其它服务" key:@"IncludeOtherServices"]];
    [rows addObject:[MSRow switchRow:@"带上群名" key:@"IncludeGroupName"]];
    [rows addObject:[MSRow switchRow:@"飞书卡片样式" key:@"CardLayout"]];

    [rows addObject:[MSRow textRow:@"白名单" key:@"AllowedSendersRaw"
                       placeholder:@"只转发这些号码，逗号分隔，留空不过滤"
                              type:UIKeyboardTypeDefault]];
    [rows addObject:[MSRow textRow:@"黑名单" key:@"BlockedSendersRaw"
                       placeholder:@"这些号码不转发，逗号分隔"
                              type:UIKeyboardTypeDefault]];
    [rows addObject:[MSRow textRow:@"关键词过滤" key:@"RequiredKeywordsRaw"
                       placeholder:@"正文命中才转发，逗号分隔，留空不过滤"
                              type:UIKeyboardTypeDefault]];

    [rows addObject:[MSRow textRow:@"正文最长" key:@"MaxTextLength"
                       placeholder:@"2000" type:UIKeyboardTypeNumberPad]];
    [rows addObject:[MSRow textRow:@"失败重试次数" key:@"RetryCount"
                       placeholder:@"3" type:UIKeyboardTypeNumberPad]];
    [rows addObject:[MSRow textRow:@"发送间隔(秒)" key:@"MinSendInterval"
                       placeholder:@"0.35" type:UIKeyboardTypeDecimalPad]];
    [rows addObject:[MSRow switchRow:@"详细日志" key:@"VerboseLog"]];
    return rows;
}

- (NSString *)propertyNameForPrefsKey:(NSString *)key {
    if (key.length == 0) {
        return key;
    }
    return [NSString stringWithFormat:@"%@%@", [[key substringToIndex:1] lowercaseString],
                                       [key substringFromIndex:1]];
}

- (BOOL)boolForPrefsKey:(NSString *)key {
    id v = [[MSConfig current] valueForKey:[self propertyNameForPrefsKey:key]];
    return [v boolValue];
}

- (NSString *)textForPrefsKey:(NSString *)key {
    // AllowedSendersRaw 这类键在 MSConfig 上没有同名属性，直接 KVC 会抛异常
    id v = nil;
    if ([key hasSuffix:@"Raw"]) {
        v = [MSConfig storedValueForKey:key] ?: [MSConfig defaultValueForKey:key];
    } else {
        v = [[MSConfig current] valueForKey:[self propertyNameForPrefsKey:key]];
    }
    if (v == nil) {
        return @"";
    }
    if ([v isKindOfClass:[NSString class]]) {
        return v;
    }
    return [v description];
}

- (NSDictionary *)currentConfigValues {
    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    for (MSRow *row in _configRows) {
        if (row.kind == MSRowKindSwitch) {
            if (!_switches[row.key]) continue; // Unvisited/offscreen controls must not overwrite saved values.
            values[row.key] = @([_switches[row.key] isOn]);
        } else if (row.kind == MSRowKindText) {
            if (!_fields[row.key]) continue;
            NSString *text = [_fields[row.key].text
                              stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if (row.keyboardType == UIKeyboardTypeDecimalPad) {
                values[row.key] = @([text doubleValue]);
            } else if (row.keyboardType == UIKeyboardTypeNumberPad) {
                values[row.key] = @([text longLongValue]);
            } else {
                values[row.key] = text;   // 空字符串 = 删掉这个键，回落到默认值
            }
        }
    }
    // 界面上已经没有这几项了，顺手把旧版本存在配置里的残留键删掉，不再保留旧的轮询及注入开关
    values[@"PollingEnabled"] = [NSNull null];
    values[@"PollInterval"] = [NSNull null];
    values[@"HeartbeatMinutes"] = [NSNull null];
    values[@"HooksEnabled"] = [NSNull null];
    return values;
}

- (void)switchChanged:(UISwitch *)sender {
    NSString *key = sender.accessibilityIdentifier;
    if (key.length == 0) {
        return;
    }
    if (![MSConfig writeValues:@{ key: @(sender.isOn) }]) {
        sender.on = !sender.isOn;
        [self notice:@"保存失败" message:@"无法写入共享配置，请运行一键自检检查文件权限。"];
    }
    [self refreshStatus];
}

- (void)saveTapped {
    [self.view endEditing:YES];
    if (![MSConfig writeValues:[self currentConfigValues]]) {
        [self notice:@"保存失败" message:@"无法写入共享配置，请运行一键自检检查文件权限。"];
        return;
    }
    [self refreshStatus];
    [self notice:@"已保存" message:@"配置已写入，插件最多 15 秒内生效。"];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

#pragma mark - 状态刷新

- (void)refreshStatus {
    NSArray<MSRow *> *fresh = [self buildStatusRows];
    _statusRows = [fresh mutableCopy];
    if (_table.window == nil) {
        return;
    }
    [_table reloadSections:[NSIndexSet indexSetWithIndex:0] withRowAnimation:UITableViewRowAnimationNone];
}

- (NSString *)valueFromStatus:(NSDictionary *)status key:(NSString *)key {
    id v = status[key];
    return v == nil ? nil : [v description];
}

- (NSArray<MSRow *> *)buildStatusRows {
    return [self buildEventStatusRows];
}

- (NSArray<MSRow *> *)buildEventStatusRows {
    NSDictionary *st = [MSStatus snapshot];
    MSConfig *cfg = [MSConfig current];
    int pid = [st[@"modePid"] intValue];
    BOOL alive = pid > 0 && (kill(pid, 0) == 0 || errno == EPERM);
    BOOL isEventService = [st[@"mode"] isEqual:@"sms.db 文件事件（无轮询）"];
    NSString *verdict = @"运行正常，等待收信文件事件";
    BOOL warning = YES;
    if (!cfg.enabled) verdict = @"总开关已关闭";
    else if (!cfg.webhookURL.length) verdict = @"未填写 Webhook，待发短信会保留在本地队列";
    else if (!isEventService || !alive) verdict = @"事件服务未运行，请运行对应机型的 verify 脚本检查 launchd";
    else if (![st[@"version"] isEqual:@(MS_PACKAGE_VERSION)]) verdict = @"事件服务版本与 App 不一致，请重新安装";
    else if (![st[@"dbReadable"] boolValue]) verdict = @"短信库暂不可读，解锁手机后重试";
    else if ([st[@"watchCount"] integerValue] < 2) verdict = @"短信文件监听不完整，请运行对应机型的 verify 脚本检查";
    else warning = NO;
    NSMutableArray *rows = [NSMutableArray array];
    [rows addObject:[MSRow info:@"结论" value:verdict warning:warning]];
    [rows addObject:[MSRow info:@"监听方式" value:[NSString stringWithFormat:@"sms.db / WAL 文件事件；pid %d", pid] warning:!alive]];
    [rows addObject:[MSRow info:@"上次收信事件" value:[MSStatus sinceText:[st[@"lastEventAt"] doubleValue]] warning:NO]];
    [rows addObject:[MSRow info:@"读取位置" value:[NSString stringWithFormat:@"#%@ / 最新 #%@", st[@"watermark"] ?: @0, st[@"latestRowId"] ?: @0] warning:NO]];
    [rows addObject:[MSRow info:@"上次推送" value:[MSStatus sinceText:[st[@"lastSentAt"] doubleValue]] warning:NO]];
    [rows addObject:[MSRow info:@"今天推送" value:[NSString stringWithFormat:@"成功 %@ · 失败 %@", st[@"sentToday"] ?: @0, st[@"failToday"] ?: @0] warning:NO]];
    [rows addObject:[MSRow info:@"待发队列" value:[NSString stringWithFormat:@"%@ 条", st[@"pending"] ?: @0] warning:[st[@"pending"] integerValue] > 0]];
    NSString *error = [st[@"lastError"] description] ?: [st[@"lastDbError"] description];
    [rows addObject:[MSRow info:@"最近错误" value:error ?: @"无" warning:error != nil]];
    return rows;
}

/// 状态行放不下整串地址，留尾巴就够认出是哪个机器人了（完整值在下面的配置里）
- (NSString *)shortURLTail:(NSString *)url {
    if (url.length <= 28) {
        return url;
    }
    return [@"…" stringByAppendingString:[url substringFromIndex:url.length - 28]];
}

#pragma mark - 操作

- (void)runAction:(NSString *)key {
    if ([key isEqualToString:@"test"]) {
        if (![MSConfig writeValues:[self currentConfigValues]]) {
            [self notice:@"保存失败" message:@"未发送测试消息：无法写入共享配置。"];
            return;
        }
        NSString *body = [NSString stringWithFormat:
            @"✅ MsgSender 测试消息\n🕒 %@\n📱 iPhone iOS %@\n💬 看到这条说明 Webhook 和签名都配对了",
            [MSStatus timeText:[[NSDate date] timeIntervalSince1970]],
            [[UIDevice currentDevice] systemVersion]];
        [self notice:@"正在发送" message:@"稍等，飞书群里应该几秒内出现。"];
        __weak typeof(self) weakSelf = self;
        [[MSFeishuClient sharedClient] sendText:body title:@"MsgSender 测试" completion:^(NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (error) {
                    [weakSelf notice:@"发送失败"
                             message:[NSString stringWithFormat:@"%@\n（%@ 码 %ld）",
                                       error.localizedDescription, error.domain, (long)error.code]];
                } else {
                    [weakSelf notice:@"发送成功" message:@"去飞书群看一眼。"];
                }
                [weakSelf refreshStatus];
            });
        }];
        return;
    }

    if ([key isEqualToString:@"log"]) {
        [self.navigationController pushViewController:[[MSLogViewController alloc] init] animated:YES];
        return;
    }

    if ([key isEqualToString:@"clearlog"]) {
        NSError *err = nil;
        [[NSData data] writeToFile:[MSStatus logFilePath] options:NSDataWritingAtomic error:&err];
        [self notice:err ? @"清空失败" : @"已清空"
             message:err ? err.localizedDescription : @"日志文件已清空（详细日志开关不变）。"];
        [self refreshStatus];
        return;
    }

    if ([key isEqualToString:@"restart"]) {
        notify_post(MSReloadNotification);
        [self notice:@"已请求重试" message:@"事件服务会重新读取配置和待发记录。"];
        return;
    }

    if ([key isEqualToString:@"diag"]) {
        [self runSelfCheck];
    }
}

#pragma mark - 自检

/// 直接 open() 问内核：13(EACCES) 是沙盒挡的，2(ENOENT) 是文件真的不在
- (NSString *)probeFile:(NSString *)path {
    int fd = open(path.UTF8String, O_RDONLY);
    if (fd < 0) {
        int saved = errno;
        return [NSString stringWithFormat:@"%@：读不了（errno %d %@）",
                [path lastPathComponent], saved, [NSString stringWithUTF8String:strerror(saved)]];
    }
    long long size = (long long)lseek(fd, 0, SEEK_END);
    close(fd);
    return [NSString stringWithFormat:@"%@：能读，%lld 字节", [path lastPathComponent], size];
}

- (NSString *)probeHost:(NSString *)host port:(int)port {
    char service[8];
    snprintf(service, sizeof(service), "%d", port);
    struct addrinfo hints, *res = NULL;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_STREAM;
    int gai = getaddrinfo(host.UTF8String, service, &hints, &res);
    if (gai != 0 || res == NULL) {
        return [NSString stringWithFormat:@"系统解析 %@：失败（%s）", host, gai_strerror(gai)];
    }

    char ip[INET_ADDRSTRLEN] = {0};
    inet_ntop(AF_INET, &((struct sockaddr_in *)res->ai_addr)->sin_addr, ip, sizeof(ip));
    NSString *ipText = [NSString stringWithUTF8String:ip];
    NSString *tcp = [MSNetProbe connectAndReport:res->ai_addr length:res->ai_addrlen
                                           label:[NSString stringWithFormat:@"%@:%d", ipText, port]];
    freeaddrinfo(res);
    return [NSString stringWithFormat:@"系统解析 %@ → %@\n%@", host, ipText, tcp];
}

/// GET 一下 webhook：不发消息，但能把 DNS / TLS / 地址本身的问题暴露出来
- (NSString *)probeHTTPS:(NSString *)urlText {
    NSURL *url = [NSURL URLWithString:urlText];
    if (url == nil) {
        return @"HTTPS：地址不合法";
    }
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 12;
    config.timeoutIntervalForResource = 20;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"GET";
    request.cachePolicy = NSURLRequestReloadIgnoringLocalAndRemoteCacheData;
    request.timeoutInterval = 12;

    __block NSString *result = @"HTTPS：没结果";
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [[session dataTaskWithRequest:request
               completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
                   if (error) {
                       result = [NSString stringWithFormat:@"HTTPS：%@（%@ 码 %ld）",
                                 error.localizedDescription, error.domain, (long)error.code];
                   } else if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
                       NSString *body = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
                       NSUInteger cut = MIN(body.length, (NSUInteger)70);
                       result = [NSString stringWithFormat:@"HTTPS：HTTP %ld，%@",
                                 (long)[(NSHTTPURLResponse *)response statusCode],
                                 [body substringToIndex:cut]];
                   } else {
                       result = @"HTTPS：回来的不是 HTTP 响应";
                   }
                   dispatch_semaphore_signal(sem);
               }] resume];

    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)25 * NSEC_PER_SEC)) != 0) {
        [session invalidateAndCancel];
        result = @"HTTPS：25 秒没回音";
    } else {
        [session finishTasksAndInvalidate];
    }
    return result;
}

- (void)runSelfCheck {
    NSString *hook = [MSConfig current].webhookURL;

    UIAlertController *busy = [UIAlertController alertControllerWithTitle:@"自检中"
                                                                  message:@"一层层试到飞书，最多一分半。"
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [busy addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:busy animated:YES completion:nil];

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        MSConfig *cfg = [MSConfig current];
        NSDictionary *st = [MSStatus snapshot];
        NSString *head = [NSString stringWithFormat:@"MsgSender 自检 · iOS %@ · %@\n\n",
                          [[UIDevice currentDevice] systemVersion],
                          [MSStatus timeText:[[NSDate date] timeIntervalSince1970]]];
        NSMutableString *r = [head mutableCopy];

        NSString *home = NSHomeDirectory();
        [r appendFormat:@"HOME：%@（%@）\n", home,
         [home hasPrefix:@"/var/mobile/Containers"] ? @"容器" : @"真用户目录"];
        [r appendFormat:@"共享文件实际走：%@\n", [MSStatus sharedHome]];
        [r appendFormat:@"短信库目录：%@ /var/mobile/Library/SMS\n\n",
         [[NSFileManager defaultManager] isReadableFileAtPath:@"/var/mobile/Library/SMS"] ? @"能读" : @"读不了"];
        [r appendFormat:@"%@\n", [self probeFile:[MSStatus statusFilePath]]];
        [r appendFormat:@"%@\n", [self probeFile:[MSStatus logFilePath]]];
        [r appendFormat:@"%@\n", [self probeFile:@"/var/mobile/Library/SMS/sms.db"]];

        [r appendFormat:@"\n守护进程那边：模式=%@ 水位线=#%@ 库里最新 #%@ 今天成功 %@/失败 %@\n",
         st[@"mode"] ?: @"还没谁认领过", st[@"watermark"] ?: @"0", st[@"latestRowId"] ?: @"0",
         st[@"sentToday"] ?: @"0", st[@"failToday"] ?: @"0"];

        [r appendFormat:@"这个 App 看到的配置：开关=%@ Webhook=%@\n", cfg.enabled ? @"开" : @"关",
         cfg.webhookURL.length ? cfg.webhookURL : @"（空）"];

        [r appendString:@"\n网络分层：\n"];
        [r appendFormat:@"%@\n", [MSNetProbe interfaces]];
        [r appendFormat:@"%@\n", [MSNetworkPolicy ensureAlwaysAllowedForBundle:[[NSBundle mainBundle] bundleIdentifier]]];
        if (hook.length == 0) {
            [r appendString:@"Webhook 是空的，网络链路没法测。先在配置里填好再自检。\n"];
        } else {
            NSURL *u = [NSURL URLWithString:hook];
            int port = u.port ? [u.port intValue] : (int)([u.scheme isEqualToString:@"http"] ? 80 : 443);
            if (u.host.length) {
                [r appendFormat:@"%@\n", [self probeHost:u.host port:port]];
                NSString *detail = nil;
                NSString *ip = [MSNetProbe resolve:u.host detail:&detail];
                [r appendFormat:@"%@\n", detail];
                // 系统解析不通时，只能靠自己查到的 IP 验后面的层：裸 TCP 通不通、
                // 系统觉得这个地址可达吗、CFNetwork 直连 IP 会报哪种错
                if (ip.length) {
                    [r appendFormat:@"%@\n", [MSNetProbe tcpConnectToIP:ip port:port]];
                    [r appendFormat:@"%@\n", [MSNetProbe reachabilityForIP:ip]];
                    [r appendFormat:@"%@\n", [MSNetProbe httpsGETToIP:ip]];
                }
            }
            [r appendFormat:@"%@\n", [self probeHTTPS:hook]];
        }

        NSString *documents = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,
                                                                   NSUserDomainMask, YES) firstObject];
        NSString *out = [documents stringByAppendingPathComponent:@"selfcheck.txt"];
        NSError *werr = nil;
        BOOL written = [r writeToFile:out atomically:YES encoding:NSUTF8StringEncoding error:&werr];

        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (strongSelf == nil) {
                return;
            }
            [strongSelf dismissViewControllerAnimated:NO completion:^{
                if (written) {
                    [strongSelf.navigationController pushViewController:
                        [[MSLogViewController alloc] initWithPath:out title:@"自检报告"] animated:YES];
                } else {
                    [strongSelf notice:@"自检结果（写文件失败）" message:r];
                }
            }];
        });
    });
}

- (void)notice:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
