// Direct3D 5 immediate mode: IDirect3D2, IDirect3DDevice2 and helpers.
#include "ddraw.h"

using namespace rt;

constexpr u32 E_FAIL_ = 0x80004005;
#define M(name) [](const Args &a) -> u32
#define SELF(T) T *self = as<T>(a[0]); if (!self) { ERR("%s: bad object %08X", __func__, a[0]); return E_FAIL_; }

static u32 com_addref(const Args &a) { Object *o = object(a[0]); return o ? (u32)++o->refs : 0; }
static u32 com_release(const Args &a) { return release(object(a[0])); }
static u32 com_ok(const Args &) { return 0; }
static u32 com_unsupported(const Args &a) { LOG_ONCE("unsupported Direct3D method called from %08X", w32(a.esp)); return E_FAIL_; }

// ---------------------------------------------------------------- textures
// The handle Direct3D 5 calls a texture by is simply its interface pointer.
struct Texture : Object { const char *kind() const override { return "texture"; } Surface *surface = nullptr; };

static const Method texture_methods[] = {
    {"Texture2::QueryInterface", 3, com_unsupported}, {"Texture2::AddRef", 1, com_addref},
    // The surface owns its texture interface, so dropping the last reference keeps it.
    {"Texture2::Release", 1, M() { SELF(Texture) if (self->refs > 1) self->refs--; return (u32)self->refs - 1; }},
    {"Texture2::GetHandle", 3, M() { w32(a[2]) = a[0]; return 0; }},
    {"Texture2::PaletteChanged", 3, M() { SELF(Texture) self->surface->version++; return 0; }},
    {"Texture2::Load", 2, M() {
        SELF(Texture)
        auto *src = as<Texture>(a[1]);
        if (!src) return E_FAIL_;
        Surface *d = self->surface, *s = src->surface;
        if (d->w == s->w && d->h == s->h && d->fmt == s->fmt) memcpy(ptr(d->pixels), ptr(s->pixels), s->pitch * s->h);
        else LOG_ONCE("texture load with conversion %ux%ux%u -> %ux%ux%u", s->w, s->h, s->fmt.bits, d->w, d->h, d->fmt.bits);
        d->has_key = s->has_key;
        d->key = s->key;
        // Colours are copied. The two textures keep their own palettes: the game fills many textures through one.
        if (s->palette && d->palette) { memcpy(d->palette->argb, s->palette->argb, sizeof d->palette->argb); d->palette->version++; }
        else if (s->palette) { s->palette->refs++; d->palette = s->palette; }
        touched(d);
        return 0;
    }},
};
u32 texture_interface(Surface *s) {
    if (!s->texture_guest) {
        auto *t = new Texture;
        t->surface = s;
        s->texture_guest = COM_TABLE(t, texture_methods);
    }
    object(s->texture_guest)->refs++;
    return s->texture_guest;
}

