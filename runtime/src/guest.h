// Runtime core: guest memory, calls between host and guest, and API registration.
#pragma once
#include <functional>
#include <string>
#include <vector>

#include "recomp.h"

namespace rt {

// Guest address space. The executable is linked at 0x400000 and never moves.
constexpr u32 kTib = 0x10000, kStackBase = 0x100000, kStackTop = 0x3F0000;
constexpr u32 kHeapBase = 0x01000000, kHeapEnd = 0x10000000;
constexpr u32 kApiBase = 0xF0000000;  // addresses at and above this are runtime functions

extern CPU cpu;
extern u8 *mem;

inline u8 *ptr(u32 a) { return mem + a; }
template <class T> inline T *ptr(u32 a) { return a ? reinterpret_cast<T *>(mem + a) : nullptr; }
inline u32a &w32(u32 a) { return *reinterpret_cast<u32a *>(mem + a); }
inline u16a &w16(u32 a) { return *reinterpret_cast<u16a *>(mem + a); }
inline u8 &w8(u32 a) { return mem[a]; }
inline const char *str(u32 a) { return a ? reinterpret_cast<const char *>(mem + a) : ""; }
inline float f32(u32 bits) { float f; memcpy(&f, &bits, 4); return f; }

// Arguments of a stdcall/cdecl API call, read from the guest stack.
struct Args {
    u32 esp;  // points at the return address
    u32 operator[](int i) const { return w32(esp + 4 + 4 * (u32)i); }
};
using ApiFn = u32 (*)(const Args &);
struct Api { const char *dll, *name; int nargs; ApiFn fn; };  // nargs < 0: cdecl, caller pops

struct RegisterApi { RegisterApi(const char *dll, const char *name, int nargs, ApiFn fn); };
#define API_CAT2(a, b) a##b
#define API_CAT(a, b) API_CAT2(a, b)
#define API(dll, name, nargs) \
    static u32 dll##_##name(const rt::Args &a); \
    static rt::RegisterApi API_CAT(reg_, __COUNTER__)(#dll, #name, nargs, dll##_##name); \
    static u32 dll##_##name([[maybe_unused]] const rt::Args &a)

// Guest address of a runtime function; creates one on first use.
u32 api_address(const Api &api);
u32 import_address(const std::string &dll, const std::string &name);

// Calls guest code (window procedures, enumeration callbacks) from the host.
u32 call(u32 fn, std::initializer_list<u32> args);

// Heap shared by HeapAlloc, GlobalAlloc, VirtualAlloc and the COM objects.
u32 alloc(u32 size, bool zero = true, u32 align = 16);
void free(u32 p);
u32 alloc_size(u32 p);

// ---------------------------------------------------------------- COM
struct Method { const char *name; int nargs; ApiFn fn; };
struct Object {
    u32 guest = 0;
    int refs = 1;
    virtual ~Object() = default;
    virtual const char *kind() const = 0;
};
// Gives `o` a guest-visible interface pointer that uses the given method table.
u32 expose(Object *o, const Method *methods, int count);
Object *object(u32 guest);
template <class T> T *as(u32 guest) { return dynamic_cast<T *>(object(guest)); }
u32 release(Object *o);
#define COM_TABLE(o, table) rt::expose(o, table, (int)(sizeof(table) / sizeof(table[0])))

// ---------------------------------------------------------------- lifecycle
struct Config {
    std::string data_dir;  // the converted game: LeonU.exe, common/, pl0/, ...
    std::string save_dir;  // writable
};
extern Config config;
// Runs one of the two programs to completion on the calling thread.
int run(const Module *module, const std::string &exe_path);
[[noreturn]] void exit_guest(int code);
void on_reset(std::function<void()> fn);  // runs before each program starts
bool settings_read();  // whether the running program has read all its settings

// ---------------------------------------------------------------- diagnostics
extern int log_level;  // 0 errors, 1 info, 2 API calls
void logf(int level, const char *fmt, ...) __attribute__((format(printf, 2, 3)));
void dump_state(const char *why);
std::string stack_trace(int max);
}  // namespace rt

#define LOG(...) rt::logf(1, __VA_ARGS__)
#define ERR(...) rt::logf(0, __VA_ARGS__)
#define LOG_ONCE(...) do { static bool once_; if (!once_) { once_ = true; rt::logf(0, __VA_ARGS__); } } while (0)
