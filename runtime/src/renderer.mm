// Metal 4 renderer behind the DirectX layer.
//
// Every surface Direct3D draws into has a Target: a multisampled image several
// times larger than the picture the game asks for, plus its resolved copy. Draw
// calls of a frame normally end up in a single render pass. Textures are
// converted to BGRA on upload and never modified in place: a changed surface
// gets a fresh image, so uploads can all run ahead of the frame's render pass.
#include <TargetConditionals.h>
#if !TARGET_OS_SIMULATOR  // see renderer_simulator.mm

#import "renderer.h"

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>

#include <atomic>
#include <condition_variable>
#include <deque>
#include <map>
#include <mutex>
#include <unordered_map>

#include "../../shaders/shared.h"
#include "ddraw.h"
#include "movie.h"
#include "platform.h"

static_assert(sizeof(GameVertex) == 48 && sizeof(DrawConstants) == 32 && sizeof(ScreenConstants) == 32);

namespace {
constexpr int kFrames = 3, kSamples = 4;
constexpr NSUInteger kChunk = 4 << 20;
constexpr MTLPixelFormat kFormat = MTLPixelFormatBGRA8Unorm, kDepth = MTLPixelFormatDepth32Float;

// ---------------------------------------------------------------- shared state
std::mutex lock;  // guards the settings below, which other threads change
std::condition_variable resumed;
renderer::Options options;
CGSize output = {1280, 960};
std::string shot_path;
bool suspended;
std::atomic<double> fps;

// ---------------------------------------------------------------- GPU objects
id<MTLDevice> gpu;
CAMetalLayer *layer;
id<MTL4CommandQueue> queue;
id<MTL4Compiler> compiler;
id<MTLLibrary> library;
id<MTLSharedEvent> timeline;
id<MTLResidencySet> residency;
id<MTL4ArgumentTable> vertex_table, fragment_table, screen_table;
id<MTLSamplerState> nearest, linear, screen_sampler;
id<MTLRenderPipelineState> game_base, screen_pipeline, reduce_pipeline;
std::map<int, id<MTLRenderPipelineState>> game_pipelines;
std::map<int, id<MTLDepthStencilState>> depth_states;
u64 submitted;  // timeline value of the last submission

// One of kFrames submissions that can be in flight.
struct Slot {
    id<MTL4CommandAllocator> render_memory, upload_memory;
    id<MTL4CommandBuffer> render, upload;
    std::vector<id<MTLBuffer>> chunks;
    size_t chunk = 0;
    NSUInteger used = 0;
    u64 value = 0;
};
Slot slots[kFrames];
int slot_index;
bool recording;
id<MTL4ComputeCommandEncoder> upload_encoder;
id<MTL4RenderCommandEncoder> pass;

struct Allocation { u8 *cpu; MTLGPUAddress gpu; id<MTLBuffer> buffer; NSUInteger offset; };

// Things the GPU may still be using: images go back to the pool, others are dropped.
struct Retired { id<MTLAllocation> object; bool reuse; u64 value; };
std::deque<Retired> retired;
std::unordered_multimap<u64, id<MTLTexture>> pool;

struct Target {
    id<MTLTexture> color, samples, depth;
    int scale = 0;
    bool drawn = false;        // `color` holds something worth showing
    bool samples_kept = false; // the pass was interrupted and can be resumed
    bool clear_color = false, clear_depth = false;
    float depth_value = 1;
    u32 color_value = 0;
    std::vector<u8> shadow;    // guest pixels as they were when last in sync
};
struct Image {
    id<MTLTexture> texture[2];  // [1] has the colour key cut out
    u32 version[2] = {}, palette_version[2] = {};
    const Palette *palette[2] = {};
};
Surface *pass_surface;

// Consecutive draws with the same state are merged.
struct BatchKey {
    id<MTLTexture> texture;
    DrawConstants constants;
    int pipeline = -1, depth = -1;
    MTLScissorRect scissor;
    bool same(const BatchKey &o) const {
        return texture == o.texture && pipeline == o.pipeline && depth == o.depth && !memcmp(&constants, &o.constants, sizeof constants) &&
               !memcmp(&scissor, &o.scissor, sizeof scissor);
    }
};
BatchKey batch;
Allocation batch_memory;
NSUInteger batch_vertices, batch_room;

void keep(id<MTLAllocation> a) { [residency addAllocation:a]; }

// ---------------------------------------------------------------- submissions
Slot &slot() {
    Slot &s = slots[slot_index];
    if (recording) return s;
    if (s.value) [timeline waitUntilSignaledValue:s.value timeoutMS:5000];
    [s.render_memory reset];
    [s.upload_memory reset];
    [s.render beginCommandBufferWithAllocator:s.render_memory];
    [s.upload beginCommandBufferWithAllocator:s.upload_memory];
    s.chunk = 0;
    s.used = 0;
    recording = true;
    u64 done = timeline.signaledValue;
    bool dropped = false;
    while (!retired.empty() && retired.front().value <= done) {
        Retired &r = retired.front();
        if (r.reuse && pool.size() < 64) {
            id<MTLTexture> t = (id<MTLTexture>)r.object;
            pool.emplace((u64)t.width << 32 | t.height, t);
        } else {
            [residency removeAllocation:r.object];
            dropped = true;
        }
        retired.pop_front();
    }
    if (dropped) [residency commit];
    return s;
}

Allocation allocate(NSUInteger size, NSUInteger align = 16) {
    Slot &s = slot();
    s.used = (s.used + align - 1) & ~(align - 1);
    if (s.chunk < s.chunks.size() && s.used + size > s.chunks[s.chunk].length) { s.chunk++; s.used = 0; }
    if (s.chunk == s.chunks.size()) {
        id<MTLBuffer> b = [gpu newBufferWithLength:MAX(kChunk, size) options:MTLResourceStorageModeShared | MTLResourceCPUCacheModeWriteCombined];
        b.label = @"Frame data";
        keep(b);
        s.chunks.push_back(b);
    }
    id<MTLBuffer> b = s.chunks[s.chunk];
    if (size > b.length) return allocate(size, align);  // a small chunk was reused: move on to the next
    Allocation a{(u8 *)b.contents + s.used, b.gpuAddress + s.used, b, s.used};
    s.used += size;
    return a;
}

void end_batch();
void end_pass(bool final);

// Sends everything recorded so far. `drawable` is presented when given.
void submit(id<CAMetalDrawable> drawable = nil) {
    if (!recording) return;
    end_pass(false);
    if (upload_encoder) {
        [upload_encoder barrierAfterStages:MTLStageBlit beforeQueueStages:MTLStageFragment visibilityOptions:MTL4VisibilityOptionDevice];
        [upload_encoder endEncoding];
        upload_encoder = nil;
    }
    Slot &s = slots[slot_index];
    [s.upload endCommandBuffer];
    [s.render endCommandBuffer];
    [residency commit];
    {
        std::unique_lock l(lock);
        resumed.wait(l, [] { return !suspended; });
        id<MTL4CommandBuffer> buffers[] = {s.upload, s.render};
        if (drawable) [queue waitForDrawable:drawable];
        static MTL4CommitOptions *feedback = [] {
            MTL4CommitOptions *o = [MTL4CommitOptions new];
            [o addFeedbackHandler:^(id<MTL4CommitFeedback> f) { if (f.error) ERR("GPU error: %s", f.error.localizedDescription.UTF8String); }];
            return o;
        }();
        [queue commit:buffers count:2 options:feedback];
        s.value = ++submitted;
        [queue signalEvent:timeline value:submitted];
        if (drawable) {
            [queue signalDrawable:drawable];
            [drawable present];
        }
    }
    recording = false;
    slot_index = (slot_index + 1) % kFrames;
}
void retire(id<MTLAllocation> a, bool reuse) { if (a) retired.push_back({a, reuse, submitted + 1}); }

// ---------------------------------------------------------------- images
id<MTLTexture> new_target(u32 w, u32 h, MTLPixelFormat format, int samples, MTLTextureUsage usage, NSString *label) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:NO];
    d.storageMode = MTLStorageModePrivate;
    d.usage = usage;
    if (samples > 1) { d.textureType = MTLTextureType2DMultisample; d.sampleCount = (NSUInteger)samples; }
    id<MTLTexture> t = [gpu newTextureWithDescriptor:d];
    t.label = label;
    keep(t);
    return t;
}

