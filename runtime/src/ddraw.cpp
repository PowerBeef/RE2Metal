// DDRAW: IDirectDraw/IDirectDraw2, surfaces, palettes and clippers.
#include "ddraw.h"

#include <algorithm>

#include "platform.h"

using namespace rt;

constexpr u32 DDERR_GENERIC = 0x80004005, DDERR_NOTFOUND = 0x887600FF, DDERR_NOCOLORKEY = 0x887600D7,
              DDERR_INVALIDPARAMS = 0x80070057, E_NOINTERFACE_ = 0x80004002;

#define M(name) [](const Args &a) -> u32
#define SELF(T) T *self = as<T>(a[0]); if (!self) { ERR("%s: bad object %08X", __func__, a[0]); return DDERR_GENERIC; }

static u32 display_w = 640, display_h = 480, display_bpp = 16;
static Surface *primary;
static std::vector<Surface *> targets;
static struct Reset { Reset() { on_reset([] {
    primary = nullptr;
    targets.clear();
    display_w = 640; display_h = 480; display_bpp = 16;
}); } } reset_;

static u32 com_addref(const Args &a) { Object *o = object(a[0]); return o ? (u32)++o->refs : 0; }
static u32 com_release(const Args &a) { return release(object(a[0])); }
static u32 com_ok(const Args &) { return 0; }
static u32 com_unsupported(const Args &a) { LOG_ONCE("unsupported COM method called from %08X", w32(a.esp)); return DDERR_GENERIC; }

Surface::~Surface() {
    gfx::forget(this);
    std::erase(targets, this);
    if (texture_guest) { Object *t = object(texture_guest); if (t) { t->refs = 1; release(t); } }
    if (pixels) rt::free(pixels);
    if (attached && attached->owner == this) { attached->refs = 1; release(attached); }
    if (primary == this) primary = nullptr;
}

// ---------------------------------------------------------------- structures
void put_format(u32 at, const PixelFormat &f, bool depth) {
    w32(at) = 32;
    w32(at + 4) = depth ? 0x400 : 0x40 | (f.indexed ? (f.bits == 4 ? 8 : 0x20) : 0) | (f.a ? 1 : 0);
    w32(at + 8) = 0;
    w32(at + 12) = f.bits;
    w32(at + 16) = f.indexed || depth ? 0 : f.r;
    w32(at + 20) = f.indexed || depth ? 0 : f.g;
    w32(at + 24) = f.indexed || depth ? 0 : f.b;
    w32(at + 28) = f.a;
}
static PixelFormat get_format(u32 at) {
    PixelFormat f;
    u32 flags = w32(at + 4);
    f.indexed = flags & 0x28;
    f.bits = flags & 8 ? 4 : w32(at + 12);
    f.r = w32(at + 16); f.g = w32(at + 20); f.b = w32(at + 24);
    f.a = flags & 1 ? w32(at + 28) : 0;
    return f;
}
static PixelFormat display_format() {
    PixelFormat f;
    f.bits = display_bpp;
    if (display_bpp == 8) f.indexed = true;
    if (display_bpp >= 24) { f.r = 0xFF0000; f.g = 0xFF00; f.b = 0xFF; }
    return f;
}
static void put_desc(u32 at, const Surface *s, bool with_pointer) {
    u32 size = w32(at);
    memset(ptr(at), 0, size >= 108 && size <= 256 ? size : 108);
    w32(at) = 108;
    w32(at + 4) = 0x100F | (with_pointer ? 0x800 : 0) | (s->has_key ? 0x10000 : 0) | (s->is_depth ? 0x40 : 0);
    w32(at + 8) = s->h;
    w32(at + 12) = s->w;
    w32(at + 16) = s->pitch;
    if (s->is_depth) w32(at + 24) = s->fmt.bits;
    if (with_pointer) w32(at + 36) = s->pixels;
    w32(at + 64) = w32(at + 68) = s->key;
    put_format(at + 72, s->fmt, s->is_depth);
    w32(at + 104) = s->caps;
}

