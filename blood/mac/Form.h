#import "Core.h"

NS_ASSUME_NONNULL_BEGIN

/// One settings tab, drawn from the description Blood gives of it.
@interface DRMForm : NSViewController
- (instancetype)initWithCore:(DRMCore *)core tab:(NSString *)tab;
- (void)refresh;
@end

NS_ASSUME_NONNULL_END