// Uploads BGRA pixels into an image nobody is using.
template <class Fill> id<MTLTexture> upload(u32 w, u32 h, NSString *label, Fill fill) {
    slot();
    u64 key = (u64)w << 32 | h;
    id<MTLTexture> t;
    if (auto it = pool.find(key); it != pool.end()) { t = it->second; pool.erase(it); }
    else t = new_target(w, h, kFormat, 1, MTLTextureUsageShaderRead, label);
    Allocation a = allocate((NSUInteger)w * h * 4, 256);
    fill((u32 *)a.cpu);
    if (!upload_encoder) @autoreleasepool {
        upload_encoder = [slot().upload computeCommandEncoder];
        upload_encoder.label = @"Texture uploads";
    }
    [upload_encoder copyFromBuffer:a.buffer sourceOffset:a.offset sourceBytesPerRow:w * 4 sourceBytesPerImage:(NSUInteger)w * h * 4
                        sourceSize:MTLSizeMake(w, h, 1) toTexture:t destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
    return t;
}

// Pixel value -> BGRA for every possible value of an 8 or 16 bit format.
struct Lut { PixelFormat format; std::vector<u32> argb; };
const u32 *lut16(const Surface *s) {
    static std::vector<Lut> luts;
    for (auto &l : luts) if (l.format == s->fmt) return l.argb.data();
    Lut l{s->fmt, std::vector<u32>(65536)};
    for (u32 i = 0; i < 65536; i++) l.argb[i] = to_argb(s, i);
    luts.push_back(std::move(l));
    return luts.back().argb.data();
}
void convert(const Surface *s, u32 *out, bool keyed) {
    const u32 *lut = nullptr;
    u32 small[256];
    if (s->fmt.bits <= 8) {
        for (u32 i = 0; i < 256; i++) small[i] = to_argb(s, i);
        if (keyed) small[s->key & 255] = 0;
        lut = small;
    } else if (s->fmt.bits == 16) lut = lut16(s);
    for (u32 y = 0; y < s->h; y++, out += s->w) {
        const u8 *row = rt::ptr(s->pixels + y * s->pitch);
        switch (s->fmt.bits) {
            case 4: for (u32 x = 0; x < s->w; x++) out[x] = lut[(row[x / 2] >> (x & 1 ? 0 : 4)) & 15]; break;
            case 8: for (u32 x = 0; x < s->w; x++) out[x] = lut[row[x]]; break;
            case 16: {
                auto *p = (const u16 *)row;
                if (keyed) for (u32 x = 0; x < s->w; x++) out[x] = p[x] == (u16)s->key ? 0 : lut[p[x]];
                else for (u32 x = 0; x < s->w; x++) out[x] = lut[p[x]];
                break;
            }
            case 24: for (u32 x = 0; x < s->w; x++) out[x] = 0xFF000000 | row[3 * x] | row[3 * x + 1] << 8 | row[3 * x + 2] << 16; break;
            default: for (u32 x = 0; x < s->w; x++) out[x] = to_argb(s, ((const u32 *)row)[x]); break;
        }
    }
}
id<MTLTexture> image_of(Surface *s, bool keyed) {
    if (!s->gpu) s->gpu = new Image;
    auto *i = (Image *)s->gpu;
    const Palette *p = s->fmt.indexed ? palette_of(s) : nullptr;
    if (!i->texture[keyed] || i->version[keyed] != s->version || i->palette[keyed] != p || (p && i->palette_version[keyed] != p->version)) {
        retire(i->texture[keyed], true);
        i->texture[keyed] = upload(s->w, s->h, @"Game texture", [&](u32 *out) { convert(s, out, keyed); });
        i->version[keyed] = s->version;
        i->palette[keyed] = p;
        i->palette_version[keyed] = p ? p->version : 0;
    }
    return i->texture[keyed];
}

// ---------------------------------------------------------------- pipelines
MTL4LibraryFunctionDescriptor *function(NSString *name) {
    MTL4LibraryFunctionDescriptor *f = [MTL4LibraryFunctionDescriptor new];
    f.library = library;
    f.name = name;
    return f;
}
id<MTLRenderPipelineState> build(MTL4RenderPipelineDescriptor *d) {
    NSError *error;
    id<MTLRenderPipelineState> p = [compiler newRenderPipelineStateWithDescriptor:d compilerTaskOptions:nil error:&error];
    if (!p) ERR("pipeline %s: %s", d.label.UTF8String, error.localizedDescription.UTF8String);
    return p;
}
MTLBlendFactor factor(gfx::Blend b, bool source) {
    switch (b) {
        case gfx::Blend::Zero: return MTLBlendFactorZero;
        case gfx::Blend::One: return MTLBlendFactorOne;
        case gfx::Blend::SrcColor: return MTLBlendFactorSourceColor;
        case gfx::Blend::InvSrcColor: return MTLBlendFactorOneMinusSourceColor;
        case gfx::Blend::SrcAlpha: return MTLBlendFactorSourceAlpha;
        case gfx::Blend::InvSrcAlpha: return MTLBlendFactorOneMinusSourceAlpha;
        // The game's display mode has no alpha channel, which reads as opaque.
        case gfx::Blend::DstAlpha: return MTLBlendFactorOne;
        case gfx::Blend::InvDstAlpha: return MTLBlendFactorZero;
        case gfx::Blend::DstColor: return MTLBlendFactorDestinationColor;
        case gfx::Blend::InvDstColor: return MTLBlendFactorOneMinusDestinationColor;
    }
    return source ? MTLBlendFactorOne : MTLBlendFactorZero;
}
// The shader is compiled once without blend state; each combination the game
// uses is then specialised from it, which takes no shader compilation.
int pipeline_for(const gfx::State &s) {
    int key = s.blend ? (int)s.src << 8 | (int)s.dst : 0;
    if (game_pipelines.count(key)) return key;
    MTL4RenderPipelineDescriptor *d = [MTL4RenderPipelineDescriptor new];
    d.label = [NSString stringWithFormat:@"Game blend %x", key];
    d.rasterSampleCount = kSamples;
    auto *c = d.colorAttachments[0];
    c.pixelFormat = kFormat;
    c.writeMask = MTLColorWriteMaskAll;
    c.blendingState = key ? MTL4BlendStateEnabled : MTL4BlendStateDisabled;
    if (key) {
        c.sourceRGBBlendFactor = factor(s.src, true);
        c.destinationRGBBlendFactor = factor(s.dst, false);
        c.sourceAlphaBlendFactor = MTLBlendFactorZero;
        c.destinationAlphaBlendFactor = MTLBlendFactorOne;
        c.rgbBlendOperation = c.alphaBlendOperation = MTLBlendOperationAdd;
    }
    NSError *error;
    id<MTLRenderPipelineState> p = [compiler newRenderPipelineStateBySpecializationWithDescriptor:d pipeline:game_base error:&error];
    if (!p) { ERR("pipeline %s: %s", d.label.UTF8String, error.localizedDescription.UTF8String); p = game_base; }
    game_pipelines[key] = p;
    return key;
}
int depth_for(const gfx::State &s) {
    int key = s.z_test ? s.z_func | s.z_write << 4 : 8;
    if (depth_states[key]) return key;
    MTLDepthStencilDescriptor *d = [MTLDepthStencilDescriptor new];
    d.depthCompareFunction = (MTLCompareFunction)(((key & 15) - 1) & 7);  // D3DCMP_* and Metal agree on the order
    d.depthWriteEnabled = key >> 4;
    d.label = [NSString stringWithFormat:@"Depth %x", key];
    depth_states[key] = [gpu newDepthStencilStateWithDescriptor:d];
    return key;
}

// ---------------------------------------------------------------- passes
int wanted_scale() {
    std::lock_guard l(lock);
    if (options.scale) return std::clamp(options.scale, 1, 9);
    return std::clamp((int)ceil(output.height / 240.0), 2, 9);
}
Target *target_of(Surface *s) {
    if (!s->gpu) s->gpu = new Target;
    auto *t = (Target *)s->gpu;
    int scale = s->h <= 240 ? wanted_scale() : (wanted_scale() + 1) / 2;
    if (t->color && t->scale != scale && !t->drawn && !t->samples_kept && s != pass_surface) {
        // Resolution changed: rebuild once nothing of the old image is needed.
        retire(t->color, false); retire(t->samples, false); retire(t->depth, false);
        t->color = t->samples = t->depth = nil;
    }
    if (!t->color) {
        t->scale = scale;
        t->color = new_target(s->w * (u32)scale, s->h * (u32)scale, kFormat, 1, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead, @"Frame");
    }
    return t;
}

void end_batch() {
    if (!batch_vertices) return;
    [pass setRenderPipelineState:game_pipelines[batch.pipeline]];
    [pass setDepthStencilState:depth_states[batch.depth]];
    [pass setScissorRect:batch.scissor];
    Allocation c = allocate(sizeof(DrawConstants));
    memcpy(c.cpu, &batch.constants, sizeof(DrawConstants));
    [vertex_table setAddress:batch_memory.gpu atIndex:0];
    [fragment_table setAddress:c.gpu atIndex:0];
    if (batch.texture) [fragment_table setTexture:batch.texture.gpuResourceID atIndex:0];
    [pass drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:batch_vertices];
    batch_vertices = batch_room = 0;
    batch_memory = {};
}

// The game's thread has no run loop to empty its autorelease pool. Every function
// here that makes temporary Metal objects therefore brings its own.
void begin_pass(Surface *s) { if (pass && pass_surface == s) return; @autoreleasepool {
    end_pass(false);
    Target *t = target_of(s);
    u32 w = s->w * (u32)t->scale, h = s->h * (u32)t->scale;
    if (!t->samples) t->samples = new_target(w, h, kFormat, kSamples, MTLTextureUsageRenderTarget, @"Frame samples");
    if (!t->depth) t->depth = new_target(w, h, kDepth, kSamples, MTLTextureUsageRenderTarget, @"Frame depth");
    MTL4RenderPassDescriptor *d = [MTL4RenderPassDescriptor new];
    auto *c = d.colorAttachments[0];
    c.texture = t->samples;
    c.resolveTexture = t->color;
    bool resume = t->samples_kept;
    c.loadAction = resume && !t->clear_color ? MTLLoadActionLoad : MTLLoadActionClear;
    u32 v = t->clear_color ? t->color_value : 0;
    c.clearColor = MTLClearColorMake((v >> 16 & 255) / 255.0, (v >> 8 & 255) / 255.0, (v & 255) / 255.0, 1);
    c.storeAction = MTLStoreActionUnknown;  // decided when the pass ends
    d.depthAttachment.texture = t->depth;
    d.depthAttachment.loadAction = resume && !t->clear_depth ? MTLLoadActionLoad : MTLLoadActionClear;
    d.depthAttachment.clearDepth = t->clear_depth ? t->depth_value : 1;
    d.depthAttachment.storeAction = MTLStoreActionUnknown;
    pass = [slot().render renderCommandEncoderWithDescriptor:d];
    pass.label = resume ? @"Game (resumed)" : @"Game";
    // Attachments are shared with the previous pass, and there is no implicit hazard tracking.
    [pass barrierAfterQueueStages:MTLStageFragment beforeStages:MTLStageFragment visibilityOptions:MTL4VisibilityOptionDevice];
    [pass setArgumentTable:vertex_table atStages:MTLRenderStageVertex];
    [pass setArgumentTable:fragment_table atStages:MTLRenderStageFragment];
    [pass setViewport:MTLViewport{0, 0, (double)w, (double)h, 0, 1}];
    [pass setCullMode:MTLCullModeNone];
    [pass setDepthClipMode:MTLDepthClipModeClip];
    t->clear_color = t->clear_depth = false;
    pass_surface = s;
    t->drawn = true;
} }
// `final`: the frame is complete, so samples and depth need not be kept.
void end_pass(bool final) {
    if (!pass) return;
    end_batch();
    auto *t = (Target *)pass_surface->gpu;
    [pass setColorStoreAction:final ? MTLStoreActionMultisampleResolve : MTLStoreActionStoreAndMultisampleResolve atIndex:0];
    [pass setDepthStoreAction:final ? MTLStoreActionDontCare : MTLStoreActionStore];
    [pass barrierAfterStages:MTLStageFragment beforeQueueStages:MTLStageFragment visibilityOptions:MTL4VisibilityOptionDevice];
    [pass endEncoding];
    pass = nil;
    pass_surface = nullptr;
    t->samples_kept = !final;
}

// Appends triangles with the given state; returns where to write the vertices.
GameVertex *add(const BatchKey &key, NSUInteger count) {
    if (batch_vertices && (!key.same(batch) || batch_vertices + count > batch_room)) end_batch();
    if (!batch_vertices) {
        batch = key;
        batch_room = std::max<NSUInteger>(count, 384);
        batch_memory = allocate(batch_room * sizeof(GameVertex));
    }
    auto *v = (GameVertex *)batch_memory.cpu + batch_vertices;
    batch_vertices += count;
    return v;
}
vec4_t clip(const Surface *s, float x, float y, float z, float w) {
    return simd_packed_float4{(x / (float)s->w * 2 - 1) * w, (1 - y / (float)s->h * 2) * w, z * w, w};
}
void add_quad(Surface *target, const BatchKey &key, PxRect d, vec4_t uv, u32 color, float z) {
    GameVertex *v = add(key, 6);
    static const int corner[6] = {0, 1, 2, 2, 1, 3};
    for (int i = 0; i < 6; i++) {
        bool right = corner[i] & 1, low = corner[i] >> 1;
        v[i].position = clip(target, (float)(right ? d.x1 : d.x0), (float)(low ? d.y1 : d.y0), z, 1);
        v[i].uv = simd_packed_float2{right ? uv[2] : uv[0], low ? uv[3] : uv[1]};
        v[i].uv_box = uv;
        v[i].color = color;
        v[i].specular = 0;
    }
}
MTLScissorRect scissor(const Surface *s, const Target *t, PxRect r) {
    auto edge = [&](i32 v, u32 max) { return (NSUInteger)std::clamp(v, 0, (i32)max) * (NSUInteger)t->scale; };
    NSUInteger x0 = edge(r.x0, s->w), y0 = edge(r.y0, s->h), x1 = edge(r.x1, s->w), y1 = edge(r.y1, s->h);
    return {x0, y0, x1 > x0 ? x1 - x0 : 0, y1 > y0 ? y1 - y0 : 0};
}
PxRect whole(const Surface *s) { return {0, 0, (i32)s->w, (i32)s->h}; }

// Brings pixels the guest wrote into a target onto its high-resolution image.
// Only pixels that differ from what the guest was given are drawn.
void flush_guest_pixels(Surface *s) {
    if (!s->cpu_newer) return;
    s->cpu_newer = false;
    Target *t = target_of(s);
    size_t bytes = (size_t)s->pitch * s->h;
    const u8 *now = rt::ptr(s->pixels);
    bool diff = t->shadow.size() == bytes;
    if (diff && !memcmp(now, t->shadow.data(), bytes)) return;
    id<MTLTexture> image = upload(s->w, s->h, @"Guest pixels", [&](u32 *out) {
        convert(s, out, false);
        if (!diff) return;
        u32 px = s->fmt.bits / 8;
        for (u32 y = 0; y < s->h; y++)
            for (u32 x = 0; x < s->w; x++) {
                size_t at = (size_t)y * s->pitch + (size_t)x * px;
                if (!memcmp(now + at, t->shadow.data() + at, px)) out[y * s->w + x] = 0;
            }
    });
    begin_pass(s);
    BatchKey key;
    gfx::State state;
    state.z_test = state.z_write = false;
    key.texture = image;
    key.constants = {{(float)s->w, (float)s->h}, 0, kTextured | (diff ? (u32)kKeyed : 0u), 1, 8, {}};
    key.pipeline = pipeline_for(state);
    key.depth = depth_for(state);
    key.scissor = scissor(s, t, whole(s));
    add_quad(s, key, whole(s), vec4_t{0, 0, (float)s->w, (float)s->h}, 0xFFFFFFFF, 0);
    retire(image, true);
    t->shadow.assign(now, now + bytes);
}

// ---------------------------------------------------------------- output
// The game's picture is 4:3. A movie lies inside it: the game puts all of them, 640 x 320,
// in the middle of its 640 x 480, however wide the display is.
constexpr double kPicture = 4.0 / 3.0;
CGSize inside(CGSize box, double aspect) {
    if (box.width / box.height > aspect) return CGSizeMake(round(box.height * aspect), box.height);
    return CGSizeMake(box.width, round(box.width / aspect));
}
MTLViewport fit(CGSize out, double aspect, bool stretch) {
    CGSize s = out;
    if (!stretch) {
        s = inside(out, kPicture);
        if (aspect != kPicture) s = inside(s, aspect);
    }
    return {floor((out.width - s.width) / 2), floor((out.height - s.height) / 2), s.width, s.height, 0, 1};
}
void screen_pass(id<MTLTexture> to, id<MTLTexture> from, MTLViewport view, bool bicubic, float brightness, id<MTLRenderPipelineState> pipeline, float scale) { @autoreleasepool {
    MTL4RenderPassDescriptor *d = [MTL4RenderPassDescriptor new];
    auto *c = d.colorAttachments[0];
    c.texture = to;
    c.loadAction = MTLLoadActionClear;
    c.clearColor = MTLClearColorMake(0, 0, 0, 1);
    c.storeAction = MTLStoreActionStore;
    id<MTL4RenderCommandEncoder> e = [slot().render renderCommandEncoderWithDescriptor:d];
    e.label = @"Output";
    [e barrierAfterQueueStages:MTLStageFragment beforeStages:MTLStageFragment visibilityOptions:MTL4VisibilityOptionDevice];
    if (from) {
        Allocation a = allocate(sizeof(ScreenConstants));
        ScreenConstants k = {{0, 0, 1, 1}, {scale ? scale : (float)from.width, (float)from.height}, brightness, bicubic};
        memcpy(a.cpu, &k, sizeof k);
        [screen_table setAddress:a.gpu atIndex:0];
        [screen_table setTexture:from.gpuResourceID atIndex:0];
        [e setArgumentTable:screen_table atStages:MTLRenderStageVertex | MTLRenderStageFragment];
        [e setRenderPipelineState:pipeline];
        [e setViewport:view];
        [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    }
    [e barrierAfterStages:MTLStageFragment beforeQueueStages:MTLStageFragment | MTLStageBlit visibilityOptions:MTL4VisibilityOptionDevice];
    [e endEncoding];
} }
id<MTLBuffer> copy_out(id<MTLTexture> t) { @autoreleasepool {
    NSUInteger w = t.width, h = t.height;
    id<MTLBuffer> b = [gpu newBufferWithLength:w * h * 4 options:MTLResourceStorageModeShared];
    b.label = @"Readback";
    keep(b);
    id<MTL4ComputeCommandEncoder> e = [slot().render computeCommandEncoder];
    e.label = @"Readback";
    [e barrierAfterQueueStages:MTLStageFragment beforeStages:MTLStageBlit visibilityOptions:MTL4VisibilityOptionDevice];
    [e copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, 1) toBuffer:b
         destinationOffset:0 destinationBytesPerRow:w * 4 destinationBytesPerImage:w * h * 4];
    [e endEncoding];
    submit();
    [timeline waitUntilSignaledValue:submitted timeoutMS:5000];
    retire(b, false);
    return b;
} }
void save_png(id<MTLBuffer> pixels, NSUInteger w, NSUInteger h, const std::string &path) { @autoreleasepool {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(pixels.contents, w, h, 8, w * 4, space, (uint32_t)kCGImageAlphaNoneSkipFirst | (uint32_t)kCGBitmapByteOrder32Little);
    CGImageRef image = CGBitmapContextCreateImage(ctx);
    NSURL *url = [NSURL fileURLWithPath:@(path.c_str())];
    CGImageDestinationRef out = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("public.png"), 1, nil);
    if (out) {
        CGImageDestinationAddImage(out, image, nil);
        if (!CGImageDestinationFinalize(out)) ERR("cannot write %s", path.c_str());
        CFRelease(out);
    }
    CGImageRelease(image);
    CGContextRelease(ctx);
    CGColorSpaceRelease(space);
} }
void count_frame() {
    static double start;
    static int frames;
    double now = CACurrentMediaTime();
    frames++;
    if (now - start >= 1) { fps = frames / (now - start); start = now; frames = 0; }
}