// ---------------------------------------------------------------- software pixels
static u32 read_px(const Surface *s, u32 x, u32 y) {
    u32 p = s->pixels + y * s->pitch;
    switch (s->fmt.bits) {
        case 4: return (w8(p + x / 2) >> (x & 1 ? 0 : 4)) & 15;
        case 8: return w8(p + x);
        case 16: return w16(p + 2 * x);
        case 24: return w8(p + 3 * x) | w8(p + 3 * x + 1) << 8 | w8(p + 3 * x + 2) << 16;
        default: return w32(p + 4 * x);
    }
}
static void write_px(Surface *s, u32 x, u32 y, u32 v) {
    u32 p = s->pixels + y * s->pitch;
    switch (s->fmt.bits) {
        case 4: { u8 &b = w8(p + x / 2); b = x & 1 ? (u8)((b & 0xF0) | (v & 15)) : (u8)((b & 15) | v << 4); break; }
        case 8: w8(p + x) = (u8)v; break;
        case 16: w16(p + 2 * x) = (u16)v; break;
        case 24: w8(p + 3 * x) = (u8)v; w8(p + 3 * x + 1) = (u8)(v >> 8); w8(p + 3 * x + 2) = (u8)(v >> 16); break;
        default: w32(p + 4 * x) = v;
    }
}
static u32 scale8(u32 v, u32 mask) {
    if (!mask) return 0;
    int lo = __builtin_ctz(mask), n = __builtin_popcount(mask);
    u32 max = (1u << n) - 1;
    return ((v & mask) >> lo) * 255 / max;
}
static u32 pack8(u32 v, u32 mask) {
    if (!mask) return 0;
    int lo = __builtin_ctz(mask), n = __builtin_popcount(mask);
    return ((v >> (8 - std::min(n, 8))) << lo) & mask;
}
const Palette *palette_of(const Surface *s) { return s->palette ? s->palette : primary ? primary->palette : nullptr; }
u32 to_argb(const Surface *s, u32 px) {
    if (s->fmt.indexed) {
        const Palette *p = palette_of(s);
        return p ? p->argb[px & 255] | 0xFF000000 : 0xFF000000 | px * 0x10101;
    }
    const PixelFormat &f = s->fmt;
    return (f.a ? scale8(px, f.a) : 255) << 24 | scale8(px, f.r) << 16 | scale8(px, f.g) << 8 | scale8(px, f.b);
}
static u32 from_argb(const Surface *s, u32 c) {
    const PixelFormat &f = s->fmt;
    return pack8(c >> 16 & 255, f.r) | pack8(c >> 8 & 255, f.g) | pack8(c & 255, f.b) | pack8(c >> 24, f.a);
}
void from_argb_rows(Surface *s, const u32 *argb) {
    for (u32 y = 0; y < s->h; y++) for (u32 x = 0; x < s->w; x++) write_px(s, x, y, from_argb(s, *argb++));
}
void touched(Surface *s) { s->version++; if (s->is_target) s->cpu_newer = true; }
static void need_pixels(Surface *s) { if (s->gpu_newer) { gfx::read_back(s); s->gpu_newer = false; } }

