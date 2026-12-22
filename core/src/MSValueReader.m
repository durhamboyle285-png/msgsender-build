#import "MSValueReader.h"
#import "MSLogger.h"

#import <objc/runtime.h>

#pragma mark - 名字匹配

static BOOL MSNameMatches(const char *rawName, NSString *wanted) {
    if (rawName == NULL) {
        return NO;
    }
    NSString *name = [NSString stringWithUTF8String:rawName];
    if (name == nil) {
        return NO;
    }
    if ([name hasPrefix:@"_"]) {
        name = [name substringFromIndex:1];
    }
    return [name caseInsensitiveCompare:wanted] == NSOrderedSame;
}

static Ivar MSFindIvar(Class cls, NSString *name) {
    for (Class c = cls; c != Nil; c = class_getSuperclass(c)) {
        unsigned count = 0;
        Ivar *ivars = class_copyIvarList(c, &count);
        for (unsigned i = 0; i < count; i++) {
            if (MSNameMatches(ivar_getName(ivars[i]), name)) {
                free(ivars);
                return ivars[i];
            }
        }
        free(ivars);
    }
    return NULL;
}

#pragma mark - 按类型编码解码

static id MSDecodeBuffer(const void *buffer, const char *encoding) {
    if (buffer == NULL || encoding == NULL || encoding[0] == '\0') {
        return nil;
    }
    switch (encoding[0]) {
        case '@':
        case '#': {
            void *raw = *(void **)buffer;
            return (__bridge id)raw;
        }
        case 'c': return @(*(signed char *)buffer);
        case 'C': return @(*(unsigned char *)buffer);
        case 'B': return @(*(_Bool *)buffer);
        case 's': return @(*(short *)buffer);
        case 'S': return @(*(unsigned short *)buffer);
        case 'i': return @(*(int *)buffer);
        case 'I': return @(*(unsigned int *)buffer);
        case 'l': return @(*(long *)buffer);
        case 'L': return @(*(unsigned long *)buffer);
        case 'q': return @(*(long long *)buffer);
        case 'Q': return @(*(unsigned long long *)buffer);
        case 'f': return @(*(float *)buffer);
        case 'd': return @(*(double *)buffer);
        default:  return nil;   // ^ [ ( { 等一律忽略
    }
}

#pragma mark - ivar / getter

static id MSReadFromIvar(id object, Ivar ivar) {
    const char *encoding = ivar_getTypeEncoding(ivar);
    size_t size = 0, align = 0;
    if (NSGetSizeAndAlignment(encoding, &size, &align) == NULL || size == 0) {
        return nil;
    }
    uintptr_t base = (uintptr_t)(__bridge void *)object;
    if (base == 0) {
        return nil;
    }
    const void *address = (const void *)(base + (uintptr_t)ivar_getOffset(ivar));

    uint8_t stackBuf[64];
    void *buffer = size <= sizeof(stackBuf) ? (void *)stackBuf : calloc(size, 1);
    if (buffer == NULL) {
        return nil;
    }
    memcpy(buffer, address, size);
    id value = MSDecodeBuffer(buffer, encoding);
    if (size > sizeof(stackBuf)) {
        free(buffer);
    }
    return value;
}

static id MSReadFromGetter(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (![object respondsToSelector:selector]) {
        return nil;
    }
    NSMethodSignature *sig = [object methodSignatureForSelector:selector];
    if (sig == nil || sig.numberOfArguments != 2) {
        return nil;
    }
    const char *encoding = sig.methodReturnType;
    size_t size = 0, align = 0;
    if (NSGetSizeAndAlignment(encoding, &size, &align) == NULL || size == 0) {
        return nil;
    }
    if (encoding[0] == 'v') {
        return nil;
    }

    NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:sig];
    [invocation setTarget:object];
    [invocation setSelector:selector];
    @try {
        [invocation invoke];
    } @catch (NSException *e) {
        MSLogDebug(@"getter %@ 抛出异常: %@", name, e.reason);
        return nil;
    }

    uint8_t stackBuf[64];
    void *buffer = size <= sizeof(stackBuf) ? (void *)stackBuf : calloc(size, 1);
    if (buffer == NULL) {
        return nil;
    }
    memset(buffer, 0, size);
    [invocation getReturnValue:buffer];
    id value = MSDecodeBuffer(buffer, encoding);
    if (size > sizeof(stackBuf)) {
        free(buffer);
    }
    return value;
}

#pragma mark - 对外接口

id MSReadValue(id object, NSArray<NSString *> *candidateNames) {
    if (object == nil || candidateNames.count == 0) {
        return nil;
    }
    Class cls = object_getClass(object);
    for (NSString *name in candidateNames) {
        Ivar ivar = MSFindIvar(cls, name);
        if (ivar != NULL) {
            id value = MSReadFromIvar(object, ivar);
            if (value != nil && value != [NSNull null]) {
                return value;
            }
        }
    }
    for (NSString *name in candidateNames) {
        id value = MSReadFromGetter(object, name);
        if (value != nil && value != [NSNull null]) {
            return value;
        }
    }
    return nil;
}

