#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// The terminal font at one size and display scale: its cell, and its characters as pixels.
@interface DRMGlyphs : NSObject
/// Device pixels.
@property (readonly) uint32_t cellWidth, cellHeight;
@property (readonly) float baseline, underline, thickness;

/// `face` is 0 for Glass TTY, 1 for IBM VGA, 2 for the system's monospaced font.
- (instancetype)initWithFace:(uint32_t)face size:(double)size scale:(double)scale;
/// Draws `text` into a slot of `width` by `height`, four bytes a pixel. Ordinary characters come
/// out as coverage in green with no alpha, colour ones as themselves.
- (NSData *)draw:(NSString *)text style:(uint32_t)style cells:(uint32_t)cells width:(uint32_t)width height:(uint32_t)height;
@end

NS_ASSUME_NONNULL_END