static void software_blit(Surface *d, PxRect dr, Surface *s, PxRect sr, bool keyed) {
    need_pixels(s);
    need_pixels(d);
    i32 dw = dr.x1 - dr.x0, dh = dr.y1 - dr.y0, sw = sr.x1 - sr.x0, sh = sr.y1 - sr.y0;
    bool same = d->fmt == s->fmt;
    for (i32 y = std::max(0, -dr.y0); y < dh && dr.y0 + y < (i32)d->h; y++) {
        u32 sy = (u32)(sr.y0 + (i64)y * sh / dh);
        if (sy >= s->h) break;
        if (same && !keyed && dw == sw && s->fmt.bits >= 8 && dr.x0 >= 0 && dr.x1 <= (i32)d->w && sr.x1 <= (i32)s->w) {
            u32 bytes = s->fmt.bits / 8;
            memmove(ptr(d->pixels + (u32)(dr.y0 + y) * d->pitch + (u32)dr.x0 * bytes),
                    ptr(s->pixels + sy * s->pitch + (u32)sr.x0 * bytes), (size_t)dw * bytes);
            continue;
        }
        for (i32 x = std::max(0, -dr.x0); x < dw && dr.x0 + x < (i32)d->w; x++) {
            u32 sx = (u32)(sr.x0 + (i64)x * sw / dw);
            if (sx >= s->w) break;
            u32 v = read_px(s, sx, sy);
            if (keyed && v == s->key) continue;
            write_px(d, (u32)(dr.x0 + x), (u32)(dr.y0 + y), same ? v : from_argb(d, to_argb(s, v)));
        }
    }
    touched(d);
}

// ---------------------------------------------------------------- palette, clipper
static const Method palette_methods[] = {
    {"Palette::QueryInterface", 3, com_unsupported}, {"Palette::AddRef", 1, com_addref}, {"Palette::Release", 1, com_release},
    {"Palette::GetCaps", 2, M() { w32(a[1]) = 4; return 0; }},
    {"Palette::GetEntries", 5, M() {
        SELF(Palette)
        for (u32 i = 0; i < a[3]; i++) { u32 c = self->argb[(a[2] + i) & 255]; w32(a[4] + 4 * i) = (c >> 16 & 255) | (c & 0xFF00) | (c & 255) << 16; }
        return 0;
    }},
    {"Palette::Initialize", 4, com_ok},
    {"Palette::SetEntries", 5, M() {
        SELF(Palette)
        for (u32 i = 0; i < a[3]; i++) {
            u32 c = w32(a[4] + 4 * i);
            self->argb[(a[2] + i) & 255] = (c & 255) << 16 | (c & 0xFF00) | (c >> 16 & 255);
        }
        self->version++;
        return 0;
    }},
};
struct Clipper : Object { const char *kind() const override { return "clipper"; } };
static const Method clipper_methods[] = {
    {"Clipper::QueryInterface", 3, com_unsupported}, {"Clipper::AddRef", 1, com_addref}, {"Clipper::Release", 1, com_release},
    {"Clipper::GetClipList", 4, com_unsupported}, {"Clipper::GetHWnd", 2, com_unsupported}, {"Clipper::Initialize", 3, com_ok},
    {"Clipper::IsClipListChanged", 2, com_unsupported}, {"Clipper::SetClipList", 3, com_ok}, {"Clipper::SetHWnd", 3, com_ok},
};

