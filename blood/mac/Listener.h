#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Says on the main queue when the terminal has something to read.
///
/// A dispatch source is the usual way, but on macOS 26 one for a terminal can go quiet during heavy
/// output while there is more to read, and stay quiet for up to a minute. Asking again each time
/// can't miss it, because the answer is about now and not about what has changed.
@interface DRMListener : NSObject
/// Keeps a copy of `terminal`, so it never watches a number someone else has closed and reused.
- (nullable instancetype)initWithTerminal:(int)terminal heard:(void (^)(void))heard;
/// On the main queue. `heard` isn't called again.
- (void)stop;
@end

NS_ASSUME_NONNULL_END
