// DirectShow: the one filter graph the game builds, to play its movies.
// The converter re-encodes them (Indeo 5 -> H.264); AVFoundation plays them.
#import <AVFoundation/AVFoundation.h>

#include "audio.h"
#include "files.h"
#include "guest.h"
#include "movie.h"
#include "platform.h"

using namespace rt;

constexpr u32 E_FAIL_ = 0x80004005, E_NOINTERFACE_ = 0x80004002;
#define M(name) [](const Args &a) -> u32
#define SELF(T) T *self = as<T>(a[0]); if (!self) { ERR("%s: bad object %08X", __func__, a[0]); return E_FAIL_; }

namespace {
struct Graph {
    AVPlayer *player;
    AVPlayerItem *item;
    AVPlayerItemVideoOutput *output;
    double duration = 0, last = 0;
    bool running = false;
    int refs = 0;
};
Graph *current;

// One COM object per interface; all of them share the graph.
struct Interface : Object {
    const char *kind() const override { return "filter graph"; }
    Graph *g;
    explicit Interface(Graph *graph) : g(graph) { g->refs++; }
    ~Interface() override {
        if (--g->refs) return;
        [g->player pause];
        if (current == g) { current = nullptr; movie::finished(); }
        delete g;
    }
};

double position(Graph *g) {
    double t = CMTimeGetSeconds(g->player.currentTime);
    if (!isfinite(t)) t = 0;
    // The player can settle a few milliseconds short of the end.
    if (g->duration > 0 && t > g->duration - 0.05) t = g->duration;
    return t;
}
}  // namespace

namespace movie {
bool playing() { return current && current->running; }
void set_paused(bool paused) {
    if (!playing()) return;
    if (paused) [current->player pause]; else [current->player play];
}
void update() { @autoreleasepool {
    Graph *g = current;
    if (!g || !g->running) return;
    if (float v = audio::volume(); g->player.volume != v) g->player.volume = v;
    CMTime t = g->player.currentTime;
    if ([g->output hasNewPixelBufferForItemTime:t])
        if (CVPixelBufferRef px = [g->output copyPixelBufferForItemTime:t itemTimeForDisplay:nil]) {
            show(px);
            CVPixelBufferRelease(px);
        }
} }
}  // namespace movie

static u32 com_addref(const Args &a) { Object *o = object(a[0]); return o ? (u32)++o->refs : 0; }
static u32 com_release(const Args &a) { return release(object(a[0])); }
static u32 com_ok(const Args &) { return 0; }
static u32 com_unsupported(const Args &a) { LOG_ONCE("unsupported DirectShow method called from %08X", w32(a.esp)); return E_FAIL_; }
static u32 graph_qi(const Args &a);

static u32 render_file(const Args &a) {
    SELF(Interface)
    std::string name;
    for (u32 p = a[1]; w16(p); p += 2) name += (char)w16(p);
    // "r505.bin" is an Indeo AVI in the original; the converter leaves "r505.mp4" next to it.
    std::string mp4 = name;
    if (auto dot = mp4.rfind('.'); dot != std::string::npos) mp4.resize(dot);
    std::string host = files::resolve(mp4 + ".mp4", false);
    if (host.empty()) { ERR("movie not converted: %s", name.c_str()); return E_FAIL_; }
    LOG("movie %s", name.c_str());
    Graph *g = self->g;
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:@(host.c_str())] options:@{AVURLAssetPreferPreciseDurationAndTimingKey : @YES}];
    dispatch_semaphore_t ready = dispatch_semaphore_create(0);
    [asset loadValuesAsynchronouslyForKeys:@[ @"duration", @"tracks" ] completionHandler:^{ dispatch_semaphore_signal(ready); }];
    dispatch_semaphore_wait(ready, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    g->duration = CMTimeGetSeconds(asset.duration);
    if (!(g->duration > 0)) return E_FAIL_;
    g->output = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:@{
        (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA), (id)kCVPixelBufferMetalCompatibilityKey : @YES}];
    g->item = [AVPlayerItem playerItemWithAsset:asset];
    [g->item addOutput:g->output];
    g->player = [AVPlayer playerWithPlayerItem:g->item];
    g->player.actionAtItemEnd = AVPlayerActionAtItemEndPause;
    g->player.volume = audio::volume();
    current = g;
    return 0;
}
static u32 run_graph(const Args &a) { SELF(Interface) [self->g->player play]; self->g->running = true; return 0; }
static u32 stop_graph(const Args &a) {
    SELF(Interface)
    [self->g->player pause];
    self->g->running = false;
    movie::finished();
    return 0;
}
static void put_double(u32 at, double v) { memcpy(ptr(at), &v, 8); }

#define UNKNOWN {"Graph::QueryInterface", 3, graph_qi}, {"Graph::AddRef", 1, com_addref}, {"Graph::Release", 1, com_release}
#define DISPATCH {"GetTypeInfoCount", 2, com_unsupported}, {"GetTypeInfo", 4, com_unsupported}, {"GetIDsOfNames", 6, com_unsupported}, {"Invoke", 9, com_unsupported}

