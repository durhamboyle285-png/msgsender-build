#import <Foundation/Foundation.h>

typedef void (^MSEventSender)(NSString *body, NSString *title, void (^completion)(NSError *));
@class MSConfig;

/// All state, SQLite access, vnode callbacks and transport completions run on one queue.
@interface MSEventService : NSObject
@property (nonatomic, copy) MSConfig *(^configurationProvider)(void);
@property (nonatomic, assign) BOOL reportStatus;
- (instancetype)initWithDatabasePath:(NSString *)databasePath
                           statePath:(NSString *)statePath
                              sender:(MSEventSender)sender;
- (void)start;
- (void)stop;
@end
