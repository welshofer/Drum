#import "Core.h"

NS_ASSUME_NONNULL_BEGIN

/// Search over the right end of the first lines, or of the last when it would cover the match.
@interface DRMFindBar : NSVisualEffectView
- (instancetype)initWithCore:(DRMCore *)core;
@property (copy, nullable) void (^closed)(void);
/// Changes when the bar has to move out of the way.
@property (copy, nullable) void (^moved)(BOOL low);
- (void)open;
/// Show the count again after output moved the matches.
- (void)refresh;
@end

NS_ASSUME_NONNULL_END
