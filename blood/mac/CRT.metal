#include <metal_stdlib>
using namespace metal;

// Three passes, in the order light takes: the flat picture, then bloom and mask, then the
// curved glass. Bloom comes before the bend so the glow curves with the glass.
//
//   picture_*  rectangles from Blood -> flat picture
//   tube_*     flat picture -> bloom, scanlines, grille, vignette, phosphor
//   glass_*    tube -> barrel, bezel, power on and off -> the window
//
// Colour arithmetic is on encoded sRGB values throughout. Positions are in points unless a name
// says otherwise.

/// The block of numbers tube.blood's FrameLook.uniforms writes, in the same order.
struct Tube {
    float4 frame;    // width, height, device pixels per point, time
    float4 tint;     // red, green, blue, CRT on
    float4 bloom;    // radius, strength, preserve colours, quick
    float4 mask;     // scanlines, grille, vignette, brightness
    float4 bend;     // barrel x, barrel y, wobble, bezel radius
    float4 power;    // picture height, picture opacity, progress, flyback showing
    float4 inset;    // left, top, right, bottom
};

/// One rectangle from picture.blood.
struct Quad {
    float4 place;    // x, y, width, height, in device pixels
    float4 source;   // the same in the atlas or image, in its pixels
    float4 color;
    float4 kind;     // 0 fill, 1 glyph, 2 image, 3 outline; then the outline's thickness
};

struct QuadOut {
    float4 position [[position]];
    float2 at;
    float2 source;
    float2 size [[flat]];
    float4 color [[flat]];
    float2 kind [[flat]];
};

struct ScreenOut {
    float4 position [[position]];
};

// The flat picture.

vertex QuadOut picture_vertex(uint corner [[vertex_id]], uint index [[instance_id]],
                              constant Quad *quads [[buffer(0)]], constant Tube &tube [[buffer(1)]])
{
    Quad q = quads[index];
    float2 unit = float2(float(corner & 1), float(corner >> 1));
    float2 place = q.place.xy + unit * q.place.zw;
    float2 pixels = tube.frame.xy * tube.frame.z;
    QuadOut out;
    out.position = float4(place.x / pixels.x * 2.0 - 1.0, 1.0 - place.y / pixels.y * 2.0, 0.0, 1.0);
    out.at = unit * q.place.zw;
    out.source = q.source.xy + unit * q.source.zw;
    out.size = q.place.zw;
    out.color = q.color;
    out.kind = q.kind.xy;
    return out;
}

/// Ordinary glyphs are stored as coverage in green with no alpha; colour ones as themselves.
float4 glyph_color(float4 texel, float4 color)
{
    float cover = texel.w == 0.0 ? texel.y : 0.0;
    float3 light = texel.w == 0.0 ? color.xyz * cover : texel.xyz;
    return float4(light, max(texel.w, cover)) * color.w;
}

float4 solid_color(float2 at, float2 size, float4 color, float2 kind)
{
    if (kind.x > 2.5) {
        float2 edge = min(at, size - at);
        if (min(edge.x, edge.y) > kind.y) return float4(0.0, 0.0, 0.0, 0.0);
    }
    return float4(color.xyz, 1.0) * color.w;
}

fragment float4 picture_fragment(QuadOut in [[stage_in]], texture2d<float> atlas [[texture(0)]],
                                 texture2d<float> image [[texture(1)]])
{
    constexpr sampler sharp(filter::nearest, coord::pixel);
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    if (in.kind.x == 1.0) return glyph_color(atlas.sample(sharp, in.source), in.color);
    if (in.kind.x == 2.0) return image.sample(smooth, in.source / float2(image.get_width(), image.get_height()));
    return solid_color(in.at, in.size, in.color, in.kind);
}

// The tube.

/// One triangle that covers the window.
vertex ScreenOut screen_vertex(uint corner [[vertex_id]])
{
    ScreenOut out;
    out.position = float4(corner == 1 ? 3.0 : -1.0, corner == 2 ? 3.0 : -1.0, 0.0, 1.0);
    return out;
}

/// The picture at a point, brighter where a row has only just been written.
float4 lit(texture2d<float> picture, float2 at, constant Tube &tube, constant float *glow, uint rows, float row_height)
{
    constexpr sampler soft(filter::linear, address::clamp_to_zero);
    float4 light = picture.sample(soft, at / tube.frame.xy);
    int row = int(floor((at.y - tube.inset.y) / row_height));
    if (row >= 0 && row < int(rows)) light.xyz *= 1.0 + glow[row];
    return light;
}

/// Two rings of phosphor glow. 33 samples, or 17 while the window is being dragged larger.
float4 bloom(texture2d<float> picture, float2 at, constant Tube &tube, constant float *glow, uint rows, float row_height)
{
    float4 base = lit(picture, at, tube, glow, rows, row_height);
    if (tube.bloom.y == 0.0) return base;
    int taps = tube.bloom.w > 0.5 ? 8 : 16;
    float4 sum = float4(0.0, 0.0, 0.0, 0.0);
    for (int i = 0; i < taps; i++) {
        float a = float(i) * (2.0 * 3.14159265 / float(taps));
        float2 off = float2(cos(a), sin(a)) * tube.bloom.x;
        sum += lit(picture, at + off, tube, glow, rows, row_height);
        sum += lit(picture, at + off * 0.5, tube, glow, rows, row_height) * 0.5;
    }
    sum = sum / (float(taps) * 1.5);
    if (tube.bloom.z > 0.5) return float4(base.xyz + sum.xyz * tube.bloom.y, 1.0);
    float light = dot(sum.xyz, float3(0.299, 0.587, 0.114));
    return float4(base.xyz + tube.tint.xyz * light * tube.bloom.y, 1.0);
}