// ---------------------------------------------------------------- materials, viewports
struct Material : Object { const char *kind() const override { return "material"; } float diffuse[4] = {}; };
static const Method material_methods[] = {
    {"Material2::QueryInterface", 3, com_unsupported}, {"Material2::AddRef", 1, com_addref}, {"Material2::Release", 1, com_release},
    {"Material2::SetMaterial", 2, M() { SELF(Material) memcpy(self->diffuse, ptr(a[1] + 4), 16); return 0; }},
    {"Material2::GetMaterial", 2, com_unsupported},
    {"Material2::GetHandle", 3, M() { w32(a[2]) = a[0]; return 0; }},
};
struct Viewport : Object {
    const char *kind() const override { return "viewport"; }
    i32 x = 0, y = 0, w = 640, h = 480;
    u32 background = 0;
    struct Device *device = nullptr;
};
struct Device : Object {
    const char *kind() const override { return "device"; }
    ~Device() override { if (target) release(target); }
    Surface *target = nullptr;
    Viewport *viewport = nullptr;
    u32 rs[256] = {};
    u32 clip_status[8] = {};  // D3DCLIPSTATUS, only ever stored and read back
};
static u32 set_viewport(const Args &a) {
    SELF(Viewport)
    u32 p = a[1];
    self->x = (i32)w32(p + 4); self->y = (i32)w32(p + 8); self->w = (i32)w32(p + 12); self->h = (i32)w32(p + 16);
    return 0;
}
static const Method viewport_methods[] = {
    {"Viewport2::QueryInterface", 3, com_unsupported}, {"Viewport2::AddRef", 1, com_addref}, {"Viewport2::Release", 1, com_release},
    {"Viewport2::Initialize", 2, com_ok},
    {"Viewport2::GetViewport", 2, M() { SELF(Viewport) u32 p = a[1]; w32(p + 4) = (u32)self->x; w32(p + 8) = (u32)self->y; w32(p + 12) = (u32)self->w; w32(p + 16) = (u32)self->h; return 0; }},
    {"Viewport2::SetViewport", 2, set_viewport},
    {"Viewport2::TransformVertices", 5, com_unsupported}, {"Viewport2::LightElements", 3, com_unsupported},
    {"Viewport2::SetBackground", 2, M() { SELF(Viewport) self->background = a[1]; return 0; }},
    {"Viewport2::GetBackground", 3, com_unsupported}, {"Viewport2::SetBackgroundDepth", 2, com_ok},
    {"Viewport2::GetBackgroundDepth", 3, com_unsupported},
    {"Viewport2::Clear", 4, M() {
        SELF(Viewport)
        if (!self->device || !self->device->target) return E_FAIL_;
        std::vector<PxRect> r;
        for (u32 i = 0; i < a[1]; i++) { u32 p = a[2] + 16 * i; r.push_back({(i32)w32(p), (i32)w32(p + 4), (i32)w32(p + 8), (i32)w32(p + 12)}); }
        u32 color = 0xFF000000;
        if (auto *mat = as<Material>(self->background)) {
            auto c = [&](int k) { return (u32)(std::clamp(mat->diffuse[k], 0.f, 1.f) * 255.f + .5f); };
            color |= c(0) << 16 | c(1) << 8 | c(2);
        }
        gfx::clear(self->device->target, r.data(), (u32)r.size(), a[3] & 1, color, a[3] & 2, 1.f);
        if (a[3] & 1) self->device->target->gpu_newer = true;
        return 0;
    }},
    {"Viewport2::AddLight", 2, com_ok}, {"Viewport2::DeleteLight", 2, com_ok}, {"Viewport2::NextLight", 4, com_unsupported},
    {"Viewport2::GetViewport2", 2, com_unsupported}, {"Viewport2::SetViewport2", 2, set_viewport},
};

// ---------------------------------------------------------------- device
static void put_device_desc(u32 p, bool hardware) {
    u32 size = 204;
    memset(ptr(p), 0, 252);
    auto put = [&](u32 o, u32 v) { w32(p + o) = v; };
    put(0, size);
    put(4, 0x7FF);
    put(8, hardware ? 2 : 0);   // D3DCOLOR_RGB
    put(12, 0x1 | 0x10 | 0x40 | 0x100 | 0x200 | 0x400 | 0x800 | 0x1000);  // floats, TL vertices, textures in any memory
    put(16, 8);
    put(24, 1);
    put(28, 16);
    for (u32 o : {44u, 100u}) {
        put(o, 56);
        put(o + 4, 0x7F);          // cull, mask Z
        put(o + 8, 0x1 | 0x10 | 0x20 | 0x80);  // dither, z test, subpixel, fog
        put(o + 12, 0xFF);         // every depth comparison
        put(o + 16, 0x1FFF);       // every source blend
        put(o + 20, 0x1FFF);
        put(o + 24, 0xFF);         // every alpha comparison
        put(o + 28, 0xFFFFF);      // flat, gouraud, specular, alpha
        put(o + 32, 0x1 | 0x4 | 0x8 | 0x10);  // perspective, alpha, colour key (no power-of-two or square limits)
        put(o + 36, 0x3F);         // nearest, linear, mipmaps
        put(o + 40, 0xFF);         // every texture blend
        put(o + 44, 0x1F);
        put(o + 48, 32);
        put(o + 52, 32);
    }
    put(156, 0x400 | 0x100);  // 16 and 32 bit targets
    put(160, 0x400);          // 16 bit depth
    put(168, 65535);
    put(172, 1); put(176, 1); put(180, 2048); put(184, 2048);
    put(188, 32); put(192, 32); put(196, 32); put(200, 32);
}

