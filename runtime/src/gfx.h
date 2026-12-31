// The boundary between the DirectX layer and the Metal renderer.
#pragma once
#include "guest.h"

struct Palette : rt::Object {
    const char *kind() const override { return "palette"; }
    u32 argb[256] = {};
    u32 version = 1;
};

struct PixelFormat {
    u32 bits = 16, r = 0xF800, g = 0x07E0, b = 0x001F, a = 0;
    bool indexed = false;
    bool operator==(const PixelFormat &) const = default;
};

struct PxRect { i32 x0, y0, x1, y1; };

// A DirectDraw surface. Pixels live in guest memory; surfaces that Direct3D
// draws into additionally have a high-resolution copy owned by the renderer.
struct Surface : rt::Object {
    const char *kind() const override { return "surface"; }
    ~Surface() override;
    u32 w = 0, h = 0, pitch = 0, caps = 0, pixels = 0;
    PixelFormat fmt;
    bool is_depth = false, is_target = false;
    bool has_key = false;
    u32 key = 0;
    Palette *palette = nullptr;
    Surface *attached = nullptr;  // back buffer or next mip level
    Surface *depth = nullptr;
    Surface *owner = nullptr;     // the surface that owns this one, when implicit
    u32 texture_guest = 0;        // IDirect3DTexture2 for this surface
    u32 version = 1;              // bumped whenever guest code changes the pixels
    bool cpu_newer = false;       // guest pixels must be uploaded before drawing
    bool gpu_newer = false;       // renderer has content guest memory does not
    void *gpu = nullptr;          // renderer data
};

namespace gfx {
struct Vertex { float x, y, z, rhw; u32 color, specular; float u, v; };  // D3DTLVERTEX
enum class Prim { Points = 1, Lines, LineStrip, Triangles, TriangleStrip, TriangleFan };
enum class Blend : u8 { Zero = 1, One, SrcColor, InvSrcColor, SrcAlpha, InvSrcAlpha, DstAlpha, InvDstAlpha, DstColor, InvDstColor };

struct State {
    Surface *texture = nullptr;
    bool blend = false, z_test = true, z_write = true, alpha_test = false, color_key = false, linear = false;
    bool flat = false, specular = false, clamp_u = false, clamp_v = false;
    Blend src = Blend::One, dst = Blend::Zero;
    u8 z_func = 4, alpha_func = 8, alpha_ref = 0, combine = 2;  // D3DCMP_*, D3DTBLEND_*
    i32 vx = 0, vy = 0, vw = 0, vh = 0;                         // viewport
};

void draw(Surface *target, Prim prim, const Vertex *v, u32 count, const State &s);
void clear(Surface *target, const PxRect *rects, u32 n, bool color, u32 argb, bool z, float depth);
void blit(Surface *dst, PxRect d, Surface *src, PxRect s, bool keyed);
void read_back(Surface *target);  // renderer copy -> guest pixels
void present(Surface *front);
void copy_target(Surface *dst, Surface *src);  // for Flip
void forget(Surface *s);
void end_scene();
}  // namespace gfx