id MSReadValueAtPath(id object, NSArray<NSString *> *path) {
    id current = object;
    for (NSString *segment in path) {
        current = MSReadValue(current, @[segment]);
        if (current == nil) {
            return nil;
        }
    }
    return current;
}

static id MSCoerceToString(id value) {
    if (value == nil) {
        return nil;
    }
    if ([value isKindOfClass:[NSString class]]) {
        return value;
    }
    if ([value isKindOfClass:[NSNumber class]]) {
        return [value description];
    }
    if ([value isKindOfClass:[NSMutableString class]]) {
        return value;
    }
    id text = MSReadValue(value, @[ @"string" ]);
    if ([text isKindOfClass:[NSString class]]) {
        return text;
    }
    return nil;
}

NSString *MSReadString(id object, NSArray<NSString *> *candidateNames) {
    id value = MSReadValue(object, candidateNames);
    NSString *text = MSCoerceToString(value);
    if (text.length == 0) {
        return nil;
    }
    return text;
}

int64_t MSReadInt64(id object, NSArray<NSString *> *candidateNames, int64_t fallback, BOOL *found) {
    id value = MSReadValue(object, candidateNames);
    if ([value isKindOfClass:[NSNumber class]]) {
        if (found) *found = YES;
        return (int64_t)[value longLongValue];
    }
    NSString *text = MSCoerceToString(value);
    if (text.length) {
        NSScanner *scanner = [NSScanner scannerWithString:text];
        long long parsed = 0;
        if ([scanner scanLongLong:&parsed] && scanner.scanLocation == (NSInteger)text.length) {
            if (found) *found = YES;
            return parsed;
        }
    }
    if (found) *found = NO;
    return fallback;
}

BOOL MSReadBool(id object, NSArray<NSString *> *candidateNames, BOOL fallback, BOOL *found) {
    id value = MSReadValue(object, candidateNames);
    if ([value isKindOfClass:[NSNumber class]]) {
        if (found) *found = YES;
        return [value boolValue];
    }
    NSString *text = MSCoerceToString(value);
    if (text.length) {
        NSString *lower = text.lowercaseString;
        if ([lower isEqualToString:@"yes"] || [lower isEqualToString:@"true"]) {
            if (found) *found = YES;
            return YES;
        }
        if ([lower isEqualToString:@"no"] || [lower isEqualToString:@"false"]) {
            if (found) *found = YES;
            return NO;
        }
    }
    if (found) *found = NO;
    return fallback;
}

/// sms.db 用 2001 起的纳秒，ChatKit 里可能是 NSDate / 秒 / 毫秒，按落在合理年份的那一种解释
NSDate *MSDateFromNumericValue(double raw) {
    static const double kMinUnix = 946684800.0;    // 2000-01-01
    static const double kMaxUnix = 4102444800.0;   // 2100-01-01
    static const double k2001Epoch = 978307200.0;

    struct { double divisor; double epoch; } hypotheses[] = {
        { 1e9, k2001Epoch },   // 纳秒 @ 2001（sms.db）
        { 1.0, k2001Epoch },   // 秒   @ 2001
        { 1e3, 0.0 },          // 毫秒 @ 1970
        { 1.0, 0.0 },          // 秒   @ 1970
        { 1e6, k2001Epoch },   // 微秒 @ 2001
        { 1e9, 0.0 },          // 纳秒 @ 1970
    };
    for (size_t i = 0; i < sizeof(hypotheses) / sizeof(hypotheses[0]); i++) {
        double unix = raw / hypotheses[i].divisor + hypotheses[i].epoch;
        if (unix >= kMinUnix && unix <= kMaxUnix) {
            return [NSDate dateWithTimeIntervalSince1970:unix];
        }
    }
    return nil;
}

NSDate *MSReadDate(id object, NSArray<NSString *> *candidateNames) {
    id value = MSReadValue(object, candidateNames);
    if ([value isKindOfClass:[NSDate class]]) {
        return value;
    }
    if ([value isKindOfClass:[NSNumber class]]) {
        return MSDateFromNumericValue([value doubleValue]);
    }
    NSString *text = MSCoerceToString(value);
    if (text.length) {
        return MSDateFromNumericValue([text doubleValue]);
    }
    return nil;
}

NSString *MSDebugDump(id object) {
    if (object == nil) {
        return @"(nil)";
    }
    Class cls = object_getClass(object);
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (Class c = cls; c != Nil; c = class_getSuperclass(c)) {
        unsigned count = 0;
        Ivar *ivars = class_copyIvarList(c, &count);
        for (unsigned i = 0; i < count; i++) {
            const char *n = ivar_getName(ivars[i]);
            const char *t = ivar_getTypeEncoding(ivars[i]);
            [names addObject:[NSString stringWithFormat:@"%s:%s", n ?: "?", t ?: "?"]];
        }
        free(ivars);
        if (c == [NSObject class]) {
            break;
        }
    }
    NSString *desc = [object description] ?: @"";
    if (desc.length > 240) {
        desc = [[desc substringToIndex:240] stringByAppendingString:@"…"];
    }
    return [NSString stringWithFormat:@"%@ ivars=[%@] desc=%@",
                                       NSStringFromClass(cls), [names componentsJoinedByString:@", "], desc];
}