// Shows an image (or black) on the display and in a pending screenshot.
void show_image(id<MTLTexture> from, double aspect, bool bicubic) {
    renderer::Options o;
    CGSize size;
    std::string shot;
    { std::lock_guard l(lock); o = options; size = output; shot.swap(shot_path); }
    slot();
    if (!shot.empty() || !layer) {
        static id<MTLTexture> offscreen;
        if (!offscreen || offscreen.width != (NSUInteger)size.width || offscreen.height != (NSUInteger)size.height) {
            retire(offscreen, false);
            offscreen = new_target((u32)size.width, (u32)size.height, kFormat, 1, MTLTextureUsageRenderTarget, @"Offscreen output");
        }
        screen_pass(offscreen, from, fit(size, aspect, o.stretch), bicubic, o.brightness, screen_pipeline, 0);
        if (!shot.empty()) save_png(copy_out(offscreen), offscreen.width, offscreen.height, shot);
    }
    if (layer) {
        @autoreleasepool {
            if (!CGSizeEqualToSize(layer.drawableSize, size)) layer.drawableSize = size;
            id<CAMetalDrawable> drawable = [layer nextDrawable];
            if (drawable) {
                CGSize real = CGSizeMake(drawable.texture.width, drawable.texture.height);
                screen_pass(drawable.texture, from, fit(real, aspect, o.stretch), bicubic, o.brightness, screen_pipeline, 0);
            }
            submit(drawable);
        }
    } else submit();
    count_frame();
}
}  // namespace

