#import "Core.h"

NS_ASSUME_NONNULL_BEGIN

/// Search over the top right corner of the glass.
@interface DRMFindBar : NSVisualEffectView
- (instancetype)initWithCore:(DRMCore *)core;
@property (copy, nullable) void (^closed)(void);
- (void)open;
/// Show the count again after output moved the matches.
- (void)refresh;
@end

NS_ASSUME_NONNULL_END
