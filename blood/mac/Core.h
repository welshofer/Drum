#import <AppKit/AppKit.h>
#import "Drum.h"

NS_ASSUME_NONNULL_BEGIN

/// The Blood library, in Cocoa's terms. Everything Drum decides is decided on the other side;
/// this passes events in, and hands back the effects Blood asks for.
@interface DRMCore : NSObject
@property (readonly) uint64_t app;
/// Called for each effect, in order.
@property (copy, nullable) void (^effect)(NSDictionary<NSString *, id> *effect);
/// Called when the next moment something is due may have changed.
@property (copy, nullable) void (^schedule)(void);

- (nullable instancetype)initWithDefaults:(NSUserDefaults *)defaults;
/// Run waiting effects and reschedule. Call after anything that changes the app.
- (void)settle;
- (void)close;
/// Ask the system what is in front in the terminal, and tell Blood. With `folder`, also where the
/// shell is, which can take a while on a network volume and so happens elsewhere.
- (void)lookAtShellAndFolder:(BOOL)folder;
- (void)check:(NSDictionary<NSString *, NSString *> *)what;

- (NSString *)text:(NSString *)what;
- (nullable id)json:(NSString *)what;
- (NSData *)take:(uint64_t)length;
- (void)set:(NSString *)what on:(BOOL)on;
- (void)command:(NSString *)name;
- (BOOL)can:(NSString *)name;
- (BOOL)is:(NSString *)name;
- (void)change:(NSString *)control to:(NSString *)value;
- (void)insert:(NSString *)text;
- (void)paste:(NSString *)text;
/// NO when the files are refused.
- (BOOL)drop:(NSArray<NSURL *> *)files;
- (void)search:(NSString *)query options:(uint32_t)options;
/// What went wrong, or nil.
- (nullable NSString *)addProfile:(nullable NSData *)file;
@end

/// The one clock Drum uses.
double DRMNow(void);

NS_ASSUME_NONNULL_END