// ---------------------------------------------------------------- the interface used by DirectDraw and Direct3D
namespace gfx {
void draw(Surface *s, Prim prim, const Vertex *in, u32 count, const State &st) {
    if (!gpu || count < (prim == Prim::Points ? 1 : prim <= Prim::LineStrip ? 2 : 3)) return;
    flush_guest_pixels(s);
    BatchKey key;
    key.constants = {{1, 1}, (float)st.alpha_ref, 0, st.combine, st.alpha_func, {}};
    float tw = 1, th = 1;
    if (Surface *tex = st.texture) {
        bool keyed = st.color_key && tex->has_key;
        if (tex->is_target) {
            read_back(tex);
            LOG_ONCE("render target used as a texture");
        }
        key.texture = tex->is_target ? nil : image_of(tex, keyed);
        tw = (float)tex->w; th = (float)tex->h;
        key.constants.texture_size = simd_packed_float2{tw, th};
        bool smooth;
        { std::lock_guard l(lock); smooth = options.smooth; }
        if (key.texture) key.constants.flags = kTextured | (keyed ? (u32)kKeyed : 0u) | (tex->fmt.a ? (u32)kTextureAlpha : 0u) | (st.linear || smooth ? (u32)kSmooth : 0u);
    }
    if (st.alpha_test) key.constants.flags |= kAlphaTest;
    if (st.specular) key.constants.flags |= kSpecular;
    key.pipeline = pipeline_for(st);
    key.depth = depth_for(st);
    Target *t = target_of(s);
    key.scissor = scissor(s, t, st.vw ? PxRect{st.vx, st.vy, st.vx + st.vw, st.vy + st.vh} : whole(s));
    if (!key.scissor.width || !key.scissor.height) return;
    begin_pass(s);

    auto put = [&](GameVertex &o, const Vertex &v, const vec4_t &box, const Vertex &shade) {
        // Points behind the camera have a negative rhw; keeping the sign restores
        // the original clip-space position, so the GPU clips them as Direct3D did.
        float w = fabsf(v.rhw) > 1e-7f ? 1 / v.rhw : 1;
        o.position = clip(s, v.x, v.y, v.z, w);
        o.uv = simd_packed_float2{v.u * tw, v.v * th};
        o.uv_box = box;
        o.color = shade.color;
        o.specular = shade.specular;
    };
    auto box_of = [&](std::initializer_list<const Vertex *> vs) {
        vec4_t b = {1e9f, 1e9f, -1e9f, -1e9f};
        for (auto *v : vs) {
            float u = v->u * tw, w = v->v * th;
            b[0] = std::min(b[0], u); b[1] = std::min(b[1], w); b[2] = std::max(b[2], u); b[3] = std::max(b[3], w);
        }
        return b;
    };
    auto triangle = [&](const Vertex &a, const Vertex &b, const Vertex &c, const vec4_t &box) {
        BatchKey k = key;
        if (box[0] < -0.5f || box[1] < -0.5f || box[2] > tw + 0.5f || box[3] > th + 0.5f) k.constants.flags |= kWrap;
        GameVertex *o = add(k, 3);
        put(o[0], a, box, a);
        put(o[1], b, box, st.flat ? a : b);
        put(o[2], c, box, st.flat ? a : c);
    };
    switch (prim) {
        case Prim::Triangles:
            for (u32 i = 0; i + 2 < count; i += 3) triangle(in[i], in[i + 1], in[i + 2], box_of({&in[i], &in[i + 1], &in[i + 2]}));
            break;
        case Prim::TriangleStrip:
            for (u32 i = 0; i + 2 < count; i += 2) {
                // Two triangles at a time form a quad with a common texture rectangle.
                bool pair = i + 3 < count;
                vec4_t box = pair ? box_of({&in[i], &in[i + 1], &in[i + 2], &in[i + 3]}) : box_of({&in[i], &in[i + 1], &in[i + 2]});
                triangle(in[i], in[i + 1], in[i + 2], box);
                if (pair) triangle(in[i + 1], in[i + 2], in[i + 3], box);
            }
            break;
        case Prim::TriangleFan: {
            vec4_t box = count == 4 ? box_of({&in[0], &in[1], &in[2], &in[3]}) : vec4_t{};
            for (u32 i = 1; i + 1 < count; i++) triangle(in[0], in[i], in[i + 1], count == 4 ? box : box_of({&in[0], &in[i], &in[i + 1]}));
            break;
        }
        case Prim::Points: case Prim::Lines: case Prim::LineStrip: {
            // One game pixel wide, as thin rectangles.
            u32 step = prim == Prim::Lines ? 2 : 1;
            for (u32 i = 0; i + (prim == Prim::Points ? 0 : 1) < count; i += step) {
                Vertex a = in[i], b = prim == Prim::Points ? in[i] : in[i + 1];
                float dx = b.x - a.x, dy = b.y - a.y, len = sqrtf(dx * dx + dy * dy);
                if (len < 0.01f) { b.x += 1; dx = 1; dy = 0; len = 1; }
                float nx = -dy / len * 0.5f, ny = dx / len * 0.5f;
                Vertex q[4] = {a, a, b, b};
                for (int k = 0; k < 4; k++) { float side = k & 1 ? 1.f : -1.f; q[k].x += nx * side + 0.5f; q[k].y += ny * side + 0.5f; }
                vec4_t box = box_of({&a, &b});
                triangle(q[0], q[1], q[2], box);
                triangle(q[1], q[2], q[3], box);
            }
        }
    }
}

void clear(Surface *s, const PxRect *rects, u32 n, bool color, u32 argb, bool z, float depth) {
    if (!gpu || (!color && !z)) return;
    Target *t = target_of(s);
    for (u32 i = 0; i < n; i++) {
        const PxRect &r = rects[i];
        bool all = r.x0 <= 0 && r.y0 <= 0 && r.x1 >= (i32)s->w && r.y1 >= (i32)s->h;
        if (all && color) s->cpu_newer = false;  // about to be overwritten
        if (all && pass_surface != s) {
            if (color) { t->clear_color = true; t->color_value = argb; }
            if (z) { t->clear_depth = true; t->depth_value = depth; }
            continue;
        }
        flush_guest_pixels(s);
        begin_pass(s);
        BatchKey key;
        State st;
        st.z_test = st.z_write = z;
        st.z_func = 8;
        if (!color) { st.blend = true; st.src = Blend::Zero; st.dst = Blend::One; }
        key.constants = {{1, 1}, 0, 0, 1, 8, {}};
        key.pipeline = pipeline_for(st);
        key.depth = depth_for(st);
        key.scissor = scissor(s, t, r);
        if (key.scissor.width && key.scissor.height) add_quad(s, key, r, vec4_t{}, argb | 0xFF000000, depth);
    }
}

void blit(Surface *dst, PxRect d, Surface *src, PxRect r, bool keyed) {
    if (!gpu) return;
    flush_guest_pixels(dst);
    BatchKey key;
    State st;
    st.z_test = st.z_write = false;
    float scale = 1;
    bool smooth;
    { std::lock_guard l(lock); smooth = options.smooth; }
    if (src->is_target) {
        flush_guest_pixels(src);
        if (pass_surface == src) end_pass(false);
        Target *t = target_of(src);
        if (!t->drawn || src == dst) { LOG_ONCE("blit from an empty target or onto itself"); return; }
        key.texture = t->color;
        scale = (float)t->scale;
        keyed = false;
        smooth = true;
    } else key.texture = image_of(src, keyed);
    begin_pass(dst);
    key.constants = {{(float)src->w * scale, (float)src->h * scale}, 0, kTextured | (keyed ? (u32)kKeyed : 0u) | (smooth ? (u32)kSmooth : 0u), 1, 8, {}};
    key.pipeline = pipeline_for(st);
    key.depth = depth_for(st);
    key.scissor = scissor(dst, target_of(dst), whole(dst));
    add_quad(dst, key, d, vec4_t{(float)r.x0 * scale, (float)r.y0 * scale, (float)r.x1 * scale, (float)r.y1 * scale}, 0xFFFFFFFF, 0);
}

void read_back(Surface *s) {
    if (!gpu || !s->is_target) return;
    Target *t = target_of(s);
    if (t->clear_color) begin_pass(s);
    if (pass_surface == s) end_pass(false);
    size_t bytes = (size_t)s->pitch * s->h;
    if (!t->drawn) { t->shadow.assign(rt::ptr(s->pixels), rt::ptr(s->pixels) + bytes); return; }
    rt::logf(2, "reading back %ux%u from%s", s->w, s->h, rt::stack_trace(6).c_str());
    id<MTLTexture> small = new_target(s->w, s->h, kFormat, 1, MTLTextureUsageRenderTarget, @"Reduced frame");
    screen_pass(small, t->color, {0, 0, (double)s->w, (double)s->h, 0, 1}, false, 1, reduce_pipeline, (float)t->scale);
    id<MTLBuffer> b = copy_out(small);
    retire(small, false);
    from_argb_rows(s, (const u32 *)b.contents);
    t->shadow.assign(rt::ptr(s->pixels), rt::ptr(s->pixels) + bytes);
}

void copy_target(Surface *front, Surface *back) {
    if (!gpu) return;
    flush_guest_pixels(back);
    Target *b = target_of(back);
    if (b->clear_color) begin_pass(back);
    if (pass_surface == back) end_pass(true);
    if (!b->drawn) return;
    // As with a real flip the two images trade places.
    Target *f = target_of(front);
    std::swap(f->color, b->color);
    std::swap(f->scale, b->scale);
    f->drawn = true;
    b->drawn = b->samples_kept = false;
    f->shadow.clear();
    b->shadow.clear();
    front->gpu_newer = back->gpu_newer = true;
    front->cpu_newer = back->cpu_newer = false;
}

void present(Surface *s) {
    if (!gpu || movie::playing()) return;
    flush_guest_pixels(s);
    if (pass_surface == s) end_pass(true);
    Target *t = target_of(s);
    show_image(t->drawn ? t->color : nil, kPicture, false);
}

void forget(Surface *s) {
    if (!s->gpu) return;
    if (s->is_target) {
        if (pass_surface == s) end_pass(true);
        auto *t = (Target *)s->gpu;
        retire(t->color, false); retire(t->samples, false); retire(t->depth, false);
        delete t;
    } else {
        auto *i = (Image *)s->gpu;
        for (id<MTLTexture> t : i->texture) retire(t, true);
        delete i;
    }
    s->gpu = nullptr;
}
void end_scene() {}
}  // namespace gfx

