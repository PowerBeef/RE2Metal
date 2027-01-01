// Replacements for functions of the original program, bound by address in config/hooks.json.
#include <ctype.h>
#include <iconv.h>

#include "gamepad.h"
#include "guest.h"

using namespace rt;

static u32 arg(CPU *c, int i) { return w32(c->esp + 4 + 4 * (u32)i); }

// cdecl void log(const char *fmt, ...): the shipped game compiled it down to nothing.
extern "C" void hook_log(CPU *c, GuestFn original) {
    // The linker merged every empty function into this one, so make sure it is a log call.
    u32 fmt = arg(c, 0);
    bool is_log = fmt >= c->mod->text_end && fmt < c->mod->image_base + c->mod->image_size && w8(fmt) >= 0x20;
    if (log_level >= 1 && is_log) {
        std::string out;
        int n = 1;
        for (const char *f = str(arg(c, 0)); *f; f++) {
            if (*f != '%') { out += *f; continue; }
            std::string spec = "%";
            for (f++; *f && (strchr("-+ #0.", *f) || isdigit(*f)); f++) spec += *f;
            char b[512] = "";
            if (*f == 's') { u32 p = arg(c, n++); snprintf(b, sizeof b, "%s", p < kHeapEnd ? str(p) : "?"); }
            else if (*f && strchr("diuxXc", *f)) snprintf(b, sizeof b, (spec + *f).c_str(), arg(c, n++));
            else if (*f == 'f') { double d; memcpy(&d, ptr(c->esp + 4 + 4 * (u32)n), 8); n += 2; snprintf(b, sizeof b, (spec + "f").c_str(), d); }
            else if (!*f) break;
            out += b;
        }
        while (!out.empty() && isspace((u8)out.back())) out.pop_back();
        // Messages are Shift-JIS.
        if (iconv_t cv = iconv_open("UTF-8", "SHIFT_JIS"); cv != (iconv_t)-1) {
            char utf[2048], *in = out.data(), *o = utf;
            size_t left = out.size(), room = sizeof utf - 1;
            if (iconv(cv, &in, &left, &o, &room) != (size_t)-1) out.assign(utf, (size_t)(o - utf));
            iconv_close(cv);
        }
        logf(1, "game: %s", out.c_str());
    }
    original(c);
}

// thiscall int text_overlay(this, surface): draws a grid of 8x8 debug characters
// straight into the back buffer. The grid is blank in normal play, and skipping
// it saves reading every frame back from the GPU.
extern "C" void hook_text_overlay(CPU *c, GuestFn original) {
    u32 grid = w32(c->ecx), cells = w32(c->ecx + 4) * w32(c->ecx + 8);
    for (u32 i = 0; grid && i < cells; i++)
        if (u8 ch = w8(grid + i); ch && ch != ' ') return original(c);
    c->eax = 1;
    c->esp += 8;  // return address and one argument
}

// The title menus accept only Start. Let the action button confirm there too,
// as every other menu of the game does. Bits of the "just pressed" word:
constexpr u32 kPadAction = 0x80, kPadStart = 0x800;
static bool in_menu;
static void menu(CPU *c, GuestFn original, u32 pressed) {
    in_menu = true;
    if (w32(pressed) & kPadAction) w32(pressed) |= kPadStart;
    original(c);
}
// What the player feels: getting hurt, and the kick of a gun. Read from the game's
// own numbers, as this version has no rumble of its own.
static void feel(u32 body, u32 items, u32 buttons) {
    static u32 last_body;
    static int health;
    static u8 before[11 * 4];
    int now = (i16)w16(body + 0x156);
    if (gamepad::on_feedback && body == last_body) {
        if (now < health && now != 0 && health - now < 200) gamepad::on_feedback(gamepad::kHurt, std::min(1.f, 0.4f + (health - now) / 60.f));
        if ((buttons & (gamepad::kAim | gamepad::kAction)) == (gamepad::kAim | gamepad::kAction))
            for (int i = 0; i < 11; i++)  // four bytes for each thing carried: what, how many, ...
                if (u32 at = items + 4 * (u32)i; before[4 * i] && w8(at) == before[4 * i] && w8(at + 1) < before[4 * i + 1]) {
                    gamepad::on_feedback(gamepad::kShot, 1);
                    break;
                }
    }
    last_body = body;
    health = now;
    memcpy(before, ptr(items), sizeof before);
}
// The original writes its settings, unlocked extras and records only when it is closed
// from its window. Phones and people end apps in other ways, so have it write them
// every second or so; the file changes only when a value did.
static void keep_settings(u32 write) {
    static int frames;
    if (++frames % 60 == 0 && settings_read()) call(write, {0, 0});
}
// Where each of the two programs keeps what the hooks below need.
struct Places { u32 held, messages, state, rules, room, camera; };
constexpr Places kLeon = {0x992C04, 0x9944D4, 0x99446C, 0x998FC4, 0x992C1C, 0x999118};
constexpr Places kClaire = {0x992C84, 0x994554, 0x9944EC, 0x999044, 0x992C9C, 0x999198};
// The game's own words for buttons, and what the character does (the byte at 5 of its body).
constexpr u32 kGameForward = 0x11, kGameMoves = 0xC3F, kGameRun = 0x200;
enum { kStands, kWalks, kRuns, kStepsBack, kTurns, kRaised, kPushes = 10 };

