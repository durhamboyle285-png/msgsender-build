#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 写日志文件：/var/mobile/Library/Logs/MsgSender.log（[MSStatus sharedHome] 决定），超过 512KB 轮转一次
void MSLogWrite(NSString *_Nullable level, NSString *_Nullable format, ...) NS_FORMAT_FUNCTION(2, 3);

/// 只有配置里打开“详细日志”时才会写入
void MSDebugLogWrite(NSString *_Nullable format, ...) NS_FORMAT_FUNCTION(1, 2);

#define MSLog(...)         MSLogWrite(@"INFO", __VA_ARGS__)
#define MSLogError(...)    MSLogWrite(@"ERROR", __VA_ARGS__)
#define MSLogDebug(...)    MSDebugLogWrite(__VA_ARGS__)

NS_ASSUME_NONNULL_END
