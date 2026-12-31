// Layouts shared between the renderer and the shaders.
#pragma once
#ifdef __METAL_VERSION__
#include <metal_stdlib>
typedef metal::packed_float4 vec4_t;
typedef metal::packed_float2 vec2_t;
typedef metal::uint u32_t;
#else
#include <simd/simd.h>
typedef simd_packed_float4 vec4_t;
typedef simd_packed_float2 vec2_t;
typedef unsigned int u32_t;
#endif

struct GameVertex {
    vec4_t position;  // clip space
    vec4_t uv_box;    // texel rectangle this primitive may sample: x0 y0 x1 y1
    vec2_t uv;        // in texels
    u32_t color;      // 0xAARRGGBB
    u32_t specular;
};

enum DrawFlags {
    kTextured = 1,      // sample the texture
    kKeyed = 2,         // texels with alpha 0 are holes
    kTextureAlpha = 4,  // the texture has its own alpha channel
    kSmooth = 8,        // bilinear instead of nearest
    kWrap = 16,         // coordinates leave the texture
    kAlphaTest = 32,
    kSpecular = 64,
};

struct DrawConstants {
    vec2_t texture_size;
    float alpha_ref;
    u32_t flags;
    u32_t combine;     // D3DTBLEND_*
    u32_t alpha_func;  // D3DCMP_*
    u32_t pad[2];
};

struct ScreenConstants {
    vec4_t source;     // rectangle of the source texture, 0..1
    vec2_t source_size;
    float brightness;
    u32_t bicubic;
};
