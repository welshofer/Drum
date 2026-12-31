// Runs the real thing without a Mac: Blood's library with a live shell in it, and CRT.metal
// itself compiled as C++. FreeType stands in for Core Text. Writes a PNG.
//
//   render out.png width height scale "commands typed into the shell" [setting=value ...]
//
// `at=0.35` draws a moment of the power-on instead; `find=text` opens a search.
#include <png.h>
#include <ft2build.h>
#include FT_FREETYPE_H
#include FT_SYNTHESIS_H
#include <cstdio>
#include <cstring>
#include <map>
#include <string>
#include <thread>
#include <unistd.h>
#include "Drum.h"

#include "shim/metal_stdlib"
#define vertex
#define fragment
#define constant const
#define float2(...) f2(__VA_ARGS__)
#define float3(...) f3(__VA_ARGS__)
#define float4(...) f4(__VA_ARGS__)
namespace shim {
using namespace metal;
#include "../../mac/CRT.metal"
}
#undef float2
#undef float3
#undef float4
#undef constant
using namespace shim;

#define S(s) reinterpret_cast<const uint8_t *>(std::string_view(s).data()), std::string_view(s).size()

static std::string take(uint64_t app, uint64_t length) {
    std::string out(length, 0);
    drum_take(app, reinterpret_cast<uint8_t *>(out.data()), length);
    return out;
}

struct Fonts {
    FT_Library library;
    std::vector<FT_Face> faces;
    uint32_t w, h;
    float base;
    Fonts(const std::vector<std::string> &paths, float pixels) {
        FT_Init_FreeType(&library);
        for (auto &p : paths) {
            FT_Face f;
            if (FT_New_Face(library, p.c_str(), 0, &f)) continue;
            FT_Set_Pixel_Sizes(f, 0, unsigned(pixels));
            faces.push_back(f);
        }
        auto &m = faces.at(0)->size->metrics;
        FT_Load_Char(faces[0], 'W', FT_LOAD_DEFAULT);
        w = uint32_t(std::ceil(faces[0]->glyph->metrics.horiAdvance / 64.0f));
        h = uint32_t(std::ceil((m.ascender - m.descender) / 64.0f));
        base = std::ceil(m.ascender / 64.0f);
    }
    void draw(image &atlas, const uint32_t *job, const std::string &text) {
        uint32_t pad = std::max(2u, h / 6), cells = job[5];
        float pen = 0;
        for (size_t i = 0; i < text.size();) {
            unsigned char c = text[i];
            int n = c < 0x80 ? 1 : c < 0xe0 ? 2 : c < 0xf0 ? 3 : 4;
            uint32_t cp = n == 1 ? c : c & (0xff >> (n + 1));
            for (int k = 1; k < n; k++) cp = cp << 6 | (text[i + k] & 0x3f);
            i += n;
            for (auto f : faces) {
                if (!FT_Get_Char_Index(f, cp)) continue;
                FT_Load_Char(f, cp, FT_LOAD_DEFAULT);
                if (job[4] & 2) FT_GlyphSlot_Oblique(f->glyph);
                if (job[4] & 1) FT_GlyphSlot_Embolden(f->glyph);
                FT_Render_Glyph(f->glyph, FT_RENDER_MODE_NORMAL);
                auto &b = f->glyph->bitmap;
                float centre = f == faces[0] ? 0 : (cells * w - f->glyph->metrics.horiAdvance / 64.0f) / 2;
                int x0 = int(job[0] + pad + pen + centre) + f->glyph->bitmap_left;
                int y0 = int(job[1] + pad + base) - f->glyph->bitmap_top;
                for (unsigned y = 0; y < b.rows; y++) for (unsigned x = 0; x < b.width; x++) {
                    int px = x0 + int(x), py = y0 + int(y);
                    if (px < int(job[0]) || py < int(job[1]) || px >= int(job[0] + job[2]) || py >= int(job[1] + job[3])) continue;
                    auto &t = atlas.px[size_t(py) * atlas.w + px];
                    t.y = std::fmax(t.y, b.buffer[y * b.pitch + x] / 255.0f);
                }
                break;
            }
        }
    }
};

static void save(const image &im, const char *path) {
    png_image p{};
    p.version = PNG_IMAGE_VERSION;
    p.width = im.w;
    p.height = im.h;
    p.format = PNG_FORMAT_RGB;
    std::vector<uint8_t> out;
    for (auto &c : im.px) for (int k = 0; k < 3; k++) out.push_back(uint8_t(shim::clamp(c[k], 0, 1) * 255 + 0.5f));
    png_image_write_to_file(&p, path, 0, out.data(), 0, nullptr);
}

/// Shade every pixel, on every core, rounded to the eight bits a texture keeps.
template <class F> static image shade(int w, int h, F f) {
    image out(w, h);
    std::vector<std::thread> all;
    unsigned n = std::max(1u, std::thread::hardware_concurrency());
    for (unsigned k = 0; k < n; k++) all.emplace_back([&, k] {
        for (int y = int(k); y < h; y += int(n)) for (int x = 0; x < w; x++) {
            float4 c = f(x, y);
            for (int i = 0; i < 4; i++) c[i] = std::round(shim::clamp(c[i], 0, 1) * 255) / 255;
            out.px[size_t(y) * w + x] = c;
        }
    });
    for (auto &t : all) t.join();
    return out;
}

