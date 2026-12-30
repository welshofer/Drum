#import "Glyphs.h"
#import <CoreText/CoreText.h>

enum { Bold = 1, Italic = 2 };

@implementation DRMGlyphs {
    double _scale;
    NSFont *_fonts[4];
    /// Faces without a bold are struck twice, a dot apart, as a video terminal did it; faces
    /// without an italic are leaned over.
    BOOL _strike[4], _lean[4];
}

- (instancetype)initWithFace:(uint32_t)face size:(double)size scale:(double)scale {
    if (!(self = [super init])) return nil;
    _scale = scale;
    NSArray<NSString *> *names = @[@"Glass_TTY_VT220", @"Px437_IBM_VGA_8x16"];
    double pixels = size * scale;
    NSFont *plain = face < names.count ? [NSFont fontWithName:names[face] size:pixels] : nil;
    if (plain && face == 0) {
        // The VT220 had other characters in these places, or none, and so does its font: Œ for ×,
        // and a small "A0" for a no-break space. Without them, another font has the right ones.
        NSMutableCharacterSet *right = [plain.coveredCharacterSet mutableCopy];
        [right removeCharactersInString:@"\u00A0¤¦¨¬®¯´¸¾Ð×ÝÞð÷ýþÿ"];
        NSFontDescriptor *less = [plain.fontDescriptor fontDescriptorByAddingAttributes:@{NSFontCharacterSetAttribute: right}];
        plain = [NSFont fontWithDescriptor:less size:pixels] ?: plain;
    }
    plain = plain ?: [NSFont monospacedSystemFontOfSize:pixels weight:NSFontWeightRegular];
    for (uint32_t style = 0; style < 4; style++) {
        NSFont *font = plain;
        if (style & Bold) font = [self font:font with:NSBoldFontMask missing:&_strike[style]];
        if (style & Italic) font = [self font:font with:NSItalicFontMask missing:&_lean[style]];
        _fonts[style] = font;
    }
    CTFontRef font = (__bridge CTFontRef)plain;
    double ascent = CTFontGetAscent(font) / scale, descent = CTFontGetDescent(font) / scale, leading = CTFontGetLeading(font) / scale;
    NSSize advance = [plain advancementForCGGlyph:CTFontGetGlyphWithName(font, CFSTR("W"))];
    _cellWidth = (uint32_t)MAX(1, round(advance.width));
    _cellHeight = (uint32_t)MAX(1, ceil(ceil(ascent + descent + leading) * scale));
    _baseline = (float)round(_cellHeight - (descent + leading) * scale);
    _thickness = (float)MAX(1, round(CTFontGetUnderlineThickness(font)));
    // Fonts put the underline anywhere; keep it under the baseline and inside the cell.
    double under = _baseline + MAX(scale, -CTFontGetUnderlinePosition(font));
    _underline = (float)MIN(under, _cellHeight - _thickness);
    return self;
}

- (NSFont *)font:(NSFont *)font with:(NSFontTraitMask)trait missing:(BOOL *)missing {
    NSFont *found = [NSFontManager.sharedFontManager convertFont:font toHaveTrait:trait];
    *missing = !([NSFontManager.sharedFontManager traitsOfFont:found] & trait);
    return *missing ? font : found;
}

- (NSData *)draw:(NSString *)text style:(uint32_t)style cells:(uint32_t)cells width:(uint32_t)width height:(uint32_t)height {
    NSMutableData *pixels = [NSMutableData dataWithLength:(NSUInteger)width * height * 4];
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cg = CGBitmapContextCreate(pixels.mutableBytes, width, height, 8, width * 4, space,
                                            (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!cg) return pixels;
    NSDictionary *look = @{
        (id)kCTFontAttributeName: _fonts[style & 3], (id)kCTForegroundColorAttributeName: (id)CGColorGetConstantColor(kCGColorWhite),
        (id)kCTLigatureAttributeName: @0,
    };
    NSAttributedString *string = [[NSAttributedString alloc] initWithString:text attributes:look];
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)string);
    double wide = CTLineGetTypographicBounds(line, NULL, NULL, NULL);
    BOOL colour = NO, borrowed = NO;
    for (id run in (__bridge NSArray *)CTLineGetGlyphRuns(line)) {
        NSDictionary *attributes = (__bridge NSDictionary *)CTRunGetAttributes((__bridge CTRunRef)run);
        CTFontRef font = (__bridge CTFontRef)attributes[(id)kCTFontAttributeName];
        if (CTFontGetSymbolicTraits(font) & kCTFontTraitColorGlyphs) colour = YES;
        if (!CFEqual(font, (__bridge CTFontRef)_fonts[style & 3])) borrowed = YES;
    }
    // A character borrowed from another font is centred in its cells, and shrunk if it must be.
    double room = (double)cells * _cellWidth, fit = borrowed && wide > room ? room / wide : 1;
    double left = (width - room) / 2 + (borrowed ? (room - wide * fit) / 2 : 0);
    double top = (height - (double)_cellHeight) / 2;
    CGContextSetAllowsFontSmoothing(cg, false);
    CGContextTranslateCTM(cg, left, height - top - _baseline);
    if (_lean[style & 3]) CGContextConcatCTM(cg, CGAffineTransformMake(1, 0, 0.2, 1, 0, 0));
    CGContextScaleCTM(cg, fit, fit);
    CGContextSetTextPosition(cg, 0, 0);
    CTLineDraw(line, cg);
    if (_strike[style & 3] && !colour) {
        CGContextSetTextPosition(cg, MAX(1, round(_cellWidth / 12.0)), 0);
        CTLineDraw(line, cg);
    }
    CFRelease(line);
    CGContextRelease(cg);
    if (!colour) {
        uint8_t *p = pixels.mutableBytes;
        for (NSUInteger i = 0; i < pixels.length; i += 4) {
            p[i + 1] = p[i + 3];
            p[i] = p[i + 2] = p[i + 3] = 0;
        }
    }
    return pixels;
}
@end
