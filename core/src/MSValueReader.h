#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// ChatKit / MobileSMS 的内部类在不同 iOS 版本里字段名不一样，
/// 这里按“候选名字列表”依次尝试 ivar 与无参 getter，把私有对象读成我们自己的模型。
/// 标量 ivar 会被装箱成 NSNumber，NSAttributedString 会取 .string。

/// 按 ivar -> getter 的顺序读取第一个可用的值
id _Nullable MSReadValue(_Nullable id object, NSArray<NSString *> *candidateNames);

/// 沿路径逐级读取，例如 @[ @\"chat\", @\"displayName\" ]
id _Nullable MSReadValueAtPath(_Nullable id object, NSArray<NSString *> *path);

NSString *_Nullable MSReadString(_Nullable id object, NSArray<NSString *> *candidateNames);
NSDate *_Nullable MSReadDate(_Nullable id object, NSArray<NSString *> *candidateNames);
int64_t MSReadInt64(_Nullable id object, NSArray<NSString *> *candidateNames, int64_t fallback, BOOL * _Nullable found);
BOOL MSReadBool(_Nullable id object, NSArray<NSString *> *candidateNames, BOOL fallback, BOOL * _Nullable found);

/// 把 sms.db 的“2001 起纳秒”等各种时间表示换算成 NSDate
NSDate *_Nullable MSDateFromNumericValue(double raw);

/// 调试用：类名 + ivar 列表 + description 摘要
NSString *MSDebugDump(_Nullable id object);

NS_ASSUME_NONNULL_END
