#import "MSLogger.h"
#import "MSConfig.h"
#import "MSStatus.h"

#import <unistd.h>

static NSFileHandle *sHandle = nil;
static dispatch_queue_t sLogQueue = nil;
static NSString *sLogPath = nil;

static const unsigned long long kMaxLogSize = 512 * 1024;

static NSString *MSLogDirectory(void) {
    NSString *dir = [[[MSStatus sharedHome] stringByAppendingPathComponent:@"Library"]
                     stringByAppendingPathComponent:@"Logs"];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:dir]) {
        [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    }
    if (![fm fileExistsAtPath:dir]) {
        dir = @"/tmp";
    }
    return dir;
}

static void MSOpenLog(void) {
    if (sLogQueue == NULL) {
        sLogQueue = dispatch_queue_create("com.msgsender.logger", DISPATCH_QUEUE_SERIAL);
    }
    if (sLogPath == nil) {
        sLogPath = [MSLogDirectory() stringByAppendingPathComponent:@"MsgSender.log"];
    }
    if (sHandle == nil) {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSDictionary *attr = [fm attributesOfItemAtPath:sLogPath error:nil];
        if ([attr fileSize] > kMaxLogSize) {
            NSString *backup = [sLogPath stringByAppendingPathExtension:@"1"];
            [fm removeItemAtPath:backup error:nil];
            [fm moveItemAtPath:sLogPath toPath:backup error:nil];
        }
        [fm createFileAtPath:sLogPath contents:nil attributes:nil];
        sHandle = [NSFileHandle fileHandleForWritingAtPath:sLogPath];
        [sHandle seekToEndOfFile];
    }
}

static NSString *MSTimestampString(void) {
    static NSDateFormatter *fmt = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fmt = [[NSDateFormatter alloc] init];
        fmt.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        fmt.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    });
    return [fmt stringFromDate:[NSDate date]];
}

void MSLogWrite(NSString *level, NSString *format, ...) {
    if (format == nil) {
        return;
    }
    va_list args;
    va_start(args, format);
    NSString *body = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    if (level == nil) {
        level = @"INFO";
    }
    NSString *line = [NSString stringWithFormat:@"[%@] [%@] %@\n", MSTimestampString(), level, body];

    dispatch_async(sLogQueue ?: dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        MSOpenLog();
        @try {
            [sHandle writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        } @catch (NSException *e) {
            sHandle = nil;
        }
        NSLog(@"[MsgSender] %@", body);
    });
}

void MSDebugLogWrite(NSString *format, ...) {
    if (![MSConfig current].verboseLog || format == nil) {
        return;
    }
    va_list args;
    va_start(args, format);
    NSString *body = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    MSLogWrite(@"DEBUG", @"%@", body);
}
