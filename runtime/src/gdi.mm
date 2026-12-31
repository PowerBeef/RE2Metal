// GDI32: text drawn into DirectDraw surfaces, rendered with Core Text.
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>

#include <map>

#include "ddraw.h"

using namespace rt;

namespace {
struct Font { CTFontRef ct; int height; };
struct DC { Surface *surface; u32 color = 0, back = 0xFFFFFF, font = 0; bool opaque = true, used = false; };
std::map<u32, Font> fonts;
std::map<u32, DC> dcs;
u32 next = 0x4000;
struct Reset { Reset() { on_reset([] {
    for (auto &f : fonts) CFRelease(f.second.ct);
    fonts.clear();
    dcs.clear();
}); } } reset_;

CTFontRef font_of(const DC &d) {
    auto it = fonts.find(d.font);
    if (it != fonts.end()) return it->second.ct;
    static CTFontRef fallback = CTFontCreateWithName(CFSTR("Menlo"), 12, nullptr);
    return fallback;
}
CTLineRef make_line(const DC &d, const char *s, u32 n) CF_RETURNS_RETAINED {
    CFStringRef str = CFStringCreateWithBytes(nullptr, (const UInt8 *)s, n, kCFStringEncodingWindowsLatin1, false);
    CGColorRef white = CGColorCreateGenericGray(1, 1);
    const void *k[] = {kCTFontAttributeName, kCTForegroundColorAttributeName}, *v[] = {font_of(d), white};
    CFDictionaryRef at = CFDictionaryCreate(nullptr, k, v, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFAttributedStringRef as = CFAttributedStringCreate(nullptr, str, at);
    CTLineRef line = CTLineCreateWithAttributedString(as);
    CFRelease(as); CFRelease(at); CGColorRelease(white); CFRelease(str);
    return line;
}
void size_of(const DC &d, const char *s, u32 n, u32 &w, u32 &h) {
    CTLineRef l = make_line(d, s, n);
    w = (u32)ceil(CTLineGetTypographicBounds(l, nullptr, nullptr, nullptr));
    CFRelease(l);
    CTFontRef f = font_of(d);
    h = (u32)ceil(CTFontGetAscent(f) + CTFontGetDescent(f));
}
u32 pack(const PixelFormat &f, u32 r, u32 g, u32 b) {
    auto ch = [](u32 v, u32 mask) { if (!mask) return 0u; int lo = __builtin_ctz(mask), n = std::min(__builtin_popcount(mask), 8); return ((v >> (8 - n)) << lo) & mask; };
    return ch(r, f.r) | ch(g, f.g) | ch(b, f.b) | f.a;
}
void draw_text(DC &d, i32 x, i32 y, const char *s, u32 n) {
    Surface *t = d.surface;
    if (!t || !n || (t->fmt.bits != 16 && t->fmt.bits != 32)) return;
    u32 w, h;
    size_of(d, s, n, w, h);
    if (!w || !h) return;
    std::vector<u8> mask(w * h);
    CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
    CGContextRef cg = CGBitmapContextCreate(mask.data(), w, h, 8, w, gray, kCGImageAlphaNone);
    CGColorSpaceRelease(gray);
    CGContextSetTextPosition(cg, 0, CTFontGetDescent(font_of(d)));
    CTLineRef line = make_line(d, s, n);
    CTLineDraw(line, cg);
    CFRelease(line);
    CGContextRelease(cg);
    u32 fg = pack(t->fmt, d.color & 255, d.color >> 8 & 255, d.color >> 16 & 255);
    u32 bg = pack(t->fmt, d.back & 255, d.back >> 8 & 255, d.back >> 16 & 255);
    for (i32 j = 0; j < (i32)h; j++)
        for (i32 i = 0; i < (i32)w; i++) {
            if (x + i < 0 || y + j < 0 || x + i >= (i32)t->w || y + j >= (i32)t->h) continue;
            bool on = mask[(u32)j * w + (u32)i] > 100;
            if (!on && !d.opaque) continue;
            u32 p = t->pixels + (u32)(y + j) * t->pitch + (u32)(x + i) * t->fmt.bits / 8, v = on ? fg : bg;
            if (t->fmt.bits == 16) w16(p) = (u16)v; else w32(p) = v;
        }
    d.used = true;
}
}  // namespace

u32 gdi_open(Surface *s) { dcs[++next] = DC{s}; return next; }
bool gdi_close(u32 dc) { bool used = dcs[dc].used; dcs.erase(dc); return used; }

API(GDI32, CreateFontA, 14) {
    int h = (i32)a[0];
    const char *face = a[13] ? str(a[13]) : "";
    CFStringRef name = CFStringCreateWithCString(nullptr, *face ? face : "Times New Roman", kCFStringEncodingWindowsLatin1);
    CTFontRef f = CTFontCreateWithName(name, 100, nullptr);
    CFRelease(name);
    CTFontSymbolicTraits tr = (a[4] >= 600 ? kCTFontTraitBold : 0) | (a[5] ? kCTFontTraitItalic : 0);
    if (tr) if (CTFontRef b = CTFontCreateCopyWithSymbolicTraits(f, 0, nullptr, tr, tr)) { CFRelease(f); f = b; }
    // A positive height is the whole line, a negative one the letters only.
    double line = CTFontGetAscent(f) + CTFontGetDescent(f), size = h > 0 ? 100 * h / line : h < 0 ? -h : 12;
    CGAffineTransform stretch = CGAffineTransformIdentity;
    if (a[1]) {   // the average letter width: Windows stretches the font to reach it
        static const char16_t letters[] = u"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";
        CGGlyph g[52];
        CTFontGetGlyphsForCharacters(f, (const UniChar *)letters, g, 52);
        double mean = CTFontGetAdvancesForGlyphs(f, kCTFontOrientationHorizontal, g, nullptr, 52) / 52 * size / 100;
        if (mean > 0) stretch.a = abs((i32)a[1]) / mean;
    }
    CTFontRef sized = CTFontCreateCopyWithAttributes(f, size, &stretch, nullptr);
    CFRelease(f);
    fonts[++next] = {sized, abs(h)};
    return next;
}
API(GDI32, DeleteObject, 1) {
    auto it = fonts.find(a[0]);
    if (it != fonts.end()) { CFRelease(it->second.ct); fonts.erase(it); }
    return 1;
}
API(GDI32, SelectObject, 2) {
    auto it = dcs.find(a[0]);
    if (it == dcs.end() || !fonts.count(a[1])) return a[1];
    u32 old = it->second.font;
    it->second.font = a[1];
    return old ? old : 1;
}
API(GDI32, GetStockObject, 1) { return 1; }
API(GDI32, GetDeviceCaps, 2) { return a[1] == 12 ? 16 : a[1] == 14 ? 1 : a[1] == 8 ? 640 : a[1] == 10 ? 480 : 0; }
API(GDI32, SetTextColor, 2) { auto it = dcs.find(a[0]); if (it == dcs.end()) return 0; u32 o = it->second.color; it->second.color = a[1]; return o; }
API(GDI32, SetBkMode, 2) { auto it = dcs.find(a[0]); if (it != dcs.end()) it->second.opaque = a[1] == 2; return 2; }
API(GDI32, GetTextExtentPoint32A, 4) {
    auto it = dcs.find(a[0]);
    u32 w, h;
    size_of(it == dcs.end() ? DC{} : it->second, str(a[1]), a[2], w, h);
    w32(a[3]) = w;
    w32(a[3] + 4) = h;
    return 1;
}
API(GDI32, TextOutA, 5) { auto it = dcs.find(a[0]); if (it != dcs.end()) draw_text(it->second, (i32)a[1], (i32)a[2], str(a[3]), a[4]); return 1; }
API(GDI32, ExtTextOutA, 8) { auto it = dcs.find(a[0]); if (it != dcs.end()) draw_text(it->second, (i32)a[1], (i32)a[2], str(a[5]), a[6]); return 1; }
