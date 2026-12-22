#import <UIKit/UIKit.h>

@interface MSLogViewController : UIViewController

/// 默认看插件的运行日志；自检报告之类的一次性文本也用这个页面显示（可滚动、能长按复制）
- (instancetype)initWithPath:(NSString *)path title:(NSString *)title;

@end