// Modern controls (gamepad.h). Walking stays the game's own business: it turns the character
// towards where the stick points on the screen and then tells the game "forward".
// Angles are the game's: 4096 to the circle, 0 along the x axis, growing to the right.
static gamepad::Stick wish;
static struct Course {
    bool going;
    int view, camera;      // the way the camera looks that the stick goes by, and the camera on screen
    bool kept;             // the picture has changed since: the old way counts until the stick moves on
    int at_cut;            // where the stick pointed then
    bool raised;           // the weapon came up while walking: that direction is not meant for it
    int at_raise;
    int idle, stuck;       // steps without steering, and steps in which something was in the way
    int x, z, wanted;      // where the last step began, and how far it was meant to lead
} course;
static struct Reset { Reset() { on_reset([] { course = {}; }); } } reset_;
static int difference(int a, int b) { return ((a - b + 2048) & 4095) - 2048; }
static int angle(double right, double up) { return (int)lround(atan2(right, up) * 2048 / M_PI); }
static int camera_view(const Places &at) {
    u32 camera = w32(w32(at.room) + 0x24) + 32 * (u32)w16(at.camera);  // its position is at 4, what it looks at is at 16
    return angle((i32)w32(camera + 12) - (i32)w32(camera + 24), (i32)w32(camera + 16) - (i32)w32(camera + 4));
}
// Returns the buttons to go by. `left` is how far the character still has to turn.
static u32 steer(u32 body, u32 held, const Places &at, int &left) {
    constexpr int kTurn = 384, kNewCourse = 450, kAlongside = 700;  // half a turn takes a fifth of a second
    Course &to = course;
    int doing = w8(body + 5), stick = angle(wish.x, wish.y), camera = w16(at.camera);
    if (!wish || w8(body + 4) != 1) {
        to.going = to.raised = false;
        return held;
    }
    if (doing == kRaised) {
        if (to.going) {
            to.raised = true;
            to.at_raise = stick;
        }
        to.going = false;
        if (to.raised && abs(difference(stick, to.at_raise)) < kNewCourse) return held & ~kGameMoves;
        to.raised = false;
        return held;
    }
    if (doing > kTurns && doing != kPushes) return held;
    if (!to.going || to.idle > 5) to = {.going = true, .view = camera_view(at), .camera = camera};
    to.idle = 0;
    if (camera != to.camera) {
        to.camera = camera;
        if (!to.kept) to.at_cut = stick;
        to.kept = true;
    }
    if (to.kept && abs(difference(stick, to.at_cut)) > kNewCourse) {
        to.kept = false;
        to.view = camera_view(at);
    }
    int turn = difference(to.view + stick, w16(body + 0x76));
    held &= ~kGameMoves;
    if (doing == kPushes) return abs(turn) < kAlongside ? held | kGameForward : held;  // the game lines it up by itself
    int step = std::clamp(turn, -kTurn, kTurn);
    w16(body + 0x76) = (u16)((w16(body + 0x76) + step) & 4095);
    left = turn - step;
    return held | kGameForward;
}