static const Method builder_methods[] = {
    UNKNOWN, {"AddFilter", 3, com_ok}, {"RemoveFilter", 2, com_ok}, {"EnumFilters", 2, com_unsupported}, {"FindFilterByName", 3, com_unsupported},
    {"ConnectDirect", 4, com_unsupported}, {"Reconnect", 2, com_unsupported}, {"Disconnect", 2, com_unsupported}, {"SetDefaultSyncSource", 1, com_ok},
    {"Connect", 3, com_unsupported}, {"Render", 2, com_unsupported}, {"GraphBuilder::RenderFile", 3, render_file},
    {"AddSourceFilter", 4, com_unsupported}, {"SetLogFile", 2, com_ok}, {"Abort", 1, com_ok}, {"ShouldOperationContinue", 1, com_ok},
};
static const Method control_methods[] = {
    UNKNOWN, DISPATCH, {"MediaControl::Run", 1, run_graph},
    {"MediaControl::Pause", 1, M() { SELF(Interface) [self->g->player pause]; return 0; }},
    {"MediaControl::Stop", 1, stop_graph},
    {"MediaControl::GetState", 3, M() { SELF(Interface) w32(a[2]) = self->g->running ? 2 : 0; return 0; }},
    {"MediaControl::RenderFile", 2, render_file}, {"AddSourceFilter", 3, com_unsupported}, {"get_FilterCollection", 2, com_unsupported},
    {"get_RegFilterCollection", 2, com_unsupported}, {"MediaControl::StopWhenReady", 1, stop_graph},
};
static const Method position_methods[] = {
    UNKNOWN, DISPATCH, {"MediaPosition::get_Duration", 2, M() { SELF(Interface) put_double(a[1], self->g->duration); return 0; }},
    {"MediaPosition::put_CurrentPosition", 3, M() {
        SELF(Interface)
        u32 raw[2] = {a[1], a[2]};
        double t;
        memcpy(&t, raw, 8);
        [self->g->player seekToTime:CMTimeMakeWithSeconds(t, 600) toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
        return 0;
    }},
    {"MediaPosition::get_CurrentPosition", 2, M() { SELF(Interface) movie::update(); plat::idle(); put_double(a[1], position(self->g)); return 0; }},
    {"MediaPosition::get_StopTime", 2, M() { SELF(Interface) put_double(a[1], self->g->duration); return 0; }},
    {"MediaPosition::put_StopTime", 3, com_ok}, {"MediaPosition::get_PrerollTime", 2, M() { put_double(a[1], 0); return 0; }},
    {"MediaPosition::put_PrerollTime", 3, com_ok}, {"MediaPosition::put_Rate", 3, com_ok}, {"MediaPosition::get_Rate", 2, M() { put_double(a[1], 1); return 0; }},
    {"MediaPosition::CanSeekForward", 2, M() { w32(a[1]) = 0xFFFFFFFF; return 0; }}, {"MediaPosition::CanSeekBackward", 2, M() { w32(a[1]) = 0xFFFFFFFF; return 0; }},
};
#define PROP(name) {"VideoWindow::put_" name, 2, com_ok}, {"VideoWindow::get_" name, 2, M() { w32(a[1]) = 0; return 0; }}
static const Method window_methods[] = {
    UNKNOWN, DISPATCH, PROP("Caption"), PROP("WindowStyle"), PROP("WindowStyleEx"), PROP("AutoShow"), PROP("WindowState"), PROP("BackgroundPalette"),
    PROP("Visible"), PROP("Left"), PROP("Width"), PROP("Top"), PROP("Height"), PROP("Owner"), PROP("MessageDrain"),
    {"VideoWindow::get_BorderColor", 2, com_ok}, {"VideoWindow::put_BorderColor", 2, com_ok},
    {"VideoWindow::get_FullScreenMode", 2, M() { w32(a[1]) = 0; return 0; }}, {"VideoWindow::put_FullScreenMode", 2, com_ok},
    {"VideoWindow::SetWindowForeground", 2, com_ok}, {"VideoWindow::NotifyOwnerMessage", 5, com_ok}, {"VideoWindow::SetWindowPosition", 5, com_ok},
};
static u32 graph_qi(const Args &a) {
    SELF(Interface)
    u32 id = w32(a[1]), r = 0;
    switch (id) {
        case 0x56A868A9: r = COM_TABLE(new Interface(self->g), builder_methods); break;
        case 0x56A868B1: r = COM_TABLE(new Interface(self->g), control_methods); break;
        case 0x56A868B2: r = COM_TABLE(new Interface(self->g), position_methods); break;
        case 0x56A868B4: r = COM_TABLE(new Interface(self->g), window_methods); break;
        default: LOG("filter graph QueryInterface for unknown interface %08X", id);
    }
    w32(a[2]) = r;
    return r ? 0 : E_NOINTERFACE_;
}
API(DSHOW, CoInitialize, 1) { return 0; }
API(DSHOW, CoUninitialize, 0) { return 0; }
API(DSHOW, CoCreateInstance, 5) {
    if (w32(a[0]) != 0xE436EBB3) { w32(a[4]) = 0; return 0x80040154; }
    w32(a[4]) = COM_TABLE(new Interface(new Graph), builder_methods);
    return 0;
}
