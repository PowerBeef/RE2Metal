// Command-line harness: runs the recompiled game off screen with scripted input.
//   re2cli <data dir> <leon|claire> [seconds] [script]
// The script is a comma-separated list of <seconds>:<action>:
//   3:RETURN          press and release a key (names below, or a hex key code)
//   3:RETURN+ 5:RETURN-   hold it from 3 s to 5 s
//   3:PAD.ACTION          the same with a gamepad button (kPad below)
//   10:shot=/tmp/a.png    save the frame shown at that time
// Environment: RE2_LOG (0-3), RE2_SAVES, RE2_MUTE, RE2_SIZE (e.g. 1280x960), RE2_NEAREST,
// RE2_FILM, RE2_SPEED (clock factor, e.g. 4), RE2_WATCH,
// RE2_RECORD (sound file, with RE2_MUTE), RE2_CONTROL.
#import <Foundation/Foundation.h>

#include <functional>
#include <map>
#include <sstream>
#include <thread>

#include "audio.h"
#import "gamepad_controller.h"
#include "guest.h"
#include "platform.h"
#include "renderer.h"

extern "C" const Module leon_module, claire_module;

static const std::map<std::string, int> kKeys = {
    {"RETURN", 0x0D}, {"ESC", 0x1B}, {"SPACE", 0x20}, {"SHIFT", 0x10}, {"CTRL", 0x11}, {"TAB", 0x09},
    {"LEFT", 0x25}, {"UP", 0x26}, {"RIGHT", 0x27}, {"DOWN", 0x28}, {"F1", 0x70}, {"F9", 0x78}, {"F12", 0x7B},
};
static const std::map<std::string, uint32_t> kPad = {
    {"UP", gamepad::kUp}, {"DOWN", gamepad::kDown}, {"LEFT", gamepad::kLeft}, {"RIGHT", gamepad::kRight}, {"ACTION", gamepad::kAction},
    {"RUN", gamepad::kRun}, {"AIM", gamepad::kAim}, {"MAP", gamepad::kMap}, {"START", gamepad::kStart}, {"OPTIONS", gamepad::kOptions},
    {"TARGET", gamepad::kTarget}, {"DASH", gamepad::kDash},
};
// Codes above 255 are gamepad buttons.
static void key(int code, bool down) {
    if (code < 256) return plat::set_key((uint8_t)code, down);
    static uint32_t held;
    uint32_t button = (uint32_t)code >> 8;
    gamepad::hold(gamepad::kTest, held = down ? held | button : held & ~button);
}
// A controller made of plain dictionaries, for testing the way from its elements to
// the game without one in hand. RE2_FAKE_PAD=1 connects it; words like CON.a+ or
// CON.stick=0.0,1.0 then move it.
@interface FakeInput : NSObject
@property(atomic, copy) NSDictionary *buttons, *dpads;
@property(atomic) NSInteger inputStateQueueDepth;
@property(atomic, strong) NSMutableArray *queued;
@end
@implementation FakeInput
- (id)capture { FakeInput *s = [FakeInput new]; s.buttons = self.buttons; s.dpads = self.dpads; return s; }
- (id)nextInputState {
    @synchronized(self) {
        id s = self.queued.firstObject;
        if (s) [self.queued removeObjectAtIndex:0];
        return s;
    }
}
- (void)setButtons:(NSDictionary *)b dpads:(NSDictionary *)d {
    @synchronized(self) {
        self.buttons = b; self.dpads = d;
        [self.queued addObject:[self capture]];
        while (self.queued.count > (NSUInteger)self.inputStateQueueDepth) [self.queued removeObjectAtIndex:0];
    }
}
@end
@interface FakeController : NSObject
@property(strong) FakeInput *input;
@end
@implementation FakeController
@end
@interface FakePress : NSObject
@property(getter=isPressed) BOOL pressed;
@property float value;
@property(strong) FakePress *pressedInput, *up, *down, *left, *right, *xAxis, *yAxis;
@end
@implementation FakePress
@end
static FakePress *press(bool on) { FakePress *p = [FakePress new]; p.pressed = on; p.pressedInput = [FakePress new]; p.pressedInput.pressed = on; return p; }
static FakeController *fake;
static void fake_word(const std::string &w) {
    static std::map<std::string, bool> on;
    static float x, y;
    static NSDictionary<NSString *, NSString *> *names = @{
        @"a": GCInputButtonA, @"b": GCInputButtonB, @"x": GCInputButtonX, @"y": GCInputButtonY, @"lb": GCInputLeftShoulder, @"rb": GCInputRightShoulder,
        @"lt": GCInputLeftTrigger, @"rt": GCInputRightTrigger, @"options": GCInputButtonOptions, @"menu": GCInputButtonMenu};
    if (w.rfind("stick=", 0) == 0) sscanf(w.c_str() + 6, "%f,%f", &x, &y);
    else on[w.substr(0, w.size() - 1)] = w.back() == '+';
    NSMutableDictionary *buttons = [NSMutableDictionary new];
    for (NSString *n in names) buttons[names[n]] = press(on[n.UTF8String]);
    FakePress *pad = [FakePress new], *stick = [FakePress new];
    pad.up = press(on["up"]); pad.down = press(on["down"]); pad.left = press(on["left"]); pad.right = press(on["right"]);
    stick.xAxis = [FakePress new]; stick.yAxis = [FakePress new];
    stick.xAxis.value = x; stick.yAxis.value = y;
    [fake.input setButtons:buttons dpads:@{GCInputDirectionPad: pad, GCInputLeftThumbstick: stick}];
}
// Timed actions, in game seconds. A dedicated thread runs them: dispatch_after
// may delay far-off timers by 10%, which merges a key press with its release.
static double speed = 1;
static std::multimap<double, std::function<void()>> timeline;
static void at(double t, std::function<void()> f) { timeline.emplace(t, std::move(f)); }
static void run_timeline() {
    uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (auto &[t, action] : timeline) {
        double wait = t / speed - (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e9;
        if (wait > 0) usleep((useconds_t)(wait * 1e6));
        action();
    }
}

static int key_code(const std::string &name) {
    if (name.rfind("PAD.", 0) == 0) return (int)(kPad.at(name.substr(4)) << 8);
    auto it = kKeys.find(name);
    return it != kKeys.end() ? it->second : name.size() == 1 ? toupper(name[0]) : (int)strtol(name.c_str(), nullptr, 16);
}
// Interactive mode, RE2_CONTROL=<file>: each line appended to the file is a list
// of words, after which the clock stops until the next line. A number waits that
// many game seconds, KEY taps, KEY+ and KEY- hold and release, shot=<png> saves
// the picture, dump=<file> the program's memory from 400000, <hex>=<hex> writes a byte of guest memory,
// AUTOAIM+ and AUTOAIM- switch what touch switches, MODERN+ and MODERN- the modern controls, TOUCH=x,y
// points the stick drawn for touch (y up), end quits.
static void run_control(const std::string &path) {
    auto wait = [](double t) { for (uint32_t end = plat::milliseconds() + (uint32_t)(t * 1000); (int32_t)(end - plat::milliseconds()) > 0;) usleep(500); };
    std::streamoff at_byte = 0;
    for (int line_number = 1;;) {
        FILE *f = fopen(path.c_str(), "r");
        char line[4096] = "";
        if (f) { fseek(f, at_byte, SEEK_SET); if (!fgets(line, sizeof line, f) || !strchr(line, '\n')) line[0] = 0; at_byte += (std::streamoff)strlen(line); fclose(f); }
        if (!line[0]) { usleep(20000); continue; }
        plat::set_speed(speed);
        std::stringstream words(line);
        for (std::string w; words >> w;) {
            size_t eq = w.find('=');
            if (w.rfind("CON.", 0) == 0) { fake_word(w.substr(4)); continue; }
            if (w == "AUTOAIM+" || w == "AUTOAIM-") { gamepad::set_auto_aim(w.back() == '+'); continue; }
            if (w == "MODERN+" || w == "MODERN-") { gamepad::set_modern(w.back() == '+'); continue; }
            if (gamepad::Stick to; sscanf(w.c_str(), "TOUCH=%f,%f", &to.x, &to.y) == 2) { gamepad::point(to); continue; }
            if (w == "end") _exit(0);
            if (w.rfind("shot=", 0) == 0) {
                std::string png = w.substr(5);
                unlink(png.c_str());
                renderer::screenshot(png);
                for (int i = 0; i < 2000 && access(png.c_str(), R_OK); i++) usleep(1000);
            } else if (w.rfind("dump=", 0) == 0) {
                if (FILE *out = fopen(w.c_str() + 5, "wb")) { fwrite(rt::mem + 0x400000, 1, 0x700000, out); fclose(out); }
            } else if (eq != std::string::npos) rt::mem[strtoul(w.c_str(), nullptr, 16)] = (uint8_t)strtoul(w.c_str() + eq + 1, nullptr, 16);
            else if (isdigit(w[0]) || w[0] == '.') wait(atof(w.c_str()));
            else if (w.back() == '+') key(key_code(w.substr(0, w.size() - 1)), true);
            else if (w.back() == '-') key(key_code(w.substr(0, w.size() - 1)), false);
            else { key(key_code(w), true); wait(0.12); key(key_code(w), false); wait(0.12); }
        }
        plat::set_speed(0);
        fprintf(stderr, "[control] line %d done\n", line_number++);
    }
}

int main(int argc, char **argv) {
    if (argc < 3) { fprintf(stderr, "usage: re2cli <data dir> <leon|claire> [seconds] [script]\n"); return 2; }
    rt::config.data_dir = argv[1];
    rt::config.save_dir = getenv("RE2_SAVES") ? getenv("RE2_SAVES") : NSTemporaryDirectory().UTF8String + std::string("re2saves");
    if (const char *l = getenv("RE2_LOG")) rt::log_level = atoi(l);
    [NSFileManager.defaultManager createDirectoryAtPath:@(rt::config.save_dir.c_str()) withIntermediateDirectories:YES attributes:nil error:nil];
    bool leon = !strcmp(argv[2], "leon");
    double limit = argc > 3 ? atof(argv[3]) : 20;

    if (const char *s = getenv("RE2_SPEED")) plat::set_speed(speed = std::max(0.1, atof(s)));
    gamepad::on_situation = [](gamepad::Situation s) {
        fprintf(stderr, "[situation] %s\n", s == gamepad::kTargeting ? "targeting" : s == gamepad::kArmed ? "armed" : s == gamepad::kWalking ? "walking" : "menus");
    };
    // RE2_WATCH=<hex address>[,...] prints 32-bit guest values whenever they change.
    if (const char *list = getenv("RE2_WATCH")) {
        std::vector<uint32_t> where;
        std::stringstream in(list);
        for (std::string item; std::getline(in, item, ',');) where.push_back((uint32_t)strtoul(item.c_str(), nullptr, 16));
        std::thread([where] {
            std::vector<uint32_t> last(where.size());
            uint32_t start = plat::milliseconds();
            for (;; usleep(1000)) {
                if (!rt::mem) continue;
                for (size_t i = 0; i < where.size(); i++) {
                    uint32_t v = *(uint32_t *)(rt::mem + where[i]);
                    if (v != last[i]) fprintf(stderr, "[watch] %7.2f %06X: %08X -> %08X\n", (plat::milliseconds() - start) / 1000.0, where[i], last[i], v);
                    last[i] = v;
                }
            }
        }).detach();
    }
    if (getenv("RE2_FAKE_PAD")) {
        fake = [FakeController new];
        fake.input = [FakeInput new];
        fake.input.queued = [NSMutableArray new];
        gamepad::test_controller = (GCController *)fake;
    }
    gamepad::on_feedback = [](gamepad::Feedback what, float strength) { fprintf(stderr, "[feel] %s %.2f\n", what == gamepad::kShot ? "shot" : "hurt", strength); };
    if (getenv("RE2_MUTE")) audio::use_silent_output(getenv("RE2_RECORD"));
    int w = 1280, h = 960;
    if (const char *s = getenv("RE2_SIZE")) sscanf(s, "%dx%d", &w, &h);
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    NSURL *here = [NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments[0]].URLByDeletingLastPathComponent;
    NSError *error;
    id<MTLLibrary> library = [device newLibraryWithURL:[here URLByAppendingPathComponent:@"game.metallib"] error:&error];
    if (!library) fprintf(stderr, "shaders: %s\n", error.localizedDescription.UTF8String);
    if (!renderer::init(nil, library, CGSizeMake(w, h))) return 1;
    renderer::Options o;
    o.smooth = !getenv("RE2_NEAREST");
    renderer::set_options(o);

    // RE2_FILM=<seconds>:<prefix> saves a numbered frame at that interval.
    if (const char *f = getenv("RE2_FILM")) {
        double every = atof(f);
        std::string prefix = strchr(f, ':') ? strchr(f, ':') + 1 : "frame";
        for (int i = 1; i * every < limit; i++) {
            char name[32];
            snprintf(name, sizeof name, "%03d.png", i);
            std::string path = prefix + name;
            at(i * every, [=] { renderer::screenshot(path); });
        }
    }
    if (argc > 4) {
        std::stringstream script(argv[4]);
        for (std::string item; std::getline(script, item, ',');) {
            size_t colon = item.find(':');
            if (colon == std::string::npos) { fprintf(stderr, "bad script item %s\n", item.c_str()); return 2; }
            double t = atof(item.c_str());
            std::string what = item.substr(colon + 1);
            if (what.rfind("shot=", 0) == 0) { at(t, [=] { renderer::screenshot(what.substr(5)); }); continue; }
            char mode = what.back();
            if (mode == '+' || mode == '-') what.pop_back();
            int vk = key_code(what);
            if (mode != '-') at(t, [=] { key(vk, true); });
            if (mode != '+') at(mode == '-' ? t : t + 0.12, [=] { key(vk, false); });
        }
    }
    std::string exe = rt::config.data_dir + (leon ? "/LeonU.exe" : "/ClaireU.exe");
    std::thread([=] { int r = rt::run(leon ? &leon_module : &claire_module, exe); fprintf(stderr, "game ended with code %d\n", r); exit(r); }).detach();
    at(limit, [] {
        fprintf(stderr, "%.1f frames per second\n", renderer::frame_rate());
        rt::dump_state("time limit reached");
        _exit(0);
    });
    std::thread(run_timeline).detach();
    if (const char *file = getenv("RE2_CONTROL")) std::thread(run_control, std::string(file)).detach();
    dispatch_main();
}
