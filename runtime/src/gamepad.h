// The player's input, as the game's own gamepad word.
//
// Once a frame the game asks which gamepad buttons are held. Controllers are read
// at that very moment, on the game's thread, so nothing waits for the user
// interface. Touch, mouse and the app's own keys leave their buttons here for the
// same question. The game's original keys do not come this way: they go through its
// key configuration (platform.h).
#pragma once
#include <math.h>
#include <stdint.h>

namespace gamepad {
enum : uint32_t {
    kTarget = 0x0004,                                               // turns to the next enemy, see kTargeting
    kAim = 0x0008, kMap = 0x0010, kRun = 0x0040, kAction = 0x0080,  // run also cancels, action confirms and fires
    kOptions = 0x0100, kStart = 0x0800,                             // start opens the inventory
    kUp = 0x1000, kRight = 0x2000, kDown = 0x4000, kLeft = 0x8000,
    kDirections = 0xF000,
    kDash = 0x10000,  // not a button of the game: runs, as kRun does, but never cancels anything
};
enum Source { kTouch, kKeyboard, kMouse, kTest, kSources };

// Any thread: what a device without a GCController is holding down.
void hold(Source source, uint32_t buttons);
// Any thread: ignores whatever is held now until it is let go, so that the press
// that started or resumed the game is not also the first press in the game.
void start_fresh();
// Game thread, once a frame.
uint32_t read();

// Eight directions from a stick; `y` points up. The system has already taken care
// of the dead zone, `reach` is how far the stick must go to count as a direction.
inline uint32_t directions(float x, float y, float reach = 0.4f) {
    if (x * x + y * y < reach * reach) return 0;
    static const uint32_t around[8] = {kRight, kRight | kUp, kUp, kUp | kLeft, kLeft, kLeft | kDown, kDown, kDown | kRight};
    return around[((int)lroundf(atan2f(y, x) / (float)M_PI_4) + 8) % 8];
}

// Any thread: whether the game aims by itself in its Original Mode as well, as it always
// does in Arrange Mode. Meant for touch; may change at any time during play.
void set_auto_aim(bool on);
bool auto_aim();

// Modern controls: the stick points where the character should go on the screen, instead of
// turning it to the left and right. So do the keyboard's direction keys. The control pad and
// everything done with the weapon raised stay as in the original. Any thread, at any time.
void set_modern(bool on);
bool modern();
struct Stick { float x = 0, y = 0; explicit operator bool() const { return x || y; } };  // `y` points up; zero at rest
// Any thread: where the stick drawn for touch points. Its directions go to hold() as well.
void point(Stick touch);
// Game thread, after read(): where the player points at the moment.
Stick pointing();
inline Stick stick_of(uint32_t directions) {
    return {(float)(!!(directions & kRight) - !!(directions & kLeft)), (float)(!!(directions & kUp) - !!(directions & kDown))};
}

// What the player should feel. `strength` is 0...1. Called on the game thread.
enum Feedback { kShot, kHurt };
extern void (*on_feedback)(Feedback what, float strength);

// What the buttons mean at the moment. Called on the game thread when it changes.
// kMenus is everything in which the player does not move the character: titles,
// inventory, map, messages, doors, movies. kArmed is with the weapon raised, kTargeting
// the same when the game aims by itself (see set_auto_aim), so there is a target to change.
enum Situation { kMenus, kWalking, kArmed, kTargeting };
extern void (*on_situation)(Situation);
void report(Situation);
}  // namespace gamepad
