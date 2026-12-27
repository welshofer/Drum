#import "Core.h"

NS_ASSUME_NONNULL_BEGIN

@class DRMTerminalView;

@interface DRMApp : NSObject <NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation>
- (instancetype)initWithDefaults:(NSUserDefaults *)defaults;
@property (readonly) DRMCore *core;
@property (readonly) DRMTerminalView *terminal;
@property (readonly) NSWindow *window;
@end

NS_ASSUME_NONNULL_END
