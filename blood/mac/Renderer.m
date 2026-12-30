#import "Renderer.h"
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>

enum { QuadFloats = 16, UniformFloats = 28, MaxRows = 1000 };
enum { FrameQuads = 1, FrameGlow = 2, FrameDark = 4 };

/// Longer than this for somewhere to draw means that every frame is still on its way to the display.
static const double Crowded = 0.004;

@implementation DRMRenderer {
    DRMCore *_core;
    CAMetalLayer *_layer;
    id<MTLDevice> _device;
    id<MTLCommandQueue> _queue;
    id<MTLRenderPipelineState> _picturePass, _tubePass, _glassPass;
    id<MTLTexture> _atlas, _picture, _tube, _blank;
    id<MTLBuffer> _quads;
    uint64_t _generation, _quadCount;
    NSMutableDictionary<NSString *, id<MTLTexture>> *_images;
    NSMutableArray<id<MTLTexture>> *_shown;
}

- (nullable instancetype)initWithCore:(DRMCore *)core error:(NSError **)error {
    if (!(self = [super init])) return nil;
    _core = core;
    _device = MTLCreateSystemDefaultDevice();
    _queue = [_device newCommandQueue];
    _images = [NSMutableDictionary new];
    _shown = [NSMutableArray new];
    id<MTLLibrary> library = [_device newDefaultLibraryWithBundle:NSBundle.mainBundle error:error];
    if (!library) return nil;
    _picturePass = [self pass:@"picture" in:library blended:YES error:error];
    _tubePass = [self pass:@"tube" in:library blended:NO error:error];
    _glassPass = [self pass:@"glass" in:library blended:NO error:error];
    if (!_picturePass || !_tubePass || !_glassPass) return nil;
    _blank = [self texture:1 by:1 format:MTLPixelFormatRGBA8Unorm drawn:NO];
    return self;
}

- (nullable id<MTLRenderPipelineState>)pass:(NSString *)name in:(id<MTLLibrary>)library blended:(BOOL)blended error:(NSError **)error {
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [library newFunctionWithName:blended ? @"picture_vertex" : @"screen_vertex"];
    d.fragmentFunction = [library newFunctionWithName:[name stringByAppendingString:@"_fragment"]];
    MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[0];
    c.pixelFormat = MTLPixelFormatBGRA8Unorm;
    c.blendingEnabled = blended;
    c.destinationRGBBlendFactor = c.destinationAlphaBlendFactor = blended ? MTLBlendFactorOneMinusSourceAlpha : MTLBlendFactorZero;
    return [_device newRenderPipelineStateWithDescriptor:d error:error];
}

- (id<MTLTexture>)texture:(NSUInteger)w by:(NSUInteger)h format:(MTLPixelFormat)format drawn:(BOOL)drawn {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:MAX(w, 1u) height:MAX(h, 1u) mipmapped:NO];
    d.usage = drawn ? MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget : MTLTextureUsageShaderRead;
    if (drawn) d.storageMode = MTLStorageModePrivate;
    return [_device newTextureWithDescriptor:d];
}

- (void)attach:(CAMetalLayer *)layer {
    _layer = layer;
    layer.device = _device;
    layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    layer.opaque = YES;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    layer.colorspace = space;
    CGColorSpaceRelease(space);
}

- (void)setResizing:(BOOL)resizing {
    _resizing = resizing;
    _layer.presentsWithTransaction = resizing;
}

// Glyphs and images.

- (void)fillAtlas {
    uint64_t generation = drum_atlas(_core.app);
    if (!_atlas || generation != _generation) {
        // A frame still on the GPU keeps the old texture.
        NSUInteger side = drum_atlas_side(_core.app);
        _atlas = [self texture:side by:side format:MTLPixelFormatRGBA8Unorm drawn:NO];
        _generation = generation;
    }
    uint32_t job[7];
    for (uint32_t kind = drum_job(_core.app, job, 7); kind; kind = drum_job(_core.app, job, 7)) {
        NSData *body = [_core take:job[6]], *pixels = nil;
        NSUInteger w = job[2], h = job[3];
        if (kind == 1) {
            NSString *text = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] ?: @"\uFFFD";
            pixels = [_glyphs draw:text style:job[4] cells:job[5] width:job[2] height:job[3]];
        } else {
            NSMutableData *green = [NSMutableData dataWithLength:w * h * 4];
            const uint8_t *from = body.bytes;
            uint8_t *to = green.mutableBytes;
            for (NSUInteger i = 0; i < MIN(body.length, w * h); i++) to[i * 4 + 1] = from[i];
            pixels = green;
        }
        [_atlas replaceRegion:MTLRegionMake2D(job[0], job[1], w, h) mipmapLevel:0 withBytes:pixels.bytes bytesPerRow:w * 4];
    }
}

