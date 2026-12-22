#import "MSFeishuClient.h"
#import "MSConfig.h"
#import "MSLogger.h"
#import "MSStatus.h"
#import "MSMessage.h"

#import <CommonCrypto/CommonHMAC.h>
#import <math.h>

/// 飞书签名：HMAC-SHA256(key = "timestamp\nsecret", data = "") 再 base64
static NSString *MSFeishuSignature(NSString *secret, long long timestamp) {
    NSString *stringToSign = [NSString stringWithFormat:@"%lld\n%@", timestamp, secret];
    NSData *key = [stringToSign dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    static const unsigned char empty[] = { 0 };
    CCHmac(kCCHmacAlgSHA256, key.bytes, key.length, empty, 0, digest);
    NSData *raw = [NSData dataWithBytes:digest length:sizeof(digest)];
    return [raw base64EncodedStringWithOptions:0];
}

@interface MSFeishuClient () {
    NSURLSession *_session;
    dispatch_queue_t _queue;
    NSLock *_lock;
    NSTimeInterval _nextAllowedSendTime;
}
@end

@implementation MSFeishuClient

+ (instancetype)sharedClient {
    static MSFeishuClient *client = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        client = [[MSFeishuClient alloc] init];
    });
    return client;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.msgsender.feishu", DISPATCH_QUEUE_SERIAL);
        _lock = [[NSLock alloc] init];

        NSURLSessionConfiguration *config = [NSURLSessionConfiguration defaultSessionConfiguration];
        config.timeoutIntervalForRequest = 15.0;
        config.timeoutIntervalForResource = 45.0;
        config.HTTPAdditionalHeaders = @{ @"Content-Type": @"application/json; charset=utf-8",
                                          @"User-Agent": @"MsgSender/1.0 (iOS)" };
        NSOperationQueue *delegateQueue = [[NSOperationQueue alloc] init];
        delegateQueue.maxConcurrentOperationCount = 1;
        delegateQueue.name = @"com.msgsender.feishu.session";
        _session = [NSURLSession sessionWithConfiguration:config delegate:nil delegateQueue:delegateQueue];

    }
    return self;
}

#pragma mark - 发送

/// 控制发送频率，避免触发飞书 5次/秒 的限制
- (NSTimeInterval)reserveSendSlotForInterval:(NSTimeInterval)interval {
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    NSTimeInterval due;
    [_lock lock];
    due = MAX(now, _nextAllowedSendTime);
    _nextAllowedSendTime = due + MAX(0.0, interval);
    [_lock unlock];
    return due;
}

- (void)sendText:(NSString *)body
           title:(NSString *)title
      completion:(void (^)(NSError *_Nullable))completion {
    if (body.length == 0) {
        if (completion) {
            completion([NSError errorWithDomain:@"MsgSender" code:-1
                                       userInfo:@{ NSLocalizedDescriptionKey: @"内容为空" }]);
        }
        return;
    }

    MSConfig *cfg = [MSConfig current];
    if (cfg.webhookURL.length == 0) {
        NSError *error = [NSError errorWithDomain:@"MsgSender" code:-3
                                         userInfo:@{ NSLocalizedDescriptionKey:
                                                         @"还没有配置飞书 Webhook（在桌面的 MsgSender App 里填）" }];
        MSLogError(@"%@", error.localizedDescription);
        [MSStatus recordSendFailure:error.localizedDescription];
        if (completion) {
            completion(error);
        }
        return;
    }

    NSURL *url = [NSURL URLWithString:cfg.webhookURL];
    if (url == nil) {
        NSError *error = [NSError errorWithDomain:@"MsgSender" code:-2
                                         userInfo:@{ NSLocalizedDescriptionKey:
                                                         [NSString stringWithFormat:@"Webhook 地址不合法: %@", cfg.webhookURL] }];
        MSLogError(@"%@", error.localizedDescription);
        if (completion) {
            completion(error);
        }
        return;
    }

    NSTimeInterval due = [self reserveSendSlotForInterval:cfg.minSendInterval];
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    int64_t delayNs = (int64_t)(MAX(0.0, due - now) * NSEC_PER_SEC);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delayNs), _queue, ^{
        [self performSendBody:body title:title config:cfg attempt:0 completion:completion];
    });
}

+ (NSDictionary *)payloadForBody:(NSString *)body title:(NSString *)title config:(MSConfig *)cfg {
    NSString *content = body;
    // Old durable entries contain both a title field and the same first body line.
    NSString *oldHeading = title.length ? [title stringByAppendingString:@"\n"] : nil;
    if (oldHeading && [content hasPrefix:oldHeading]) content = [content substringFromIndex:oldHeading.length];
    BOOL incoming = [title isEqual:@"📩 新消息"] || [title hasPrefix:@"📩 新消息 · "];
    BOOL outgoing = [title isEqual:@"📤 我发出的消息"] || [title hasPrefix:@"📤 我发出的消息 · "];
    if (incoming || outgoing) {
        // A device rename must not leave queued headings and footers naming different devices.
        title = [MSMessage notificationTitleForDeviceName:cfg.deviceName fromMe:outgoing];
    }
    if (!cfg.cardLayout && title.length) content = [NSString stringWithFormat:@"%@\n%@", title, content];
    NSString *keyword = cfg.keywordPrefix.length ? [cfg.keywordPrefix stringByAppendingString:@" "] : @"";
    NSString *text = [keyword stringByAppendingString:content];

    NSMutableDictionary *payload = [NSMutableDictionary dictionary];
    if (cfg.cardLayout) {
        NSString *cardTitle = [NSString stringWithFormat:@"%@%@", keyword, title ?: @"📩 新消息"];
        NSString *deviceName = [MSMessage normalizedDeviceName:cfg.deviceName];
        NSString *footer = deviceName.length ? [@"MsgSender · " stringByAppendingString:deviceName] : @"MsgSender";
        payload[@"msg_type"] = @"interactive";
        payload[@"card"] = @{
            @"config": @{ @"enable_forward": @YES },
            @"header": @{ @"title": @{ @"tag": @"plain_text", @"content": cardTitle },
                          @"template": @"turquoise" },
            @"elements": @[
                @{ @"tag": @"div", @"text": @{ @"tag": @"lark_md", @"content": text } },
                @{ @"tag": @"note", @"elements": @[ @{ @"tag": @"plain_text",
                                                       @"content": footer } ] },
            ],
        };
    } else {
        payload[@"msg_type"] = @"text";
        payload[@"content"] = @{ @"text": text };
    }

    if (cfg.signingSecret.length) {
        long long timestamp = (long long)floor([NSDate date].timeIntervalSince1970);
        payload[@"timestamp"] = [NSString stringWithFormat:@"%lld", timestamp];
        payload[@"sign"] = MSFeishuSignature(cfg.signingSecret, timestamp);
    }
    return payload;
}