// ---------------------------------------------------------------- surfaces
static PxRect get_rect(u32 p, u32 w, u32 h) {
    return p ? PxRect{(i32)w32(p), (i32)w32(p + 4), (i32)w32(p + 8), (i32)w32(p + 12)} : PxRect{0, 0, (i32)w, (i32)h};
}
static u32 do_blt(Surface *d, PxRect dr, Surface *s, PxRect sr, bool keyed) {
    if (dr.x1 <= dr.x0 || dr.y1 <= dr.y0 || (s && (sr.x1 <= sr.x0 || sr.y1 <= sr.y0))) return 0;
    logf(2, "blt %ux%u[%d,%d %dx%d]%s <- %ux%ux%u[%d,%d %dx%d]%s", d->w, d->h, dr.x0, dr.y0, dr.x1 - dr.x0, dr.y1 - dr.y0,
         d->is_target ? " target" : "", s->w, s->h, s->fmt.bits, sr.x0, sr.y0, sr.x1 - sr.x0, sr.y1 - sr.y0, keyed ? " keyed" : "");
    if (d->is_target) {
        gfx::blit(d, dr, s, sr, keyed);
        d->gpu_newer = true;
        if (d == primary) { gfx::present(d); plat::frame_presented(); }
        return 0;
    }
    software_blit(d, dr, s, sr, keyed);
    return 0;
}
static u32 surface_qi(const Args &a) {
    SELF(Surface)
    u32 id = w32(a[1]);
    // {93281502-...} IDirect3DTexture2, {2CDCD9E0-...} IDirect3DTexture
    if (id == 0x93281502 || id == 0x2CDCD9E0) { w32(a[2]) = texture_interface(self); return 0; }
    LOG("surface QueryInterface for unknown interface %08X", id);
    w32(a[2]) = 0;
    return E_NOINTERFACE_;
}
static const Method surface_methods[] = {
    {"Surface::QueryInterface", 3, surface_qi}, {"Surface::AddRef", 1, com_addref}, {"Surface::Release", 1, com_release},
    {"Surface::AddAttachedSurface", 2, M() {
        SELF(Surface)
        Surface *s = as<Surface>(a[1]);
        if (!s) return DDERR_INVALIDPARAMS;
        if (s->is_depth) { self->depth = s; s->refs++; } else self->attached = s;
        return 0;
    }},
    {"Surface::AddOverlayDirtyRect", 2, com_unsupported},
    {"Surface::Blt", 6, M() {
        SELF(Surface)
        Surface *s = as<Surface>(a[2]);
        u32 flags = a[4], fx = a[5];
        PxRect d = get_rect(a[1], self->w, self->h);
        if (flags & 0x400) {  // DDBLT_COLORFILL
            u32 c = w32(fx + 80);
            if (self->is_target) {
                gfx::clear(self, &d, 1, true, to_argb(self, c), false, 0);
                self->gpu_newer = true;
            } else {
                for (i32 y = std::max(0, d.y0); y < std::min(d.y1, (i32)self->h); y++)
                    for (i32 x = std::max(0, d.x0); x < std::min(d.x1, (i32)self->w); x++) write_px(self, (u32)x, (u32)y, c);
                touched(self);
            }
            return 0;
        }
        if (flags & 0x2000000) {  // DDBLT_DEPTHFILL
            for (Surface *t : render_targets()) if (t->depth == self) gfx::clear(t, &d, 1, false, 0, true, (float)w32(fx + 80) / 65535.f);
            return 0;
        }
        if (!s) return DDERR_INVALIDPARAMS;
        return do_blt(self, d, s, get_rect(a[3], s->w, s->h), (flags & 0x8000) && s->has_key);
    }},
    {"Surface::BltBatch", 4, com_unsupported},
    {"Surface::BltFast", 6, M() {
        SELF(Surface)
        Surface *s = as<Surface>(a[3]);
        if (!s) return DDERR_INVALIDPARAMS;
        PxRect sr = get_rect(a[4], s->w, s->h);
        i32 x = (i32)a[1], y = (i32)a[2];
        return do_blt(self, {x, y, x + sr.x1 - sr.x0, y + sr.y1 - sr.y0}, s, sr, (a[5] & 1) && s->has_key);
    }},
    {"Surface::DeleteAttachedSurface", 3, M() {
        SELF(Surface)
        Surface *s = as<Surface>(a[2]);
        if (self->depth && (!s || s == self->depth)) { Surface *z = self->depth; self->depth = nullptr; release(z); }
        return 0;
    }},
    {"Surface::EnumAttachedSurfaces", 3, com_unsupported}, {"Surface::EnumOverlayZOrders", 4, com_unsupported},
    {"Surface::Flip", 3, M() {
        SELF(Surface)
        if (self->attached) {
            if (self->attached->cpu_newer || self->attached->gpu_newer) gfx::copy_target(self, self->attached);
            gfx::present(self);
            plat::frame_presented();
        }
        return 0;
    }},
    {"Surface::GetAttachedSurface", 3, M() {
        SELF(Surface)
        u32 want = w32(a[1]);
        Surface *s = want & 0x20000 ? self->depth : self->attached;
        w32(a[2]) = s ? s->guest : 0;
        if (!s) return DDERR_NOTFOUND;
        s->refs++;
        return 0;
    }},
    {"Surface::GetBltStatus", 2, com_ok},
    {"Surface::GetCaps", 2, M() { SELF(Surface) w32(a[1]) = self->caps; return 0; }},
    {"Surface::GetClipper", 2, com_unsupported},
    {"Surface::GetColorKey", 3, M() {
        SELF(Surface)
        if (!self->has_key) return DDERR_NOCOLORKEY;
        w32(a[2]) = w32(a[2] + 4) = self->key;
        return 0;
    }},
    {"Surface::GetDC", 2, M() { SELF(Surface) need_pixels(self); w32(a[1]) = gdi_open(self); return 0; }},
    {"Surface::GetFlipStatus", 2, com_ok}, {"Surface::GetOverlayPosition", 3, com_unsupported},
    {"Surface::GetPalette", 2, M() {
        SELF(Surface)
        if (!self->palette) return DDERR_NOTFOUND;
        self->palette->refs++;
        w32(a[1]) = self->palette->guest;
        return 0;
    }},
    {"Surface::GetPixelFormat", 2, M() { SELF(Surface) put_format(a[1], self->fmt, self->is_depth); return 0; }},
    {"Surface::GetSurfaceDesc", 2, M() { SELF(Surface) put_desc(a[1], self, false); return 0; }},
    {"Surface::Initialize", 3, com_ok}, {"Surface::IsLost", 1, com_ok},
    {"Surface::Lock", 5, M() {
        SELF(Surface)
        need_pixels(self);
        put_desc(a[2], self, true);
        if (a[1]) {
            PxRect r = get_rect(a[1], 0, 0);
            w32(a[2] + 36) = self->pixels + (u32)r.y0 * self->pitch + (u32)r.x0 * self->fmt.bits / 8;
        }
        if (self->is_target) logf(2, "lock target %ux%u from%s", self->w, self->h, stack_trace(6).c_str());
        return 0;
    }},
    {"Surface::ReleaseDC", 2, M() { SELF(Surface) if (gdi_close(a[1])) touched(self); return 0; }},
    {"Surface::Restore", 1, com_ok}, {"Surface::SetClipper", 2, com_ok},
    {"Surface::SetColorKey", 3, M() {
        SELF(Surface)
        self->has_key = a[2] != 0;
        if (a[2]) self->key = w32(a[2]);
        self->version++;
        return 0;
    }},
    {"Surface::SetOverlayPosition", 3, com_unsupported},
    {"Surface::SetPalette", 2, M() {
        SELF(Surface)
        Palette *p = as<Palette>(a[1]);
        if (p) p->refs++;
        if (self->palette) release(self->palette);
        self->palette = p;
        self->version++;
        return 0;
    }},
    {"Surface::Unlock", 2, M() { SELF(Surface) touched(self); if (self == primary) gfx::present(self); return 0; }},
    {"Surface::UpdateOverlay", 6, com_unsupported}, {"Surface::UpdateOverlayDisplay", 2, com_unsupported},
    {"Surface::UpdateOverlayZOrder", 3, com_unsupported},
};

