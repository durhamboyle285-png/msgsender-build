#import "MSMessage.h"
#import "MSConfig.h"
#import "MSValueReader.h"
#import "MSLogger.h"

#import <objc/runtime.h>

static NSArray<NSString *> *MSNameKeys(void) {
    return @[ @"displayName", @"name", @"firstLast", @"CNName", @"personName", @"display" ];
}

static NSArray<NSString *> *MSAddressKeys(void) {
    return @[ @"unescapedAddress", @"address", @"phoneNumber", @"emailAddress",
              @"ID", @"uniqueName", @"email", @"number", @"value" ];
}

static NSArray<NSString *> *MSSenderContainerKeys(void) {
    return @[ @"sender", @"handle", @"from", @"person", @"center" ];
}

static NSString *MSTrim(NSString *s) {
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static BOOL MSLooksLikeAddress(NSString *s) {
    if (s.length == 0) {
        return NO;
    }
    if ([s containsString:@"@"]) {
        return YES;
    }
    NSUInteger digits = 0;
    NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
    for (NSUInteger i = 0; i < s.length; i++) {
        if (![nonDigits characterIsMember:[s characterAtIndex:i]]) {
            digits++;
        }
    }
    return digits >= 7;
}

static void MSAppendStrings(id obj, NSArray<NSString *> *keys, NSMutableArray<NSString *> *out, NSUInteger depth) {
    if (obj == nil || depth > 3) {
        return;
    }
    if ([obj isKindOfClass:[NSString class]]) {
        NSString *s = MSTrim(obj);
        if (s.length && ![out containsObject:s]) {
            [out addObject:s];
        }
        return;
    }
    if ([obj isKindOfClass:[NSNumber class]]) {
        NSString *s = [obj stringValue];
        if (s.length && ![out containsObject:s]) {
            [out addObject:s];
        }
        return;
    }
    if ([obj isKindOfClass:[NSArray class]] || [obj isKindOfClass:[NSSet class]]) {
        for (id element in obj) {
            MSAppendStrings(element, keys, out, depth + 1);
        }
        return;
    }
    if ([obj isKindOfClass:[NSDate class]] || [obj isKindOfClass:[NSData class]]) {
        return;
    }
    // NSAttributedString 之类
    id text = MSReadValue(obj, @[ @"string" ]);
    if ([text isKindOfClass:[NSString class]]) {
        MSAppendStrings(text, keys, out, depth);
        return;
    }
    for (NSString *key in keys) {
        id value = MSReadValue(obj, @[ key ]);
        if (value != nil) {
            MSAppendStrings(value, keys, out, depth + 1);
        }
    }
}

static NSString *_Nullable MSPickAddress(NSArray<NSString *> *candidates) {
    for (NSString *s in candidates) {
        if (MSLooksLikeAddress(s)) {
            return s;
        }
    }
    return nil;
}

static NSString *_Nullable MSPickName(NSArray<NSString *> *candidates, NSString *_Nullable address) {
    for (NSString *s in candidates) {
        if (s.length == 0 || [s isEqualToString:address]) {
            continue;
        }
        if (MSLooksLikeAddress(s)) {
            continue;
        }
        // 纯数字往往是 handle_id / rowid 这类内部编号
        if ([s stringByTrimmingCharactersInSet:[NSCharacterSet decimalDigitCharacterSet]].length == 0) {
            continue;
        }
        // 过滤掉 “<ChatMessage: 0x...>” 之类的 description
        if ([s containsString:@"0x"] && [s containsString:@" "]) {
            continue;
        }
        return s;
    }
    return nil;
}

@implementation MSMessage

+ (instancetype)messageFromPrivateObject:(id)raw assumedFromMe:(BOOL)fromMeHint source:(NSString *)source {
    if (raw == nil) {
        return nil;
    }

    // ChatMessageReceivedNotification 之类的外壳先剥掉
    NSString *className = NSStringFromClass(object_getClass(raw)) ?: @"";
    if ([className containsString:@"Notification"] || [className containsString:@"Received"]) {
        id inner = MSReadValue(raw, @[ @"message", @"chatMessage", @"receivedMessage" ]);
        if (inner && inner != raw) {
            raw = inner;
        } else {
            id list = MSReadValue(raw, @[ @"messages" ]);
            if ([list isKindOfClass:[NSArray class]] && [(NSArray *)list count] > 0) {
                raw = [(NSArray *)list firstObject];
            }
        }
    }

    MSMessage *msg = [[MSMessage alloc] init];
    msg.source = source ?: @"hook";

    msg.guid = MSReadString(raw, @[ @"guid", @"messageGuid", @"GUID" ]);
    msg.rowId = MSReadInt64(raw, @[ @"rowId", @"ROWID", @"rowid", @"messageID", @"databaseId" ], 0, NULL);

    msg.text = MSReadString(raw, @[ @"text", @"attributedText", @"body", @"content", @"plainText" ]);
    msg.date = MSReadDate(raw, @[ @"date", @"dateSent", @"timestamp", @"time", @"sentDate" ]);

    msg.fromMe = MSReadBool(raw, @[ @"isFromMe", @"fromMe", @"isOutgoing", @"isSent" ], fromMeHint, NULL);

    msg.service = MSReadString(raw, @[ @"service", @"serviceName", @"chatService", @"channel" ]);

    id attachments = MSReadValue(raw, @[ @"attachments" ]);
    if ([attachments isKindOfClass:[NSArray class]]) {
        msg.attachmentCount = [(NSArray *)attachments count];
    } else if ([attachments isKindOfClass:[NSSet class]]) {
        msg.attachmentCount = [(NSSet *)attachments count];
    }
    BOOL foundAtt = NO;
    NSInteger attCount = MSReadInt64(raw, @[ @"attachmentCount", @"attachment_count" ], 0, &foundAtt);
    if (foundAtt && attCount > msg.attachmentCount) {
        msg.attachmentCount = (NSUInteger)attCount;
    }

    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSMutableArray<NSString *> *addresses = [NSMutableArray array];
    MSAppendStrings(raw, MSNameKeys(), names, 1);
    MSAppendStrings(raw, MSAddressKeys(), addresses, 1);
    for (NSString *container in MSSenderContainerKeys()) {
        id obj = MSReadValue(raw, @[ container ]);
        // handle_id 之类是数字，不是联系人对象
        if (obj == nil || [obj isKindOfClass:[NSNumber class]]) {
            continue;
        }
        MSAppendStrings(obj, MSNameKeys(), names, 2);
        MSAppendStrings(obj, MSAddressKeys(), addresses, 2);
    }

    NSString *address = MSPickAddress(addresses);
    msg.senderAddress = address;
    NSString *name = MSPickName(names, address);
    msg.senderName = name;
    if (msg.senderAddress == nil && msg.senderName != nil && addresses.count) {
        msg.senderAddress = addresses.firstObject;
    }

    // 群聊名：chat/thread 且 participants > 2
    id chat = MSReadValue(raw, @[ @"chat", @"thread" ]);
    if (chat != nil) {
        BOOL foundGroupFlag = NO;
        BOOL isGroup = MSReadBool(chat, @[ @"isGroup", @"group" ], NO, &foundGroupFlag);
        id participants = MSReadValue(chat, @[ @"participants", @"participantsNoBots" ]);
        NSUInteger count = 0;
        if ([participants isKindOfClass:[NSArray class]]) {
            count = [(NSArray *)participants count];
        } else if ([participants isKindOfClass:[NSSet class]]) {
            count = [(NSSet *)participants count];
        }
        NSMutableArray<NSString *> *chatNames = [NSMutableArray array];
        MSAppendStrings(chat, MSNameKeys(), chatNames, 2);
        NSString *chatName = MSPickName(chatNames, nil);
        if ((isGroup || count > 2) && chatName.length) {
            msg.groupName = chatName;
        } else if (msg.senderName == nil && chatName.length) {
            msg.senderName = chatName;
        }
    }

    if (msg.guid == nil && msg.rowId == 0 && msg.text == nil && msg.attachmentCount == 0) {
        MSLogDebug(@"没能在私有对象里取到字段: %@", MSDebugDump(raw));
        return nil;
    }
    return msg;
}

- (NSString *)dedupeKey {
    if (self.guid.length) {
        return [@"g:" stringByAppendingString:self.guid];
    }
    if (self.rowId > 0) {
        return [NSString stringWithFormat:@"r:%lld", self.rowId];
    }
    NSUInteger hash = self.text.hash ^ (self.senderAddress ?: @"").hash ^ (NSUInteger)self.date.timeIntervalSince1970;
    return [NSString stringWithFormat:@"h:%lu:%@", (unsigned long)hash, self.text ?: @""];
}

- (NSString *)senderMatchKey {
    NSMutableArray *parts = [NSMutableArray array];
    if (self.senderAddress.length) [parts addObject:self.senderAddress];
    if (self.senderName.length) [parts addObject:self.senderName];
    if (self.groupName.length) [parts addObject:self.groupName];
    return [[parts componentsJoinedByString:@" "] lowercaseString];
}

- (BOOL)isSendable {
    return self.text.length > 0 || self.attachmentCount > 0;
}

- (NSString *)timeString {
    static NSDateFormatter *fmt = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fmt = [[NSDateFormatter alloc] init];
        fmt.locale = [NSLocale currentLocale];
        fmt.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    });
    return self.date ? [fmt stringFromDate:self.date] : @"未知时间";
}