static gfx::State state_of(const Device *d) {
    const u32 *rs = d->rs;
    gfx::State s;
    if (auto *t = as<Texture>(rs[1])) s.texture = t->surface;
    s.blend = rs[27];
    s.src = (gfx::Blend)rs[19];
    s.dst = (gfx::Blend)rs[20];
    if (rs[19] == 12) { s.src = gfx::Blend::SrcAlpha; s.dst = gfx::Blend::InvSrcAlpha; }
    if (rs[19] == 13) { s.src = gfx::Blend::InvSrcAlpha; s.dst = gfx::Blend::SrcAlpha; }
    s.z_test = rs[7];
    s.z_write = rs[14] && rs[7];
    s.z_func = (u8)rs[23];
    s.alpha_test = rs[15];
    s.alpha_func = (u8)rs[25];
    s.alpha_ref = (u8)std::min(rs[24] > 255 ? rs[24] >> 8 : rs[24], 255u);
    s.color_key = rs[41];
    s.linear = rs[17] == 2;
    s.flat = rs[9] == 1;
    s.specular = rs[29];
    s.combine = (u8)rs[21];
    u32 u = rs[44], v = rs[45];
    s.clamp_u = u == 3;
    s.clamp_v = v == 3;
    if (const Viewport *p = d->viewport) { s.vx = p->x; s.vy = p->y; s.vw = p->w; s.vh = p->h; }
    return s;
}
static void draw(Device *d, u32 prim, u32 type, const gfx::Vertex *v, u32 n) {
    if (type != 3) { LOG_ONCE("untransformed vertices (type %u) are not supported", type); return; }
    if (!d->target || !n) return;
    if (log_level >= 3) {
        logf(3, "draw prim %u x%u tex %08X blend %u/%u/%u z %u/%u/%u combine %u key %u  v0 %.2f %.2f %.4f w %.4f c %08X uv %.3f %.3f", prim, n,
             d->rs[1], d->rs[27], d->rs[19], d->rs[20], d->rs[7], d->rs[14], d->rs[23], d->rs[21], d->rs[41], v->x, v->y, v->z, v->rhw, v->color, v->u, v->v);
    }
    gfx::draw(d->target, (gfx::Prim)prim, v, n, state_of(d));
    d->target->gpu_newer = true;
}
// Begin/Vertex/End immediate mode
static std::vector<gfx::Vertex> batch;
static u32 batch_prim, batch_type;