/// Scanlines, aperture grille, vignette and brightness. In monochrome every colour becomes a
/// brightness painted in the phosphor, part luminance and part brightest channel, so saturated
/// blues stay readable.
float3 mask(float2 pixel, float3 color, constant Tube &tube)
{
    float2 at = pixel / tube.frame.z;
    // Two device pixels to a line, dark on the odd rows.
    float line = 1.0 - tube.mask.x * step(0.5, fract(floor(pixel.y) * 0.5 + 0.25));
    int column = int(pixel.x) % 3;
    float dim = 1.0 - tube.mask.y;
    float3 grille = float3(column == 0 ? 1.0 : dim, column == 1 ? 1.0 : dim, column == 2 ? 1.0 : dim);
    float2 uv = at / tube.frame.xy;
    float2 d = uv * (1.0 - uv);
    float corner = pow(clamp(d.x * d.y * 16.0, 0.0, 1.0), tube.mask.z);
    float3 gain = grille * (line * corner * tube.mask.w);
    if (tube.bloom.z > 0.5) return color * gain;
    float3 weight = float3(0.299, 0.587, 0.114);
    float luminance = dot(color, weight) / max(dot(tube.tint.xyz, weight), 0.05);
    float peak = max(color.x, max(color.y, color.z));
    return tube.tint.xyz * mix(luminance, peak, 0.6) * gain;
}

fragment float4 tube_fragment(ScreenOut in [[stage_in]], texture2d<float> picture [[texture(0)]],
                              constant Tube &tube [[buffer(0)]], constant float *glow [[buffer(1)]],
                              constant float2 &rows [[buffer(2)]])
{
    float2 at = in.position.xy / tube.frame.z;
    float4 light = bloom(picture, at, tube, glow, uint(rows.x), max(rows.y, 0.5));
    return float4(mask(in.position.xy, light.xyz, tube), 1.0);
}

// The glass.

/// Integer noise shared with tube.blood's sync_noise, so the pointer lands on the character the
/// wobble has moved. fract(sin()) would round differently on the two processors.
float sync_noise(float row, float time)
{
    uint n = uint(clamp(floor(row), 0.0, 65535.0)) ^ (uint(floor(max(time, 0.0) * 60.0)) * 747796405u) ^ 2891336453u;
    n ^= n >> 16; n *= 2246822519u;
    n ^= n >> 13; n *= 3266489917u;
    n ^= n >> 16;
    return float(n >> 8) / 16777216.0;
}

/// Where on the flat picture this point of the glass looks. The two axes bend separately: a
/// wide tube is more a cylinder than a sphere. Crt.source in tube.blood is the same sum.
float2 barrel(float2 at, constant Tube &tube)
{
    float2 uv = at / tube.frame.xy;
    float2 c = uv * 2.0 - 1.0;
    float r2 = dot(c, c);
    c.x *= 1.0 + tube.bend.x * r2;
    c.y *= 1.0 + tube.bend.y * r2;
    float time = tube.frame.w;
    if (tube.bend.z != 0.0) {
        c.x += tube.bend.z * (0.6 * sin(time * 1.7 + uv.y * 9.0) + 0.4 * (sync_noise(at.y, time) - 0.5));
    }
    return (c + 1.0) * 0.5 * tube.frame.xy;
}

/// How much of a pixel is inside the bezel: a rounded rectangle whose curvature eases in, like
/// the continuous corners of macOS, not a quarter circle.
float bezel(float2 at, constant Tube &tube)
{
    float2 half_size = tube.frame.xy * 0.5;
    float reach = min(tube.bend.w * 1.5287, min(half_size.x, half_size.y));
    float2 past = abs(at - half_size) - (half_size - reach);
    if (reach <= 0.0 || past.x <= 0.0 || past.y <= 0.0) return 1.0;
    float2 p = past / reach;
    const float n = 3.26;
    float edge = pow(pow(p.x, n) + pow(p.y, n), 1.0 / n);
    return clamp((1.0 - edge) * reach * tube.frame.z + 0.5, 0.0, 1.0);
}

/// The line the picture collapses into: it closes to a dot, then fades.
float3 flyback(float2 at, constant Tube &tube)
{
    float progress = tube.power.z;
    float2 c = abs(at / tube.frame.xy * 2.0 - 1.0);
    float tall = 0.004 * (1.0 - smoothstep(0.6, 1.0, progress));
    float wide = 1.0 - smoothstep(0.0, 0.7, progress);
    float on = step(c.y, tall) * step(c.x, wide);
    float fade = 1.0 - smoothstep(0.85, 1.0, progress);
    return min(tube.tint.xyz * (on * fade * 3.0 * tube.power.w), float3(1.0, 1.0, 1.0));
}

fragment float4 glass_fragment(ScreenOut in [[stage_in]], texture2d<float> light [[texture(0)]],
                               constant Tube &tube [[buffer(0)]])
{
    constexpr sampler soft(filter::linear, address::clamp_to_zero);
    float2 at = in.position.xy / tube.frame.z;
    float3 out = float3(0.0, 0.0, 0.0);
    // Undo the opening picture's squeeze about the middle.
    float2 seen = float2(at.x, (at.y - tube.frame.y * 0.5) / tube.power.x + tube.frame.y * 0.5);
    if (seen.y >= 0.0 && seen.y <= tube.frame.y) {
        float2 from = tube.tint.w > 0.5 ? barrel(seen, tube) : seen;
        float inside = tube.tint.w > 0.5 ? bezel(seen, tube) : 1.0;
        out = light.sample(soft, from / tube.frame.xy).xyz * (inside * tube.power.y);
    }
    return float4(out + flyback(at, tube), 1.0);
}