- (void)loadImages {
    [_shown removeAllObjects];
    NSMutableSet<NSString *> *used = [NSMutableSet new];
    uint64_t info[5];
    for (uint64_t i = 0; drum_image(_core.app, i, false, info, 5); i++) {
        NSString *key = [NSString stringWithFormat:@"%llu.%llu", info[0], info[1]];
        id<MTLTexture> texture = _images[key];
        if (!texture) {
            NSData *body = [_core take:drum_image(_core.app, i, true, info, 5)];
            texture = [self image:body width:info[2] height:info[3] format:info[4]] ?: _blank;
            _images[key] = texture;
        }
        [used addObject:key];
        [_shown addObject:texture];
    }
    // Scrolling back and forth shouldn't decode a picture again; a long session shouldn't keep them all.
    if (_images.count > 32) {
        for (NSString *key in _images.allKeys) if (![used containsObject:key]) [_images removeObjectForKey:key];
    }
}

/// The texture is as large as the program said the image is, so its rectangles are in the right
/// units even when the file itself is another size.
- (nullable id<MTLTexture>)image:(NSData *)body width:(uint64_t)w height:(uint64_t)h format:(uint64_t)format {
    if (!w || !h || w > 16384 || h > 16384) return nil;
    NSMutableData *pixels = [NSMutableData dataWithLength:w * h * 4];
    uint8_t *to = pixels.mutableBytes;
    if (format == 100) {
        CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)body, NULL);
        CGImageRef image = source ? CGImageSourceCreateImageAtIndex(source, 0, NULL) : NULL;
        if (source) CFRelease(source);
        if (!image) return nil;
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef cg = CGBitmapContextCreate(to, w, h, 8, w * 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        CGColorSpaceRelease(space);
        if (cg) CGContextDrawImage(cg, CGRectMake(0, 0, w, h), image);
        CGContextRelease(cg);
        CGImageRelease(image);
    } else {
        NSUInteger step = format / 8;
        if (body.length < w * h * step) return nil;
        const uint8_t *from = body.bytes;
        for (NSUInteger i = 0; i < w * h; i++) {
            NSUInteger a = step == 4 ? from[i * step + 3] : 255;
            for (NSUInteger k = 0; k < 3; k++) to[i * 4 + k] = (uint8_t)(from[i * step + k] * a / 255);
            to[i * 4 + 3] = (uint8_t)a;
        }
    }
    id<MTLTexture> texture = [self texture:w by:h format:MTLPixelFormatRGBA8Unorm drawn:NO];
    [texture replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:to bytesPerRow:w * 4];
    return texture;
}

// Frames.

- (id<MTLRenderCommandEncoder>)encode:(id<MTLCommandBuffer>)work into:(id<MTLTexture>)target {
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor new];
    d.colorAttachments[0].texture = target;
    d.colorAttachments[0].loadAction = MTLLoadActionClear;
    d.colorAttachments[0].storeAction = MTLStoreActionStore;
    d.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
    return [work renderCommandEncoderWithDescriptor:d];
}

- (void)copyQuads {
    float none = 0;
    _quadCount = drum_quads(_core.app, &none, 0);
    NSUInteger floats = _quadCount * QuadFloats;
    // A new buffer each time: the GPU may still be reading the last one.
    _quads = [_device newBufferWithLength:MAX(floats, 1u) * sizeof(float) options:MTLResourceStorageModeShared];
    drum_quads(_core.app, _quads.contents, floats);
}

- (void)picture:(id<MTLCommandBuffer>)work into:(id<MTLTexture>)target uniforms:(const float *)uniforms {
    id<MTLRenderCommandEncoder> e = [self encode:work into:target];
    [e setRenderPipelineState:_picturePass];
    [e setVertexBuffer:_quads offset:0 atIndex:0];
    [e setVertexBytes:uniforms length:UniformFloats * sizeof(float) atIndex:1];
    [e setFragmentTexture:_atlas atIndex:0];
    [e setFragmentTexture:_blank atIndex:1];
    const float *q = _quads.contents;
    // One draw for each run of rectangles that share an image, which is nearly always all of them.
    for (NSUInteger from = 0; from < _quadCount;) {
        BOOL image = q[from * QuadFloats + 12] == 2;
        NSUInteger index = image ? (NSUInteger)q[from * QuadFloats + 13] : 0, to = from + 1;
        while (to < _quadCount && (q[to * QuadFloats + 12] == 2) == image && (!image || (NSUInteger)q[to * QuadFloats + 13] == index)) to++;
        if (image && index < _shown.count) [e setFragmentTexture:_shown[index] atIndex:1];
        [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4 instanceCount:to - from baseInstance:from];
        from = to;
    }
    [e endEncoding];
}

