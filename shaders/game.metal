#include <metal_stdlib>
#include "shared.h"
using namespace metal;

static float4 unpack_argb(uint c) { return float4(c >> 16 & 255, c >> 8 & 255, c & 255, c >> 24) / 255.0; }

// ---------------------------------------------------------------- game primitives
struct Varyings {
    float4 position [[position]];
    float4 color;
    float3 specular;
    float2 uv;
    float4 uv_box [[flat]];
};

vertex Varyings game_vertex(uint id [[vertex_id]], const device GameVertex *vertices [[buffer(0)]]) {
    const device GameVertex &v = vertices[id];
    Varyings o;
    o.position = float4(v.position);
    o.color = unpack_argb(v.color);
    o.specular = unpack_argb(v.specular).rgb;
    o.uv = float2(v.uv);
    o.uv_box = float4(v.uv_box);
    return o;
}

static bool compare(uint func, float a, float b) {
    switch (func) {
        case 1: return false;
        case 2: return a < b;
        case 3: return a == b;
        case 4: return a <= b;
        case 5: return a > b;
        case 6: return a != b;
        case 7: return a >= b;
        default: return true;
    }
}

fragment float4 game_fragment(Varyings in [[stage_in]], constant DrawConstants &draw [[buffer(0)]],
                              texture2d<float> image [[texture(0)]], sampler nearest [[sampler(0)]], sampler linear [[sampler(1)]]) {
    float4 color = in.color;
    if (draw.flags & kTextured) {
        float2 size = float2(draw.texture_size), at = in.uv;
        float4 texel;
        if (draw.flags & kSmooth) {
            // Many images share one texture, so filtering must not reach past the
            // part this primitive uses.
            if (!(draw.flags & kWrap)) {
                float2 lo = in.uv_box.xy + 0.5, hi = in.uv_box.zw - 0.5;
                at = select(clamp(at, lo, hi), (lo + hi) * 0.5, lo > hi);
            }
            texel = image.sample(linear, at / size, level(0));
        } else {
            if (!(draw.flags & kWrap)) at = clamp(at, in.uv_box.xy, max(in.uv_box.zw - 0.01, in.uv_box.xy));
            texel = image.sample(nearest, at / size, level(0));
        }
        if (draw.flags & kKeyed) {
            // Keyed images are stored premultiplied by their coverage.
            if (texel.a < 0.5) discard_fragment();
            texel.rgb /= max(texel.a, 0.01);
            if (!(draw.flags & kTextureAlpha)) texel.a = 1;
        }
        bool own_alpha = draw.flags & kTextureAlpha;
        switch (draw.combine) {
            case 1: case 7: color = float4(texel.rgb, own_alpha ? texel.a : color.a); break;                            // DECAL, COPY
            case 3: color = float4(mix(color.rgb, texel.rgb, own_alpha ? texel.a : 1.0), color.a); break;               // DECALALPHA
            case 4: color = float4(texel.rgb * color.rgb, texel.a * color.a); break;                                    // MODULATEALPHA
            case 8: color = float4(saturate(texel.rgb + color.rgb), color.a); break;                                    // ADD
            default: color = float4(texel.rgb * color.rgb, own_alpha ? texel.a : color.a); break;                       // MODULATE
        }
    }
    if (draw.flags & kSpecular) color.rgb = saturate(color.rgb + in.specular);
    if ((draw.flags & kAlphaTest) && !compare(draw.alpha_func, round(color.a * 255), draw.alpha_ref)) discard_fragment();
    return color;
}

// ---------------------------------------------------------------- whole images
struct ScreenVaryings {
    float4 position [[position]];
    float2 uv;
};

vertex ScreenVaryings screen_vertex(uint id [[vertex_id]], constant ScreenConstants &screen [[buffer(0)]]) {
    float2 corner = float2(id & 1, id >> 1);
    ScreenVaryings o;
    o.position = float4(corner.x * 2 - 1, 1 - corner.y * 2, 0, 1);
    o.uv = mix(float4(screen.source).xy, float4(screen.source).zw, corner);
    return o;
}

// Catmull-Rom in nine bilinear taps, for the low-resolution movies.
static float3 sample_bicubic(texture2d<float> image, sampler s, float2 uv, float2 size) {
    float2 at = uv * size, center = floor(at - 0.5) + 0.5, f = at - center;
    float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f)), w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
    float2 w2 = f * (0.5 + f * (2.0 - 1.5 * f)), w3 = f * f * (-0.5 + 0.5 * f);
    float2 w12 = w1 + w2, p0 = (center - 1) / size, p3 = (center + 2) / size, p12 = (center + w2 / w12) / size;
    float3 c = 0;
    c += image.sample(s, float2(p0.x, p0.y)).rgb * w0.x * w0.y;
    c += image.sample(s, float2(p12.x, p0.y)).rgb * w12.x * w0.y;
    c += image.sample(s, float2(p3.x, p0.y)).rgb * w3.x * w0.y;
    c += image.sample(s, float2(p0.x, p12.y)).rgb * w0.x * w12.y;
    c += image.sample(s, float2(p12.x, p12.y)).rgb * w12.x * w12.y;
    c += image.sample(s, float2(p3.x, p12.y)).rgb * w3.x * w12.y;
    c += image.sample(s, float2(p0.x, p3.y)).rgb * w0.x * w3.y;
    c += image.sample(s, float2(p12.x, p3.y)).rgb * w12.x * w3.y;
    c += image.sample(s, float2(p3.x, p3.y)).rgb * w3.x * w3.y;
    return saturate(c);
}

fragment float4 screen_fragment(ScreenVaryings in [[stage_in]], constant ScreenConstants &screen [[buffer(0)]],
                                texture2d<float> image [[texture(0)]], sampler linear [[sampler(0)]]) {
    float3 c = screen.bicubic ? sample_bicubic(image, linear, in.uv, float2(screen.source_size)) : image.sample(linear, in.uv).rgb;
    return float4(pow(c, 1.0 / screen.brightness), 1);
}

// The same brightness for the menus around the game, as a SwiftUI colour effect.
[[stitchable]] half4 menu_brightness(float2, half4 color, float brightness) {
    return half4(pow(color.rgb, half3(1.0 / brightness)), color.a);
}

// Reduces a high-resolution target to the size the game thinks it has.
fragment float4 reduce_fragment(ScreenVaryings in [[stage_in]], constant ScreenConstants &screen [[buffer(0)]],
                                texture2d<float> image [[texture(0)]]) {
    uint scale = uint(float2(screen.source_size).x);
    uint2 origin = uint2(in.position.xy) * scale;
    float3 sum = 0;
    for (uint y = 0; y < scale; y++)
        for (uint x = 0; x < scale; x++) sum += image.read(origin + uint2(x, y)).rgb;
    return float4(sum / float(scale * scale), 1);
}
