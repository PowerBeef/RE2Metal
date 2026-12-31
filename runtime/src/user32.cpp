// USER32, IMM32 and the timing/joystick half of WINMM.
#include <ctype.h>

#include "guest.h"
#include "platform.h"

using namespace rt;

static u32 wnd_proc, window_long[2];
constexpr u32 kWindow = 0x1001;

static struct Reset { Reset() { on_reset([] { wnd_proc = 0; window_long[0] = window_long[1] = 0; }); } } reset_;

static u32 send(u32 msg, u32 w, u32 l) { return wnd_proc ? call(wnd_proc, {kWindow, msg, w, l}) : 0; }

// ---------------------------------------------------------------- windows
API(USER32, RegisterClassA, 1) { wnd_proc = w32(a[0] + 4); return 0xC001; }
API(USER32, CreateWindowExA, 12) {
    // CREATESTRUCT, in case the handler looks at it.
    u32 cs = alloc(48);
    for (int i = 0; i < 12; i++) w32(cs + 4 * (u32)i) = a[11 - i];
    if ((i32)send(1, 0, cs) == -1) return 0;
    return kWindow;
}
API(USER32, ShowWindow, 2) {
    send(0x1C, 1, 0);        // WM_ACTIVATEAPP
    send(0x06, 1, 0);        // WM_ACTIVATE
    send(0x07, 0, 0);        // WM_SETFOCUS
    send(0x05, 0, 480u << 16 | 640);  // WM_SIZE
    return 0;
}
API(USER32, UpdateWindow, 1) { return 1; }
API(USER32, DestroyWindow, 1) { send(2, 0, 0); return 1; }
API(USER32, DefWindowProcA, 4) {
    if (a[1] == 0x10) send(2, 0, 0);  // WM_CLOSE destroys the window
    if (a[1] == 0x14) return 1;
    return 0;
}
API(USER32, PostQuitMessage, 1) { plat::post({0x12, a[0], 0}); return 0; }
API(USER32, GetWindowLongA, 2) { return a[1] == 0xFFFFFFF0 ? window_long[0] : a[1] == 0xFFFFFFEC ? window_long[1] : 0; }
API(USER32, SetWindowLongA, 3) {
    u32 &v = window_long[a[1] == 0xFFFFFFF0 ? 0 : 1], old = v;
    v = a[2];
    return old;
}
API(USER32, SetWindowPos, 7) { return 1; }
API(USER32, SetWindowTextA, 2) { return 1; }
API(USER32, AdjustWindowRectEx, 4) { return 1; }
API(USER32, ClientToScreen, 2) { return 1; }  // the window sits at the origin
API(USER32, InvalidateRect, 3) { return 1; }
API(USER32, GetMenu, 1) { return 0; }
API(USER32, GetDC, 1) { return 0x2001; }
API(USER32, ReleaseDC, 2) { return 1; }
API(USER32, LoadIconA, 2) { return 1; }
API(USER32, LoadCursorA, 2) { return 1; }
API(USER32, ShowCursor, 1) { return a[0] ? 0 : 0xFFFFFFFF; }
API(USER32, SystemParametersInfoA, 4) { if (a[0] == 0x10 && a[2]) w32(a[2]) = 0; return 1; }
API(USER32, GetSystemMetrics, 1) { return a[0] == 0 ? 640 : a[0] == 1 ? 480 : 0; }
API(USER32, SetRect, 5) { for (u32 i = 0; i < 4; i++) w32(a[0] + 4 * i) = a[(int)i + 1]; return 1; }
API(USER32, MessageBoxA, 4) { ERR("message box: %s: %s", str(a[2]), str(a[1])); return (a[3] & 0xF) >= 3 ? 6 : 1; }
API(USER32, DialogBoxParamA, 5) { LOG("dialog %u suppressed", a[1]); return 1; }
API(USER32, EndDialog, 2) { return 1; }
API(USER32, SetDlgItemTextA, 3) { return 1; }
API(IMM32, ImmAssociateContext, 2) { return 0; }

// ---------------------------------------------------------------- messages
static void put_message(u32 at, const plat::Message &m) {
    u32 v[7] = {kWindow, m.msg, m.wparam, m.lparam, plat::milliseconds(), 0, 0};
    memcpy(ptr(at), v, sizeof v);
}
API(USER32, PeekMessageA, 5) {
    plat::Message m;
    if (!plat::next(m, a[4] & 1)) { plat::idle(); return 0; }
    put_message(a[0], m);
    return 1;
}
API(USER32, GetMessageA, 4) {
    plat::Message m;
    while (!plat::next(m, true)) plat::idle();
    put_message(a[0], m);
    return m.msg != 0x12;
}
API(USER32, TranslateMessage, 1) {
    u32 msg = w32(a[0] + 4), vk = w32(a[0] + 8);
    if (msg == 0x100 && ((vk >= 0x30 && vk <= 0x5A) || vk == 8 || vk == 13 || vk == 27 || vk == 32))
        plat::post({0x102, vk >= 'A' && vk <= 'Z' && !plat::key(0x10) ? vk + 32 : vk, w32(a[0] + 12)});
    return 1;
}
API(USER32, DispatchMessageA, 1) { u32 p = a[0]; return send(w32(p + 4), w32(p + 8), w32(p + 12)); }

// ---------------------------------------------------------------- input
API(USER32, GetAsyncKeyState, 1) { return plat::key((u8)a[0]) ? 0xFFFF8001 : 0; }
// The game's key configuration recognises a press by the toggle bit.
API(USER32, GetKeyboardState, 1) { for (u32 i = 0; i < 256; i++) w8(a[0] + i) = (plat::key((u8)i) ? 0x80 : 0) | plat::toggled((u8)i); return 1; }
API(WINMM, timeGetTime, 0) { return plat::milliseconds(); }
// No joystick: controllers reach the game through gamepad.h instead.
API(WINMM, joyGetNumDevs, 0) { return 0; }
API(WINMM, joyGetPosEx, 2) { return 167; }  // JOYERR_UNPLUGGED
API(WINMM, joyGetDevCapsA, 3) { return 167; }

// ---------------------------------------------------------------- wsprintf
static u32 format(const Args &a) {
    std::string out;
    int n = 2;
    for (const char *f = str(a[1]); *f; f++) {
        if (*f != '%') { out += *f; continue; }
        std::string spec = "%";
        for (f++; *f && (strchr("-+ #0.", *f) || isdigit(*f)); f++) spec += *f;
        while (*f == 'l' || *f == 'h') f++;
        char b[512] = "";
        switch (*f) {
            case 's': snprintf(b, sizeof b, (spec + "s").c_str(), str(a[n++])); break;
            case 'c': snprintf(b, sizeof b, "%c", (int)a[n++]); break;
            case 'd': case 'i': snprintf(b, sizeof b, (spec + "d").c_str(), (int)a[n++]); break;
            case 'u': case 'x': case 'X': snprintf(b, sizeof b, (spec + *f).c_str(), a[n++]); break;
            case '%': strcpy(b, "%"); break;
            case 0: f--; break;
            default: LOG_ONCE("wsprintf: unhandled %%%c", *f); n++;
        }
        out += b;
    }
    strcpy((char *)ptr(a[0]), out.c_str());
    return (u32)out.size();
}
static RegisterApi reg_wsprintf("USER32", "wsprintfA", -1, format);