const std::vector<Surface *> &render_targets() { return targets; }

static Surface *make_surface(u32 w, u32 h, const PixelFormat &fmt, u32 caps) {
    auto *s = new Surface;
    if (!(caps & 0x800)) caps |= 0x4000 | 0x10000000;  // not SYSTEMMEMORY: report local video memory, which the engine checks
    s->w = w; s->h = h; s->fmt = fmt; s->caps = caps;
    s->pitch = (w * fmt.bits / 8 + 7) & ~7u;
    s->pixels = alloc(s->pitch * h);
    s->is_target = caps & (0x200 | 0x2000 | 0x4);  // primary, 3D device, back buffer
    s->is_depth = caps & 0x20000;
    COM_TABLE(s, surface_methods);
    if (s->is_target) targets.push_back(s);
    return s;
}
static u32 create_surface(const Args &a) {
    u32 d = a[1], flags = w32(d + 4), caps = w32(d + 104);
    u32 w = flags & 4 ? w32(d + 12) : display_w, h = flags & 2 ? w32(d + 8) : display_h;
    PixelFormat fmt = flags & 0x1000 ? get_format(d + 72) : display_format();
    if (caps & 0x20000) { fmt = PixelFormat{flags & 0x40 ? w32(d + 24) : 16, 0, 0, 0, 0, false}; }
    Surface *s = make_surface(w, h, fmt, caps);
    logf(2, "surface %08X %ux%ux%u caps %X masks %X %X %X %X", s->guest, w, h, fmt.bits, caps, fmt.r, fmt.g, fmt.b, fmt.a);
    if (caps & 0x200) {
        primary = s;
        if (flags & 0x20 && w32(d + 20)) {
            s->attached = make_surface(w, h, fmt, (caps & ~0x200u) | 0x4);
            s->attached->owner = s;
        }
    }
    w32(a[2]) = s->guest;
    return 0;
}

