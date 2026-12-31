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
// void control(body): turns the buttons into what the character does. It runs only
// while the player is in charge of them, which tells play from everything else.
static bool dash, in_charge;
static gamepad::Situation doing;
static void control(CPU *c, GuestFn original, u32 held, u32 messages, u32 state, u32 rules) {
    constexpr u32 kGameRun = 0x200, kMessage = 0x1000000, kNoAutoAim = 1;  // in the game's own words for buttons, state and rules
    u32 body = arg(c, 0);
    bool message = w32(messages) & kMessage, add = dash && !message && !(w32(held) & kGameRun);
    if (add) w32(held) |= kGameRun;  // here and not in the pad, where running also means cancel
    // The rule is saved with the game and belongs to the mode chosen there, so it is lifted
    // only while the game's aiming code runs. Nothing else reads it.
    u32 rule = w32(rules) & kNoAutoAim;
    if (gamepad::auto_aim()) w32(rules) &= ~kNoAutoAim;
    original(c);
    bool by_itself = !(w32(rules) & kNoAutoAim) && (w32(state) & 0x840) != 0x840;
    w32(rules) |= rule;
    if (add) w32(held) &= ~kGameRun;
    in_charge = !message;
    bool raised = w8(body + 4) == 1 && w8(body + 5) == 5;
    doing = !raised ? gamepad::kWalking : by_itself ? gamepad::kTargeting : gamepad::kArmed;
}
extern "C" void hook_control_leon(CPU *c, GuestFn original) { control(c, original, 0x992C04, 0x9944D4, 0x99446C, 0x998FC4); }
extern "C" void hook_control_claire(CPU *c, GuestFn original) { control(c, original, 0x992C84, 0x994554, 0x9944EC, 0x999044); }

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