// void control(body): turns the buttons into what the character does. It runs only
// while the player is in charge of them, which tells play from everything else.
static bool dash, in_charge;
static gamepad::Situation doing;
static void control(CPU *c, GuestFn original, const Places &at) {
    constexpr u32 kMessage = 0x1000000, kDemo = 0x2000, kNoAutoAim = 1;
    u32 body = arg(c, 0), held = w32(at.held), now = held;
    bool message = w32(at.messages) & kMessage, runs = dash && !message;
    int left = 0, x = (i32)w32(body + 0x38), z = (i32)w32(body + 0x40);
    bool steers = gamepad::modern() && !message && !(w32(at.state) & kDemo);
    if (steers) {
        now = steer(body, held, at, left);
        // Running never pushes anything, and against a wall it looks silly: walk there.
        course.stuck = course.going && course.wanted > 20 && hypot(x - course.x, z - course.z) < course.wanted * 0.4 ? course.stuck + 1 : 0;
        if (!course.going || course.stuck > 5) runs = false;
    }
    if (runs) now |= kGameRun;  // here and not in the pad, where running also means cancel
    w32(at.held) = now;
    // The rule is saved with the game and belongs to the mode chosen there, so it is lifted
    // only while the game's aiming code runs. Nothing else reads it.
    u32 rule = w32(at.rules) & kNoAutoAim;
    if (gamepad::auto_aim()) w32(at.rules) &= ~kNoAutoAim;
    original(c);
    bool by_itself = !(w32(at.rules) & kNoAutoAim) && (w32(at.state) & 0x840) != 0x840;
    w32(at.rules) |= rule;
    w32(at.held) = held;
    in_charge = !message;
    int does = w8(body + 4) == 1 ? w8(body + 5) : -1;
    if (steers && course.going) {
        int dx = (i32)w32(body + 0x38) - x, dz = (i32)w32(body + 0x40) - z;
        // While it still turns, it gets ahead only as far as it faces the right way already.
        double share = std::max(0.0, cos(left * M_PI / 2048));
        if (left && (does == kWalks || does == kRuns)) {
            dx = (int)(dx * share);
            dz = (int)(dz * share);
            w32(body + 0x38) = (u32)(x + dx);
            w32(body + 0x40) = (u32)(z + dz);
        }
        course.x = x;
        course.z = z;
        course.wanted = (int)hypot(dx, dz);
    }
    doing = does != kRaised ? gamepad::kWalking : by_itself ? gamepad::kTargeting : gamepad::kArmed;
}
extern "C" void hook_control_leon(CPU *c, GuestFn original) { control(c, original, kLeon); }
extern "C" void hook_control_claire(CPU *c, GuestFn original) { control(c, original, kClaire); }

static void tell_situation(u32 body) {
    static int frames;  // without control; a few are normal, for example when a room changes
    bool held_fast = w8(body + 4) >= 2;  // grabbed, falling, dying: still the same scene
    if (in_menu) gamepad::report(gamepad::kMenus);
    else if (in_charge) frames = 0, gamepad::report(doing);
    else if (!held_fast && ++frames > 8) gamepad::report(gamepad::kMenus);
    in_charge = in_menu = false;
}
// int read_pad(): the gamepad buttons held, asked for once a frame. The original
// fills it from the keyboard and a 1999 joystick.
static void pad(CPU *c, GuestFn original, u32 body, u32 items, u32 second, u32 write_settings) {
    keep_settings(write_settings);
    tell_situation(body);
    original(c);
    u32 buttons = gamepad::read();
    wish = gamepad::pointing();
    if (!wish) wish = gamepad::stick_of(c->eax);  // the keys of the game's own configuration
    course.idle++;
    dash = buttons & gamepad::kDash;
    buttons &= 0xFFFF;
    c->eax |= buttons;
    w32(second) |= buttons & gamepad::kDirections;  // moves through the key configuration
    feel(body, items, c->eax);
}
extern "C" void hook_pad_leon(CPU *c, GuestFn original) { pad(c, original, 0x9944F0, 0x999334, 0x9A75B0, 0x4E0130); }
extern "C" void hook_pad_claire(CPU *c, GuestFn original) { pad(c, original, 0x994570, 0x9993B4, 0x9A7630, 0x4E0390); }

// int joystick_pressed(): asked by the key configuration only, which leaves by "any
// key" on its line EXIT. Without this, a player without a keyboard is stuck there.
static void joystick_pressed(CPU *c, GuestFn original, u32 line, u32 pressed) {
    original(c);
    if (w32(line) == 10 && w32(pressed) & (gamepad::kAction | gamepad::kRun | gamepad::kStart)) c->eax |= 0x100;
}
extern "C" void hook_joystick_leon(CPU *c, GuestFn original) { joystick_pressed(c, original, 0x67C3F0, 0x992BF8); }
extern "C" void hook_joystick_claire(CPU *c, GuestFn original) { joystick_pressed(c, original, 0x67C460, 0x992C78); }

extern "C" void hook_menu_leon(CPU *c, GuestFn original) { menu(c, original, 0x992BF8); }
extern "C" void hook_menu_claire(CPU *c, GuestFn original) { menu(c, original, 0x992C78); }
