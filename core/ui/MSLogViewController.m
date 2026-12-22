#import "MSLogViewController.h"

#import "MsgSender.h"

@interface MSLogViewController () <UITextViewDelegate> {
    UITextView *_textView;
    UILabel *_header;
    NSTimer *_timer;
    BOOL _follow;
    NSString *_shown;
    NSString *_path;      // nil = 插件运行日志
    BOOL _isLog;          // 只有看运行日志时才给「清空」和自动刷新
    UIBarButtonItem *_followButton;
}
@end

@implementation MSLogViewController

- (instancetype)init {
    return [self initWithPath:nil title:nil];
}

- (instancetype)initWithPath:(NSString *)path title:(NSString *)title {
    self = [super init];
    if (self) {
        _path = [path copy];
        _isLog = (_path == nil);
        if (title) {
            self.title = title;
        }
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    if (self.title == nil) {
        self.title = @"运行日志";
    }
    self.view.backgroundColor = [UIColor whiteColor];
    _follow = YES;

    CGFloat top = 64 + [self statusBarHeight];
    _header = [[UILabel alloc] initWithFrame:CGRectMake(8, top, self.view.bounds.size.width - 16, 34)];
    _header.font = [UIFont systemFontOfSize:11];
    _header.textColor = [UIColor darkGrayColor];
    _header.numberOfLines = 2;
    _header.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [self.view addSubview:_header];

    _textView = [[UITextView alloc] initWithFrame:CGRectMake(0, top + 38, self.view.bounds.size.width,
                                                         self.view.bounds.size.height - top - 38)];
    _textView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _textView.editable = NO;
    _textView.selectable = YES;
    _textView.delegate = self;
    _textView.dataDetectorTypes = UIDataDetectorTypeNone;
    _textView.font = [UIFont fontWithName:@"Menlo" size:11] ?: [UIFont systemFontOfSize:11];
    _textView.textColor = [UIColor blackColor];
    _textView.backgroundColor = [UIColor colorWithWhite:0.97 alpha:1];
    _textView.textContainerInset = UIEdgeInsetsMake(6, 4, 6, 4);
    [self.view addSubview:_textView];

    // Leave the left side to UINavigationController's back button on both logs and reports.
    _followButton = [[UIBarButtonItem alloc] initWithTitle:@"停止跟随"
                                                   style:UIBarButtonItemStylePlain
                                                  target:self
                                                  action:@selector(toggleFollow)];
    NSMutableArray<UIBarButtonItem *> *actions = [NSMutableArray arrayWithObject:_followButton];
    if (_isLog) {
        [actions addObject:[[UIBarButtonItem alloc] initWithTitle:@"清空"
                                                           style:UIBarButtonItemStylePlain
                                                          target:self
                                                          action:@selector(clearTapped)]];
    }
    self.navigationItem.rightBarButtonItems = actions;
    [self reloadLog];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (_isLog) {
        _timer = [NSTimer scheduledTimerWithTimeInterval:3.0 target:self selector:@selector(reloadLog)
                                                userInfo:nil repeats:YES];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [_timer invalidate];
    _timer = nil;
}

- (void)dealloc {
    [_timer invalidate];
}

- (CGFloat)statusBarHeight {
    return [UIApplication sharedApplication].statusBarFrame.size.height;
}

#pragma mark - 读取

- (void)reloadLog {
    NSString *path = _isLog ? [MSStatus logFilePath] : _path;
    NSDictionary *attr = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    unsigned long long size = [attr fileSize];
    NSString *text = nil;
    if (size > 0) {
        NSData *data = [NSData dataWithContentsOfFile:path];
        text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if (text == nil) {
            text = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
        }
    }

    NSDate *mtime = attr[NSFileModificationDate];
    _header.text = [NSString stringWithFormat:@"%@\n%llu KB · %lu 行 · 改动 %@%@",
                    path, size / 1024, (unsigned long)[text componentsSeparatedByString:@"\n"].count,
                    mtime ? [self ago:mtime.timeIntervalSince1970] : @"从没写过",
                    _isLog ? @" · 3 秒自动刷新" : @""];

    NSString *body = text.length ? text : (_isLog
        ? (@"（日志为空）\n\n插件把每件事都写在这个文件里：启动、每条命中的消息、被过滤的原因、飞书的返回码。\n"
           @"要看到「按过滤规则跳过」这类明细，去首页把「详细日志」打开。")
        : @"（报告是空的）");
    if ([body isEqualToString:_shown]) {
        return;
    }
    _shown = body;
    _textView.text = body;
    [self scrollToBottom];
}

- (void)scrollToBottom {
    if (!_follow) {
        return;
    }
    CGFloat bottom = MAX(0, _textView.contentSize.height - _textView.bounds.size.height);
    [_textView setContentOffset:CGPointMake(0, bottom) animated:NO];
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    if (_follow) {
        [self setFollow:NO];
    }
}

- (NSString *)ago:(NSTimeInterval)epoch {
    return epoch > 0 ? [MSStatus sinceText:epoch] : @"—";
}

#pragma mark - 操作

- (void)toggleFollow {
    [self setFollow:!_follow];
}

- (void)setFollow:(BOOL)follow {
    _follow = follow;
    [_followButton setTitle:(follow ? @"停止跟随" : @"跳到最新")];
    if (follow) {
        [self scrollToBottom];
    }
}

- (void)clearTapped {
    NSError *err = nil;
    [[NSData data] writeToFile:[MSStatus logFilePath] options:NSDataWritingAtomic error:&err];
    _shown = nil;
    [self reloadLog];
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:(err ? @"清空失败" : @"已清空")
                          message:(err ? err.localizedDescription : @"插件会继续往同一个文件里写。")
                   preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