namespace movie {
void show(CVPixelBufferRef frame) { @autoreleasepool {
    IOSurfaceRef surface = CVPixelBufferGetIOSurface(frame);
    if (!gpu || !surface) return;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:kFormat width:CVPixelBufferGetWidth(frame)
                                                                               height:CVPixelBufferGetHeight(frame) mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> t = [gpu newTextureWithDescriptor:d iosurface:surface plane:0];
    t.label = @"Movie frame";
    keep(t);
    show_image(t, (double)t.width / (double)t.height, true);
    retire(t, false);
} }
void finished() {}
}  // namespace movie

// ---------------------------------------------------------------- setup
namespace renderer {
bool init(CAMetalLayer *l, id<MTLLibrary> lib, CGSize size) {
    layer = l;
    library = lib;
    output = size;
    id<MTLDevice> d = layer.device ?: MTLCreateSystemDefaultDevice();
    if (![d supportsFamily:MTLGPUFamilyMetal4] || !lib) { ERR("this device has no Metal 4 support, or the shaders are missing"); return false; }
    NSError *error;
    queue = [d newMTL4CommandQueue];
    compiler = [d newCompilerWithDescriptor:[MTL4CompilerDescriptor new] error:&error];
    timeline = [d newSharedEvent];
    MTLResidencySetDescriptor *r = [MTLResidencySetDescriptor new];
    r.label = @"Game resources";
    r.initialCapacity = 256;
    residency = [d newResidencySetWithDescriptor:r error:&error];
    if (!queue || !compiler || !residency) { ERR("Metal setup failed: %s", error.localizedDescription.UTF8String); return false; }
    [queue addResidencySet:residency];
    if (layer) {
        layer.device = d;
        layer.pixelFormat = kFormat;
        layer.framebufferOnly = YES;
        layer.opaque = YES;
        layer.maximumDrawableCount = 3;
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        layer.colorspace = space;
        CGColorSpaceRelease(space);
        [queue addResidencySet:layer.residencySet];
    }
    for (Slot &s : slots) {
        s.render_memory = [d newCommandAllocator];
        s.upload_memory = [d newCommandAllocator];
        s.render = [d newCommandBuffer];
        s.upload = [d newCommandBuffer];
        s.render.label = @"Render";
        s.upload.label = @"Uploads";
    }
    auto table = [&](NSUInteger buffers, NSUInteger textures, NSUInteger samplers, NSString *label) {
        MTL4ArgumentTableDescriptor *t = [MTL4ArgumentTableDescriptor new];
        t.maxBufferBindCount = buffers;
        t.maxTextureBindCount = textures;
        t.maxSamplerStateBindCount = samplers;
        t.initializeBindings = YES;
        t.label = label;
        return [d newArgumentTableWithDescriptor:t error:nil];
    };
    vertex_table = table(1, 0, 0, @"Vertices");
    fragment_table = table(1, 1, 2, @"Draw state");
    screen_table = table(1, 1, 1, @"Output");
    MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
    sd.supportArgumentBuffers = YES;
    sd.sAddressMode = sd.tAddressMode = MTLSamplerAddressModeRepeat;
    nearest = [d newSamplerStateWithDescriptor:sd];
    sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear;
    linear = [d newSamplerStateWithDescriptor:sd];
    sd.sAddressMode = sd.tAddressMode = MTLSamplerAddressModeClampToEdge;
    screen_sampler = [d newSamplerStateWithDescriptor:sd];
    [fragment_table setSamplerState:nearest.gpuResourceID atIndex:0];
    [fragment_table setSamplerState:linear.gpuResourceID atIndex:1];
    [screen_table setSamplerState:screen_sampler.gpuResourceID atIndex:0];

    MTL4RenderPipelineDescriptor *p = [MTL4RenderPipelineDescriptor new];
    p.label = @"Game";
    p.vertexFunctionDescriptor = function(@"game_vertex");
    p.fragmentFunctionDescriptor = function(@"game_fragment");
    p.rasterSampleCount = kSamples;
    p.colorAttachments[0].pixelFormat = kFormat;
    p.colorAttachments[0].blendingState = MTL4BlendStateUnspecialized;
    p.colorAttachments[0].writeMask = MTLColorWriteMaskAll;
    game_base = build(p);
    p = [MTL4RenderPipelineDescriptor new];
    p.label = @"Output";
    p.vertexFunctionDescriptor = function(@"screen_vertex");
    p.fragmentFunctionDescriptor = function(@"screen_fragment");
    p.colorAttachments[0].pixelFormat = kFormat;
    screen_pipeline = build(p);
    p.label = @"Reduce";
    p.fragmentFunctionDescriptor = function(@"reduce_fragment");
    reduce_pipeline = build(p);
    if (!game_base || !screen_pipeline || !reduce_pipeline) return false;
    gpu = d;
    return true;
}
id<MTLDevice> device() { return gpu; }
void set_options(const Options &o) { std::lock_guard l(lock); options = o; }
void resize(double w, double h) { std::lock_guard l(lock); if (w >= 1 && h >= 1) output = CGSizeMake(w, h); }
void screenshot(const std::string &path) { std::lock_guard l(lock); shot_path = path; }
void set_suspended(bool on) {
    { std::lock_guard l(lock); suspended = on; }
    if (!on) resumed.notify_all();
    else if (timeline) [timeline waitUntilSignaledValue:submitted timeoutMS:500];
}
double frame_rate() { return fps; }
}  // namespace renderer
#endif
