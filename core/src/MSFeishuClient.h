#import <Foundation/Foundation.h>
@class MSConfig;

NS_ASSUME_NONNULL_BEGIN

/// 飞书 webhook 传输：文本 / 卡片、签名、单次请求重试。持久队列由 MSEventService 负责。
@interface MSFeishuClient : NSObject

+ (instancetype)sharedClient;

/// 纯排版，不发送请求；卡片标题与正文分离，兼容旧队列中重复的标题行。
+ (NSDictionary *)payloadForBody:(NSString *)body title:(nullable NSString *)title config:(MSConfig *)config;

/// 按当前配置发送，完成后通知调用者，由事件服务决定出队或保留重试。
- (void)sendText:(NSString *)body
           title:(nullable NSString *)title
      completion:(nullable void (^)(NSError *_Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