static const Method device_methods[] = {
    {"Device2::QueryInterface", 3, com_unsupported}, {"Device2::AddRef", 1, com_addref}, {"Device2::Release", 1, com_release},
    {"Device2::GetCaps", 3, M() { put_device_desc(a[1], true); put_device_desc(a[2], false); return 0; }},
    {"Device2::SwapTextureHandles", 3, com_unsupported}, 
    {"Device2::GetStats", 2, M() { memset(ptr(a[1] + 4), 0, 20); return 0; }},
    {"Device2::AddViewport", 2, M() { SELF(Device) auto *v = as<Viewport>(a[1]); if (!v) return E_FAIL_; v->device = self; return 0; }},
    {"Device2::DeleteViewport", 2, M() { SELF(Device) auto *v = as<Viewport>(a[1]); if (v) v->device = nullptr; if (self->viewport == v) self->viewport = nullptr; return 0; }},
    {"Device2::NextViewport", 4, com_unsupported},
    {"Device2::EnumTextureFormats", 3, M() {
        // Offered in the order the game should prefer them.
        static const PixelFormat formats[] = {
            {16, 0x7C00, 0x3E0, 0x1F, 0x8000, false}, {16, 0xF800, 0x7E0, 0x1F, 0, false}, {16, 0xF00, 0xF0, 0xF, 0xF000, false},
            {8, 0, 0, 0, 0, true}, {4, 0, 0, 0, 0, true},
        };
        u32 d = alloc(108);
        for (auto &f : formats) {
            memset(ptr(d), 0, 108);
            w32(d) = 108; w32(d + 4) = 0x1001; w32(d + 104) = 0x1000;
            put_format(d + 72, f, false);
            if (call(a[1], {d, a[2]}) == 0) break;
        }
        rt::free(d);
        return 0;
    }},
    {"Device2::BeginScene", 1, com_ok}, {"Device2::EndScene", 1, M() { gfx::end_scene(); return 0; }},
    {"Device2::GetDirect3D", 2, M() { w32(a[1]) = direct3d_interface(); return 0; }},
    {"Device2::SetCurrentViewport", 2, M() { SELF(Device) self->viewport = as<Viewport>(a[1]); return self->viewport ? 0 : E_FAIL_; }},
    {"Device2::GetCurrentViewport", 2, M() { SELF(Device) w32(a[1]) = self->viewport ? self->viewport->guest : 0; if (self->viewport) self->viewport->refs++; return 0; }},
    {"Device2::SetRenderTarget", 3, M() { SELF(Device) auto *s = as<Surface>(a[1]); if (!s) return E_FAIL_; s->refs++; if (self->target) release(self->target); self->target = s; return 0; }},
    {"Device2::GetRenderTarget", 2, M() { SELF(Device) self->target->refs++; w32(a[1]) = self->target->guest; return 0; }},
    {"Device2::Begin", 4, M() { batch.clear(); batch_prim = a[1]; batch_type = a[2]; return 0; }},
    {"Device2::BeginIndexed", 6, com_unsupported},
    {"Device2::Vertex", 2, M() { batch.push_back(*(gfx::Vertex *)ptr(a[1])); return 0; }},
    {"Device2::Index", 2, com_unsupported},
    {"Device2::End", 2, M() { SELF(Device) draw(self, batch_prim, batch_type, batch.data(), (u32)batch.size()); return 0; }},
    {"Device2::GetRenderState", 3, M() { SELF(Device) w32(a[2]) = self->rs[a[1] & 255]; return 0; }},
    {"Device2::SetRenderState", 3, M() {
        SELF(Device)
        u32 k = a[1] & 255;
        self->rs[k] = a[2];
        if (k == 3) self->rs[44] = self->rs[45] = a[2];
        if (k == 1 && a[2] && !as<Texture>(a[2])) LOG_ONCE("unknown texture handle %08X", a[2]);
        return 0;
    }},
    {"Device2::GetLightState", 3, com_unsupported}, {"Device2::SetLightState", 3, com_ok},
    {"Device2::SetTransform", 3, com_ok}, {"Device2::GetTransform", 3, com_unsupported}, {"Device2::MultiplyTransform", 3, com_unsupported},
    {"Device2::DrawPrimitive", 6, M() { SELF(Device) draw(self, a[1], a[2], (gfx::Vertex *)ptr(a[3]), a[4]); return 0; }},
    {"Device2::DrawIndexedPrimitive", 8, M() {
        SELF(Device)
        std::vector<gfx::Vertex> v(a[6]);
        for (u32 i = 0; i < a[6]; i++) v[i] = ((gfx::Vertex *)ptr(a[3]))[w16(a[5] + 2 * i)];
        draw(self, a[1], a[2], v.data(), a[6]);
        return 0;
    }},
    {"Device2::SetClipStatus", 2, M() { SELF(Device) memcpy(self->clip_status, ptr(a[1]), 32); return 0; }},
    {"Device2::GetClipStatus", 2, M() { SELF(Device) memcpy(ptr(a[1]), self->clip_status, 32); return 0; }},
};