- (NSString *)senderLine {
    if (self.fromMe) {
        NSString *to = self.senderAddress ?: @"未知号码";
        return [NSString stringWithFormat:@"📤 我发出 → %@", to];
    }
    NSString *address = self.senderAddress ?: @"未知号码";
    if (self.senderName.length && ![self.senderName isEqualToString:address]) {
        return [NSString stringWithFormat:@"👤 %@ (%@)", self.senderName, address];
    }
    return [NSString stringWithFormat:@"👤 %@", address];
}

- (NSString *)truncatedBodyWithLimit:(NSInteger)limit {
    NSString *body = self.text;
    if (body.length == 0) {
        return self.attachmentCount > 0 ? @"（附件消息，无文字内容）" : @"（空消息）";
    }
    body = [body stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ((NSInteger)body.length > limit) {
        body = [[body substringToIndex:(NSUInteger)limit] stringByAppendingFormat:@"…（共 %lu 字，已截断）",
                (unsigned long)body.length];
    }
    return body;
}

+ (NSString *)normalizedDeviceName:(NSString *)deviceName {
    NSArray *parts = [(deviceName ?: @"") componentsSeparatedByCharactersInSet:
                      [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray *words = [NSMutableArray array];
    for (NSString *part in parts) if (part.length) [words addObject:part];
    NSString *name = [words componentsJoinedByString:@" "];
    if (name.length > 40) {
        name = [name substringWithRange:[name rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 40)]];
    }
    return name;
}

+ (NSString *)notificationTitleForDeviceName:(NSString *)deviceName fromMe:(BOOL)fromMe {
    NSString *name = [self normalizedDeviceName:deviceName];
    NSString *title = fromMe ? @"📤 我发出的消息" : @"📩 新消息";
    return name.length ? [title stringByAppendingFormat:@" · %@", name] : title;
}

- (NSString *)feishuCardTitleWithConfig:(MSConfig *)config {
    return [MSMessage notificationTitleForDeviceName:config.deviceName fromMe:self.fromMe];
}

- (NSString *)verificationCode {
    if (!self.text.length) return nil;
    static NSRegularExpression *numbers, *keywords, *units;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        numbers = [NSRegularExpression regularExpressionWithPattern:
            @"(?<![\\p{Nd}A-Za-z])(?:[0-9]{6}|[0-9]{4})(?![\\p{Nd}A-Za-z])" options:0 error:nil];
        keywords = [NSRegularExpression regularExpressionWithPattern:
            @"验证码|驗證碼|校验码|校驗碼|动态码|動態碼|认证码|認證碼|安全码|登录码|登入碼|一次性密码|动态密码|"
             "(?<![A-Za-z])(?:verification\\s+code|security\\s+code|login\\s+code|auth(?:entication)?\\s+code|"
             "one[ -]?time(?:\\s+(?:password|code))?|otp|passcode|code|pin)(?![A-Za-z])"
            options:NSRegularExpressionCaseInsensitive error:nil];
        units = [NSRegularExpression regularExpressionWithPattern:
            @"^\\s*(?:年|月|日|小时|小時|分钟|分鐘|分|秒|元|美元|人民币|人民幣|%|％)"
            options:0 error:nil];
    });
    NSString *text = self.text;
    NSArray<NSTextCheckingResult *> *candidates = [numbers matchesInString:text options:0 range:NSMakeRange(0, text.length)];
    NSArray<NSTextCheckingResult *> *labels = [keywords matchesInString:text options:0 range:NSMakeRange(0, text.length)];
    NSMutableSet<NSString *> *bestCodes = [NSMutableSet set];
    NSUInteger bestDistance = NSUIntegerMax;
    for (NSTextCheckingResult *candidate in candidates) {
        NSRange r = candidate.range;
        NSString *code = [text substringWithRange:r];
        if ([MSTrim(text) isEqual:code]) return code;
        // Don't turn dates, durations or amounts into a confidently wrong OTP.
        NSString *tail = [text substringFromIndex:NSMaxRange(r)];
        if ([units firstMatchInString:tail options:0 range:NSMakeRange(0, tail.length)]) continue;
        BOOL decimalBefore = r.location >= 2 && [text characterAtIndex:r.location - 1] == '.' &&
                             [[NSCharacterSet decimalDigitCharacterSet] characterIsMember:[text characterAtIndex:r.location - 2]];
        BOOL decimalAfter = tail.length >= 2 && [tail characterAtIndex:0] == '.' &&
                            [[NSCharacterSet decimalDigitCharacterSet] characterIsMember:[tail characterAtIndex:1]];
        if (decimalBefore || decimalAfter) continue;
        NSUInteger distance = NSUIntegerMax;
        for (NSTextCheckingResult *label in labels) {
            NSUInteger gap = NSMaxRange(label.range) <= r.location ? r.location - NSMaxRange(label.range)
                           : (NSMaxRange(r) <= label.range.location ? label.range.location - NSMaxRange(r) : NSUIntegerMax);
            if (gap < distance) distance = gap;
        }
        if (distance > 32) continue;
        if (distance < bestDistance) {
            bestDistance = distance;
            [bestCodes removeAllObjects];
        }
        if (distance == bestDistance) [bestCodes addObject:code];
    }
    return bestCodes.count == 1 ? bestCodes.anyObject : nil;
}

