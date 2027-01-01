#import "RE2Runtime.h"

#include "audio.h"
#import "gamepad_controller.h"
#include "guest.h"
#include "platform.h"
#import "renderer.h"

extern "C" const Module leon_module, claire_module;

template <class A, class B> constexpr bool same(A a, B b) { return (uint32_t)a == (uint32_t)b; }
static_assert(same(RE2PadAim, gamepad::kAim) && same(RE2PadMap, gamepad::kMap) && same(RE2PadRun, gamepad::kRun) && same(RE2PadAction, gamepad::kAction));
static_assert(same(RE2PadOptions, gamepad::kOptions) && same(RE2PadInventory, gamepad::kStart));
static_assert(same(RE2PadUp, gamepad::kUp) && same(RE2PadRight, gamepad::kRight) && same(RE2PadDown, gamepad::kDown) && same(RE2PadLeft, gamepad::kLeft));
static_assert(same(RE2SourceTouch, gamepad::kTouch) && same(RE2SourceKeyboard, gamepad::kKeyboard) && same(RE2SourceMouse, gamepad::kMouse));
static_assert(same(RE2FeedbackShot, gamepad::kShot) && same(RE2FeedbackHurt, gamepad::kHurt));

static void (^feedback)(RE2Feedback, float);
static void (^situation)(RE2Situation);

@implementation RE2Runtime

+ (BOOL)prepareWithLayer:(CAMetalLayer *)layer {
#if TARGET_OS_SIMULATOR
    return YES;
#else
    layer.device = MTLCreateSystemDefaultDevice();
    id<MTLLibrary> library = [layer.device newDefaultLibrary];
    return renderer::init(layer, library, CGSizeMake(640, 480));
#endif
}

+ (void)run:(RE2Game)game data:(NSURL *)data saves:(NSURL *)saves ended:(void (^)(int))ended {
    rt::config.data_dir = data.fileSystemRepresentation;
    rt::config.save_dir = saves.fileSystemRepresentation;
    [NSFileManager.defaultManager createDirectoryAtURL:saves withIntermediateDirectories:YES attributes:nil error:nil];
    bool leon = game == RE2GameLeon;
    std::string exe = rt::config.data_dir + (leon ? "/LeonU.exe" : "/ClaireU.exe");
    NSThread *thread = [[NSThread alloc] initWithBlock:^{
        int code = rt::run(leon ? &leon_module : &claire_module, exe);
        dispatch_async(dispatch_get_main_queue(), ^{ ended(code); });
    }];
    thread.name = leon ? @"Leon" : @"Claire";
    thread.stackSize = 8 << 20;
    thread.qualityOfService = NSQualityOfServiceUserInteractive;
    [thread start];
}

+ (void)quit { plat::set_paused(false); plat::request_quit(); }
+ (void)setPaused:(BOOL)paused {
    if (!paused) gamepad::start_fresh();
    plat::set_paused(paused);
    audio::set_paused(paused);
}
+ (void)setSuspended:(BOOL)suspended { renderer::set_suspended(suspended); }
+ (void)hold:(RE2Pad)buttons from:(RE2Source)source { gamepad::hold((gamepad::Source)source, buttons); }
+ (RE2Pad)buttonsOf:(id<GCDevicePhysicalInputState>)state { return (RE2Pad)gamepad::buttons_of(state); }
+ (RE2Pad)directionsAtX:(float)x y:(float)y { return (RE2Pad)gamepad::directions(x, y); }
#if TARGET_OS_OSX
+ (void)setKey:(uint8_t)code down:(BOOL)down { plat::set_key(code, down); }
#endif
+ (void)setFeedback:(void (^)(RE2Feedback, float))block {
    feedback = block;
    gamepad::on_feedback = [](gamepad::Feedback what, float strength) {
        dispatch_async(dispatch_get_main_queue(), ^{ feedback((RE2Feedback)what, strength); });
    };
}
+ (void)setAutoAim:(BOOL)on { gamepad::set_auto_aim(on); }
+ (void)setModernControls:(BOOL)on { gamepad::set_modern(on); }
+ (void)pointAtX:(float)x y:(float)y { gamepad::point({x, y}); }
+ (void)setSituation:(void (^)(RE2Situation))block {
    situation = block;
    gamepad::on_situation = [](gamepad::Situation now) {
        dispatch_async(dispatch_get_main_queue(), ^{ situation((RE2Situation)now); });
    };
}
+ (void)apply:(RE2Options)o {
    renderer::set_options({.scale = o.scale, .smooth = (bool)o.smooth, .stretch = (bool)o.stretch, .brightness = o.brightness});
    audio::set_volume(o.volume);
}
+ (void)resizeTo:(CGSize)pixels { renderer::resize(pixels.width, pixels.height); }
+ (void)saveScreenshotTo:(NSURL *)file { renderer::screenshot(file.fileSystemRepresentation); }
+ (double)frameRate { return renderer::frame_rate(); }

@end