// ---------------------------------------------------------------- IDirectDraw(2)
struct DirectDraw : Object { const char *kind() const override { return "ddraw"; } };
static u32 dd_qi(const Args &a);

static u32 enum_modes(const Args &a) {
    static const u32 modes[][2] = {{320, 240}, {640, 480}};   // the two layouts the game has; its default is the second
    u32 d = alloc(108), only = a[2], ctx = a[3], cb = a[4];
    for (u32 bpp : {16u})
        for (auto &m : modes) {
            if (only && ((w32(only + 4) & 4 && w32(only + 12) != m[0]) || (w32(only + 4) & 2 && w32(only + 8) != m[1]))) continue;
            memset(ptr(d), 0, 108);
            PixelFormat f;
            w32(d) = 108; w32(d + 4) = 0x4100E; w32(d + 8) = m[1]; w32(d + 12) = m[0];
            w32(d + 16) = m[0] * bpp / 8; w32(d + 24) = 60;
            put_format(d + 72, f, false);
            if (call(cb, {d, ctx}) == 0) break;
        }
    rt::free(d);
    return 0;
}
static u32 dd_caps(const Args &a) {
    for (int i = 1; i <= 2; i++) {
        u32 p = a[i], size = p ? w32(p) : 0;
        if (!p) continue;
        if (size < 64 || size > 1024) size = 316;
        memset(ptr(p), 0, size);
        w32(p) = size;
        // 3D, BLT, BLTSTRETCH, COLORKEY, BLTCOLORFILL, BLTDEPTHFILL, PALETTE, GDI, ZBLTS...
        w32(p + 4) = 0x00000001 | 0x00000040 | 0x00000200 | 0x00000400 | 0x00008000 | 0x00400000 | 0x04000000 | 0x10000000;
        w32(p + 8) = 0x00080000 | 0x2;                 // CANRENDERWINDOWED, CERTIFIED-era bits
        w32(p + 12) = 0x200;                           // CKEY: SRCBLT
        w32(p + 16) = 0xF << 8;                        // FXCAPS: stretching
        w32(p + 24) = 0x4 | 0x8 | 0x10;                // PALCAPS
        w32(p + 56) = 0x400;                           // zbuffer depths: 16 bit
        w32(p + 60) = w32(p + 64) = 32 * 1024 * 1024;  // video memory
        if (size >= 100) for (u32 i2 = 0; i2 < 8; i2++) w8(p + 100 + i2 * 4 + 2) = 0xCC;
        if (size >= 104) w32(p + 104 - 4) = 0x7FFFFFFF;
    }
    return 0;
}
#define DD_COMMON \
    {"DirectDraw::QueryInterface", 3, dd_qi}, {"DirectDraw::AddRef", 1, com_addref}, {"DirectDraw::Release", 1, com_release}, \
    {"DirectDraw::Compact", 1, com_ok}, \
    {"DirectDraw::CreateClipper", 4, M() { w32(a[2]) = COM_TABLE(new Clipper, clipper_methods); return 0; }}, \
    {"DirectDraw::CreatePalette", 5, M() { \
        auto *p = new Palette; \
        for (u32 i = 0; i < 256 && a[2]; i++) { u32 c = w32(a[2] + 4 * i); p->argb[i] = (c & 255) << 16 | (c & 0xFF00) | (c >> 16 & 255); } \
        w32(a[3]) = COM_TABLE(p, palette_methods); \
        return 0; \
    }}, \
    {"DirectDraw::CreateSurface", 4, create_surface}, {"DirectDraw::DuplicateSurface", 3, com_unsupported}, \
    {"DirectDraw::EnumDisplayModes", 5, enum_modes}, {"DirectDraw::EnumSurfaces", 5, com_unsupported}, \
    {"DirectDraw::FlipToGDISurface", 1, com_ok}, {"DirectDraw::GetCaps", 3, dd_caps}, \
    {"DirectDraw::GetDisplayMode", 2, M() { \
        u32 d = a[1]; memset(ptr(d), 0, 108); \
        w32(d) = 108; w32(d + 4) = 0x4100E; w32(d + 8) = display_h; w32(d + 12) = display_w; \
        w32(d + 16) = display_w * display_bpp / 8; w32(d + 24) = 60; put_format(d + 72, display_format(), false); \
        return 0; \
    }}, \
    {"DirectDraw::GetFourCCCodes", 3, M() { if (a[1]) w32(a[1]) = 0; return 0; }}, \
    {"DirectDraw::GetGDISurface", 2, M() { w32(a[1]) = primary ? primary->guest : 0; return primary ? 0 : DDERR_NOTFOUND; }}, \
    {"DirectDraw::GetMonitorFrequency", 2, M() { w32(a[1]) = 60; return 0; }}, \
    {"DirectDraw::GetScanLine", 2, M() { w32(a[1]) = 0; return 0; }}, \
    {"DirectDraw::GetVerticalBlankStatus", 2, M() { w32(a[1]) = 1; return 0; }}, \
    {"DirectDraw::Initialize", 2, com_ok}, {"DirectDraw::RestoreDisplayMode", 1, com_ok}, \
    {"DirectDraw::SetCooperativeLevel", 3, com_ok}