- (NSString *)feishuTextWithConfig:(MSConfig *)config {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    [lines addObject:[self senderLine]];
    if (self.groupName.length) {
        [lines addObject:[NSString stringWithFormat:@"👥 会话：%@", self.groupName]];
    }
    [lines addObject:[NSString stringWithFormat:@"🕒 %@", [self timeString]]];

    if (config.includeBody) {
        NSString *code = config.extractVerificationCode ? [self verificationCode] : nil;
        if (code.length) [lines addObject:[NSString stringWithFormat:@"🔑 验证码：%@", code]];
        [lines addObject:[NSString stringWithFormat:@"💬 %@", [self truncatedBodyWithLimit:config.maxTextLength]]];
    } else {
        [lines addObject:@"💬 （设置里关闭了正文，只显示有新消息）"];
    }
    if (self.attachmentCount > 0) {
        [lines addObject:[NSString stringWithFormat:@"📎 附件 %lu 个", (unsigned long)self.attachmentCount]];
    }
    if (config.verboseLog && self.rowId > 0) {
        [lines addObject:[NSString stringWithFormat:@"ℹ️ sms.db #%lld · %@", self.rowId, self.source ?: @"hook"]];
    }
    return [lines componentsJoinedByString:@"\n"];
}

- (NSString *)shortDescription {
    return [NSString stringWithFormat:@"%@ | %@ | %@ | %@ | %lu附件",
                                      self.fromMe ? @"→" : @"←",
                                      self.senderAddress ?: self.senderName ?: @"?",
                                      self.service ?: @"?",
                                      self.date ? [self timeString] : @"?",
                                      (unsigned long)self.attachmentCount];
}

@end
