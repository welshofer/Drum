#import "Core.h"

NS_ASSUME_NONNULL_BEGIN

@class DRMTerminalView;

@interface DRMApp : NSObject <NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation>
- (instancetype)initWithDefaults:(NSUserDefaults *)defaults;
@property (readonly) DRMCore *core;
@property (readonly) DRMTerminalView *terminal;
@property (readonly) NSWindow *window;
/// Whether a running program may end. The checks replace it.
@property (copy) BOOL (^question)(void);
@end

NS_ASSUME_NONNULL_END