int main(int argc, char **argv) {
    if (argc < 6) return 2;
    float w = std::stof(argv[2]), h = std::stof(argv[3]), scale = std::stof(argv[4]), moment = -1;
    char host[256] = "";
    gethostname(host, sizeof host);
    std::string open = "{\"home\":\"/tmp\",\"hosts\":\"" + std::string(host) + "\",\"shell\":\"/bin/bash\",\"shell_runs\":true,\"bash\":true,\"lang\":\"\"}";
    uint64_t app = drum_open(S(open));
    std::string find;
    for (int i = 6; i < argc; i++) {
        std::string s = argv[i], key = s.substr(0, s.find('=')), value = s.substr(s.find('=') + 1);
        if (key == "at") moment = std::stof(value);
        else if (key == "find") find = value;
        else drum_change(app, 0, S(key), S(value));
    }
    float size;
    uint32_t face = drum_font(app, &size);
    const char *fonts[] = {"../Drum/Resources/Fonts/Glass_TTY_VT220.ttf", "../Drum/Resources/Fonts/Px437_IBM_VGA_8x16.ttf",
                           "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"};
    Fonts font({fonts[face], fonts[2], "/usr/share/fonts/truetype/fonts-japanese-gothic.ttf", "/usr/share/fonts/truetype/freefont/FreeSans.ttf"}, size * scale);
    drum_arrange(app, w, h, scale, font.w, font.h, font.base, font.base + scale * 2, std::fmax(1, std::round(scale)));
    double now = 100;
    drum_set(app, now, S("active"), true);
    drum_set(app, now, S("focus"), true);
    drum_set(app, now, S("power"), true);
    drum_insert(app, now, S(std::string(argv[5]) + "\r"));
    for (int i = 0; i < 80; i++) {
        usleep(10000);
        while (drum_read(app, now)) {}
        drum_tick(app, now);
    }
    if (!find.empty()) {
        drum_set(app, now, S("find"), true);
        drum_search(app, now, S(find), 0);
        printf("find: %s\n", take(app, drum_text(app, S("find"))).c_str());
    }
    now = moment >= 0 ? 100 + moment : 200;
    uint32_t flags = drum_draw(app, now);
    image atlas(drum_atlas_side(app), drum_atlas_side(app));
    uint32_t job[7];
    while (uint32_t kind = drum_job(app, job, 7)) {
        std::string body = take(app, job[6]);
        if (kind == 1) font.draw(atlas, job, body);
        else for (uint32_t y = 0; y < job[3]; y++) for (uint32_t x = 0; x < job[2]; x++) {
            atlas.px[size_t(job[1] + y) * atlas.w + job[0] + x].y = uint8_t(body[y * job[2] + x]) / 255.0f;
        }
    }
    Tube tube;
    drum_uniforms(app, now, reinterpret_cast<float *>(&tube), sizeof tube / 4);
    std::vector<Quad> quads(drum_quads(app, reinterpret_cast<float *>(&tube), 0));
    drum_quads(app, reinterpret_cast<float *>(quads.data()), quads.size() * 16);
    int pw = int(w * scale), ph = int(h * scale);
    image flat(pw, ph), none(1, 1);
    for (auto &c : flat.px) c.w = 1;
    uint32_t cell_h = font.h;
    std::map<int, image> images;
    for (int i = 0;; i++) {
        uint64_t info[5];
        uint64_t n = drum_image(app, i, true, info, 5);
        if (!n) break;
        std::string body = take(app, n);
        image im{int(info[2]), int(info[3])};
        size_t step = info[4] / 8;
        if (info[4] != 100) for (size_t k = 0; k < im.px.size(); k++) {
            auto b = reinterpret_cast<const uint8_t *>(&body[k * step]);
            float a = step == 4 ? b[3] / 255.0f : 1;
            im.px[k] = f4(b[0] / 255.0f * a, b[1] / 255.0f * a, b[2] / 255.0f * a, a);
        }
        images[i] = std::move(im);
    }
    for (uint32_t i = 0; i < quads.size(); i++) {
        auto &q = quads[i];
        QuadOut corner = picture_vertex(3, i, quads.data(), tube);
        const image &im = q.kind.x == 2 ? images[int(q.kind.y)] : none;
        for (int y = std::max(0, int(std::floor(q.place.y))); y < std::min<float>(ph, q.place.y + q.place.w); y++)
            for (int x = std::max(0, int(std::floor(q.place.x))); x < std::min<float>(pw, q.place.x + q.place.z); x++) {
                QuadOut in = corner;
                in.at = f2(x + 0.5f - q.place.x, y + 0.5f - q.place.y);
                if (in.at.x < 0 || in.at.y < 0 || in.at.x >= q.place.z || in.at.y >= q.place.w) continue;
                in.source = f2(q.source.x + in.at.x / q.place.z * q.source.z, q.source.y + in.at.y / q.place.w * q.source.w);
                float4 c = picture_fragment(in, {&atlas}, {&im});
                auto &d = flat.px[size_t(y) * pw + x];
                d = c + d * (1 - c.w);
            }
    }
    float glow[1000] = {};
    float rows = float(drum_glow(app, now, glow, 1000));
    float2 row = f2(rows, cell_h / scale);
    image light = tube.tint.w > 0.5f ? shade(pw, ph, [&](int x, int y) {
        return tube_fragment({f4(x + 0.5f, y + 0.5f, 0, 1)}, {&flat}, tube, glow, row);
    }) : flat;
    image glass = shade(pw, ph, [&](int x, int y) { return glass_fragment({f4(x + 0.5f, y + 0.5f, 0, 1)}, {&light}, tube); });
    save(glass, argv[1]);
    printf("flags %u, %zu rectangles, next %.2f\n", flags, quads.size(), drum_next(app, now));
    drum_close(app);
}