static u32 set_mode(const Args &a) {
    LOG("display mode %ux%ux%u", a[1], a[2], a[3]);
    display_w = a[1]; display_h = a[2]; display_bpp = a[3];
    return 0;
}
static const Method dd_methods[] = {DD_COMMON, {"DirectDraw::SetDisplayMode", 4, set_mode}, {"DirectDraw::WaitForVerticalBlank", 3, com_ok}};
static const Method dd2_methods[] = {
    DD_COMMON, {"DirectDraw2::SetDisplayMode", 6, set_mode}, {"DirectDraw::WaitForVerticalBlank", 3, com_ok},
    {"DirectDraw2::GetAvailableVidMem", 4, M() { if (a[2]) w32(a[2]) = 32 << 20; if (a[3]) w32(a[3]) = 32 << 20; return 0; }},
};
static u32 dd_qi(const Args &a) {
    u32 id = w32(a[1]);
    if (id == 0xB3A6F3E0) {  // IDirectDraw2
        w32(a[2]) = COM_TABLE(new DirectDraw, dd2_methods);
        return 0;
    }
    if (id == 0x6AAE1EC1 || id == 0x3BBA0080) { w32(a[2]) = direct3d_interface(); return 0; }
    LOG("DirectDraw QueryInterface for unknown interface %08X", id);
    w32(a[2]) = 0;
    return E_NOINTERFACE_;
}
API(DDRAW, DirectDrawCreate, 3) { w32(a[1]) = COM_TABLE(new DirectDraw, dd_methods); return 0; }
API(DDRAW, DirectDrawEnumerateA, 2) {
    u32 s = alloc(64);
    strcpy((char *)ptr(s), "Metal");
    strcpy((char *)ptr(s + 32), "display");
    call(a[0], {0, s, s + 32, a[1]});
    rt::free(s);
    return 0;
}
