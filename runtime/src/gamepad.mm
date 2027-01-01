#include "gamepad.h"

#import <GameController/GameController.h>

#include <atomic>

#import "gamepad_controller.h"
#include "guest.h"

namespace gamepad {
void (*on_feedback)(Feedback, float);
void (*on_situation)(Situation);
static int reported = -1;

void report(Situation s) {
    if (s == reported) return;
    reported = s;
    if (on_situation) on_situation(s);
}

static std::atomic<bool> aims;
void set_auto_aim(bool on) { aims = on; }
bool auto_aim() { return aims; }

static std::atomic<bool> is_modern;
void set_modern(bool on) { is_modern = on; }
bool modern() { return is_modern; }
static std::atomic<Stick> touch_stick;
static Stick points;
void point(Stick touch) { touch_stick = touch; }
Stick pointing() { return points; }

static std::atomic<uint32_t> held[kSources], tapped[kSources];
static std::atomic<bool> fresh;
static uint32_t ignored;

void hold(Source s, uint32_t buttons) {
    tapped[s] |= buttons & ~held[s].exchange(buttons);
}
void start_fresh() { fresh = true; }

uint32_t buttons_of(id<GCDevicePhysicalInputState> state) {
    auto on = [&](GCInputButtonName name) { return (bool)state.buttons[name].pressedInput.pressed; };
    uint32_t b = 0;
    if (on(GCInputButtonA) || on(GCInputRightTrigger)) b |= kAction;
    if (on(GCInputButtonB) || on(GCInputButtonX)) b |= kRun;
    if (on(GCInputLeftTrigger) || on(GCInputRightShoulder)) b |= kAim;
    if (on(GCInputButtonY)) b |= kStart;
    if (on(GCInputLeftShoulder)) b |= kMap;
    if (on(GCInputButtonOptions)) b |= kOptions;
    if (id<GCDirectionPadElement> pad = state.dpads[GCInputDirectionPad]) {
        if (pad.up.pressed) b |= kUp;
        if (pad.down.pressed) b |= kDown;
        if (pad.left.pressed) b |= kLeft;
        if (pad.right.pressed) b |= kRight;
    }
    if (id<GCDirectionPadElement> stick = state.dpads[GCInputLeftThumbstick]) b |= directions(stick.xAxis.value, stick.yAxis.value);
    return b;
}

GCController *test_controller;

uint32_t read() {
    uint32_t now = 0, passed = 0;  // held at this moment, and pressed at some point since the last frame
    Stick stick;
    @autoreleasepool {
        static __weak GCController *last;
        if (GCController *c = test_controller ?: GCController.current) {
            GCControllerLiveInput *input = c.input;
            if (c != last) {
                input.inputStateQueueDepth = 20;
                last = c;
            }
            for (id<GCDevicePhysicalInputState> s; (s = [input nextInputState]);) passed |= buttons_of(s);
            id<GCDevicePhysicalInputState> state = [input capture];
            now = buttons_of(state);
            if (id<GCDirectionPadElement> left = state.dpads[GCInputLeftThumbstick]) stick = {left.xAxis.value, left.yAxis.value};
        }
    }
    for (int i = 0; i < kSources; i++) {
        now |= held[i];
        passed |= tapped[i].exchange(0);
    }
    // As in the later remasters, a stick pushed all the way runs. Letting go of it takes a
    // little more than that, so that the character does not stumble at the border.
    static bool runs;
    float push = hypotf(stick.x, stick.y);
    runs = modern() && push > (runs ? 0.75f : 0.85f);
    if (runs) now |= kDash;
    points = push > 0.3f ? stick : touch_stick.load();
    if (!points) points = stick_of(held[kKeyboard]);
    if (now & kDirections) passed &= ~kDirections;  // the way the stick points now is the one that counts
    if (fresh.exchange(false)) {
        ignored = now;
        passed = 0;
    }
    ignored &= now;
    if (ignored & kDirections) points = {};
    return (now | passed) & ~ignored;
}

static struct Reset { Reset() { rt::on_reset([] {
    for (auto &h : held) h = 0;
    for (auto &t : tapped) t = 0;
    touch_stick = points = {};
    fresh = true;
    reported = -1;
}); } } reset_;
}  // namespace gamepad