- (void)performSendBody:(NSString *)body
                  title:(NSString *)title
                 config:(MSConfig *)cfg
                attempt:(NSInteger)attempt
             completion:(void (^_Nullable)(NSError *_Nullable))completion {
    NSURL *url = [NSURL URLWithString:cfg.webhookURL];
    NSDictionary *payload = [[self class] payloadForBody:body title:title config:cfg];
    NSError *jsonError = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:&jsonError];
    if (data == nil) {
        MSLogError(@"构造请求体失败: %@", jsonError.localizedDescription);
        if (completion) {
            completion(jsonError);
        }
        return;
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"POST";
    request.HTTPBody = data;
    request.timeoutInterval = 15.0;

    MSLogDebug(@"POST %@ (第 %ld 次) body=%lu bytes", cfg.webhookURL, (long)(attempt + 1), (unsigned long)data.length);

    void (^handler)(NSData *, NSURLResponse *, NSError *) = ^(NSData *responseData, NSURLResponse *response, NSError *error) {
        NSInteger statusCode = [response isKindOfClass:[NSHTTPURLResponse class]] ? [(NSHTTPURLResponse *)response statusCode] : 0;
        NSString *rawText = responseData.length ? [[NSString alloc] initWithData:responseData encoding:NSUTF8StringEncoding] : @"";
        NSDictionary *json = nil;
        if (rawText.length) {
            id parsed = [NSJSONSerialization JSONObjectWithData:responseData options:0 error:nil];
            if ([parsed isKindOfClass:[NSDictionary class]]) {
                json = parsed;
            }
        }

        NSInteger feishuCode = 0;
        NSString *feishuMessage = nil;
        if (json[@"code"] != nil) {
            feishuCode = [json[@"code"] integerValue];
            feishuMessage = [json[@"msg"] isKindOfClass:[NSString class]] ? json[@"msg"] : nil;
        } else if (json[@"StatusCode"] != nil) {
            feishuCode = [json[@"StatusCode"] integerValue];
            feishuMessage = [json[@"StatusMessage"] isKindOfClass:[NSString class]] ? json[@"StatusMessage"] : nil;
        }

        NSError *finalError = nil;
        BOOL retryable = NO;

        if (error != nil) {
            finalError = error;
            retryable = YES;
        } else if (statusCode >= 500 || statusCode == 429) {
            finalError = [self errorWithCode:statusCode text:[NSString stringWithFormat:@"HTTP %ld", (long)statusCode]];
            retryable = YES;
        } else if (statusCode >= 400) {
            finalError = [self errorWithCode:statusCode text:(feishuMessage ?: rawText)];
        } else if (statusCode < 200 || statusCode >= 300 ||
                   (json[@"code"] == nil && json[@"StatusCode"] == nil)) {
            finalError = [self errorWithCode:-4 text:@"Webhook 没有返回可确认的飞书成功响应"];
            retryable = YES;
        } else if (feishuCode != 0) {
            finalError = [self errorWithCode:feishuCode
                                        text:(feishuMessage ?: [NSString stringWithFormat:@"飞书返回 code=%ld", (long)feishuCode])];
        }

        if (finalError == nil) {
            MSLogDebug(@"飞书推送成功");
            [MSStatus recordSendSuccessWithTitle:title detail:body];
            if (completion) {
                completion(nil);
            }
            return;
        }

        NSInteger retriesLeft = cfg.retryCount - attempt;
        if (retryable && retriesLeft > 0) {
            NSTimeInterval backoff = MIN(60.0, pow(2.0, (double)attempt) * 2.0);
            MSLogError(@"推送失败(%@)，%.0fs 后重试，还剩 %ld 次", finalError.localizedDescription, backoff, (long)retriesLeft);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(backoff * NSEC_PER_SEC)), _queue, ^{
                [self performSendBody:body title:title config:cfg attempt:attempt + 1 completion:completion];
            });
            return;
        }

        MSLogError(@"推送最终失败: %@ 响应=%@", finalError.localizedDescription,
                   rawText.length > 200 ? [rawText substringToIndex:200] : rawText);
        [MSStatus recordSendFailure:finalError.localizedDescription];
        if (completion) {
            completion(finalError);
        }
    };

    [[_session dataTaskWithRequest:request completionHandler:handler] resume];
}

- (NSError *)errorWithCode:(NSInteger)code text:(NSString *)text {
    return [NSError errorWithDomain:@"MsgSender.Feishu" code:code
                           userInfo:@{ NSLocalizedDescriptionKey: text ?: @"未知错误" }];
}

@end