- (void)screen:(id<MTLRenderPipelineState>)pass work:(id<MTLCommandBuffer>)work from:(id<MTLTexture>)source
          into:(id<MTLTexture>)target uniforms:(const float *)uniforms at:(double)now {
    id<MTLRenderCommandEncoder> e = [self encode:work into:target];
    [e setRenderPipelineState:pass];
    [e setFragmentTexture:source atIndex:0];
    [e setFragmentBytes:uniforms length:UniformFloats * sizeof(float) atIndex:0];
    if (pass == _tubePass) {
        float glow[MaxRows] = {0};
        float rows[2] = {(float)drum_glow(_core.app, now, glow, MaxRows), (float)_glyphs.cellHeight / uniforms[2]};
        [e setFragmentBytes:glow length:MAX(1.0f, MIN(rows[0], (float)MaxRows)) * sizeof(float) atIndex:1];
        [e setFragmentBytes:rows length:sizeof rows atIndex:2];
    }
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
}

- (void)render:(id<MTLCommandBuffer>)work into:(id<MTLTexture>)target at:(double)now {
    uint32_t flags = drum_draw(_core.app, now);
    float uniforms[UniformFloats];
    drum_uniforms(_core.app, now, uniforms, UniformFloats);
    if (flags & FrameDark) {
        [[self encode:work into:target] endEncoding];
        return;
    }
    BOOL glass = uniforms[7] > 0.5f, moving = uniforms[23] > 0.5f || uniforms[21] < 1;
    BOOL direct = !glass && !moving;
    BOOL fresh = !direct && (_picture.width != target.width || _picture.height != target.height);
    if (fresh) {
        _picture = [self texture:target.width by:target.height format:MTLPixelFormatBGRA8Unorm drawn:YES];
        _tube = [self texture:target.width by:target.height format:MTLPixelFormatBGRA8Unorm drawn:YES];
    }
    if (fresh || flags & FrameQuads || !_quads) {
        [self fillAtlas];
        [self loadImages];
        [self copyQuads];
    }
    if (direct) {
        [self picture:work into:target uniforms:uniforms];
        // The picture texture is stale now, for whenever the glass comes back.
        _picture = nil;
        return;
    }
    if (fresh || flags & FrameQuads) [self picture:work into:_picture uniforms:uniforms];
    // When only the glass wobbles, the light behind it is as it was.
    if (glass && (fresh || flags & (FrameQuads | FrameGlow))) {
        [self screen:_tubePass work:work from:_picture into:_tube uniforms:uniforms at:now];
    }
    [self screen:_glassPass work:work from:glass ? _tube : _picture into:target uniforms:uniforms at:now];
}

- (BOOL)drawAt:(double)now {
    double asked = DRMNow();
    id<CAMetalDrawable> drawable = [_layer nextDrawable];
    BOOL crowded = DRMNow() - asked > Crowded;
    if (!drawable) return crowded;
    id<MTLCommandBuffer> work = [_queue commandBuffer];
    [self render:work into:drawable.texture at:now];
    if (_layer.presentsWithTransaction) {
        [work commit];
        [work waitUntilScheduled];
        [drawable present];
    } else {
        [work presentDrawable:drawable];
        [work commit];
    }
    return crowded;
}

- (nullable NSBitmapImageRep *)snapshotOf:(CGSize)size at:(double)now {
    NSUInteger w = (NSUInteger)size.width, h = (NSUInteger)size.height;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget;
    id<MTLTexture> target = [_device newTextureWithDescriptor:d];
    id<MTLCommandBuffer> work = [_queue commandBuffer];
    [self render:work into:target at:now];
    if (target.storageMode == MTLStorageModeManaged) {
        id<MTLBlitCommandEncoder> blit = [work blitCommandEncoder];
        [blit synchronizeResource:target];
        [blit endEncoding];
    }
    [work commit];
    [work waitUntilCompleted];
    if (work.status != MTLCommandBufferStatusCompleted) return nil;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)w pixelsHigh:(NSInteger)h
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:(NSInteger)w * 4 bitsPerPixel:32];
    uint8_t *p = rep.bitmapData;
    [target getBytes:p bytesPerRow:w * 4 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    for (NSUInteger i = 0; i < w * h * 4; i += 4) {
        uint8_t blue = p[i];
        p[i] = p[i + 2];
        p[i + 2] = blue;
    }
    return rep;
}
@end
