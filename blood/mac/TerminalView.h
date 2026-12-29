#import <AppKit/AppKit.h>
#import "Core.h"

NS_ASSUME_NONNULL_BEGIN

/// The glass: keyboard, mouse, input methods, VoiceOver and the layer the picture lands in.
@interface DRMTerminalView : NSView <NSTextInputClient, NSMenuItemValidation, NSServicesMenuRequestor>
- (nullable instancetype)initWithCore:(DRMCore *)core error:(NSError **)error;
- (instancetype)initWithFrame:(NSRect)frame NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
/// The font, its size or the display changed.
- (void)refont;
/// Draw a frame, or go to sleep until the next thing is due.
- (void)wake;
/// Tell VoiceOver the text moved.
- (void)announce;
- (nullable NSBitmapImageRep *)snapshot;
@end

NS_ASSUME_NONNULL_END