// ---------------------------------------------------------------- IDirect3D2
struct Direct3D : Object { const char *kind() const override { return "direct3d"; } };
static const u8 kHal[16] = {0xE0, 0x3D, 0xE6, 0x84, 0xAA, 0x46, 0xCF, 0x11, 0x81, 0x6F, 0, 0, 0xC0, 0x20, 0x15, 0x6E};
static const u8 kRgb[16] = {0x20, 0x6B, 0x08, 0xF2, 0x9F, 0x25, 0xCF, 0x11, 0xA3, 0x1A, 0, 0xAA, 0, 0xB9, 0x33, 0x56};
static const u8 kRamp[16] = {0x60, 0x5C, 0x66, 0xA4, 0x73, 0x26, 0xCF, 0x11, 0xA3, 0x1A, 0, 0xAA, 0, 0xB9, 0x33, 0x56};

static const Method d3d_methods[] = {
    {"Direct3D2::QueryInterface", 3, com_unsupported}, {"Direct3D2::AddRef", 1, com_addref}, {"Direct3D2::Release", 1, com_release},
    {"Direct3D2::EnumDevices", 3, M() {
        // The engine always picks the third entry, because Windows listed the
        // two software drivers before the hardware one.
        static const struct { const u8 *guid; const char *name, *text; bool hardware; } drivers[] = {
            {kRamp, "Ramp Emulation", "Software", false},
            {kRgb, "RGB Emulation", "Software", false},
            {kHal, "Direct3D HAL", "Metal", true},
        };
        u32 p = alloc(1024), hw = p + 128, sw = p + 512;
        for (auto &d : drivers) {
            memcpy(ptr(p), d.guid, 16);
            strcpy((char *)ptr(p + 16), d.text);
            strcpy((char *)ptr(p + 64), d.name);
            put_device_desc(hw, d.hardware);
            put_device_desc(sw, !d.hardware);
            if (call(a[1], {p, p + 16, p + 64, hw, sw, a[2]}) == 0) break;
        }
        rt::free(p);
        return 0;
    }},
    {"Direct3D2::CreateLight", 3, com_unsupported},
    {"Direct3D2::CreateMaterial", 3, M() { w32(a[1]) = COM_TABLE(new Material, material_methods); return 0; }},
    {"Direct3D2::CreateViewport", 3, M() { w32(a[1]) = COM_TABLE(new Viewport, viewport_methods); return 0; }},
    {"Direct3D2::FindDevice", 3, M() { u32 r = a[2]; memcpy(ptr(r + 4), kHal, 16); put_device_desc(r + 20, true); return 0; }},
    {"Direct3D2::CreateDevice", 4, M() {
        auto *s = as<Surface>(a[2]);
        if (!s) return E_FAIL_;
        auto *d = new Device;
        d->target = s;
        s->refs++;
        static const u32 defaults[][2] = {{4, 1}, {7, 1}, {8, 3}, {9, 2}, {14, 1}, {17, 1}, {18, 1}, {19, 2}, {20, 1}, {21, 2}, {22, 3}, {23, 4}, {25, 8}, {44, 1}, {45, 1}};
        for (auto &v : defaults) d->rs[v[0]] = v[1];
        w32(a[3]) = COM_TABLE(d, device_methods);
        return 0;
    }},
};
u32 direct3d_interface() { return COM_TABLE(new Direct3D, d3d_methods); }
