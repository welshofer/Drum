#import <QuartzCore/QuartzCore.h>
#import "Core.h"
#import "Glyphs.h"

NS_ASSUME_NONNULL_BEGIN

/// Puts Blood's rectangles through CRT.metal and into a layer.
@interface DRMRenderer : NSObject
@property (nonatomic) DRMGlyphs *glyphs;
/// While the window is being dragged, frames keep in step with its edge.
@property (nonatomic) BOOL resizing;

- (nullable instancetype)initWithCore:(DRMCore *)core error:(NSError **)error;
- (void)attach:(CAMetalLayer *)layer;
/// Draw what `drum_draw` prepared.
/// YES when it had to wait: the next frame is best left out, so that the display catches up.
- (BOOL)drawAt:(double)now;
/// The same frame as an image, for tests.
- (nullable NSBitmapImageRep *)snapshotOf:(CGSize)pixels at:(double)now;
@end

NS_ASSUME_NONNULL_END
