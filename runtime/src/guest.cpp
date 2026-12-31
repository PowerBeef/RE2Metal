#include "guest.h"

#include <setjmp.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <unistd.h>

#include <map>
#include <unordered_map>

namespace rt {

CPU cpu;
u8 *mem;
Config config;
int log_level = 1;

static size_t mem_size;
static jmp_buf exit_jmp;
static int exit_code;
static bool running;

void logf(int level, const char *fmt, ...) {
    if (level > log_level) return;
    va_list ap;
    va_start(ap, fmt);
    char b[2048];
    vsnprintf(b, sizeof b, fmt, ap);
    va_end(ap);
    fprintf(stderr, "%s%s\n", level == 0 ? "[re2 error] " : "[re2] ", b);
}

// ---------------------------------------------------------------- memory
// Reserves the full 4 GB so that a stray 32-bit pointer faults instead of
// touching the host; falls back to the part the game really uses.
static bool reserve_memory() {
    if (mem) return true;
    for (size_t size : {(size_t)1 << 32, (size_t)kHeapEnd}) {
        void *p = mmap(nullptr, size, PROT_NONE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0);
        if (p == MAP_FAILED) continue;
        mem = (u8 *)p;
        mem_size = size;
        break;
    }
    return mem != nullptr;
}

static bool clear_memory() {
    // Remapping is the cheapest way to get zeroed pages back. Page 0 stays
    // readable: the original ran on systems where a null read was survivable.
    void *p = mmap(mem, kHeapEnd, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | MAP_FIXED, -1, 0);
    return p != MAP_FAILED;
}

struct Heap {
    std::map<u32, u32> free_;                  // address -> size
    std::unordered_map<u32, u32> used;         // address -> requested size
    std::unordered_map<u32, u32> span;         // address -> reserved size
    void reset() { free_ = {{kHeapBase, kHeapEnd - kHeapBase}}; used.clear(); span.clear(); }
};
static Heap heap;

u32 alloc(u32 size, bool zero, u32 align) {
    u32 need = (std::max(size, 1u) + 15) & ~15u;
    for (auto it = heap.free_.begin(); it != heap.free_.end(); ++it) {
        u32 base = it->first, len = it->second, at = (base + align - 1) & ~(align - 1), pad = at - base;
        if (len < pad || len - pad < need) continue;
        heap.free_.erase(it);
        if (pad) heap.free_[base] = pad;
        if (len - pad > need) heap.free_[at + need] = len - pad - need;
        heap.used[at] = size;
        heap.span[at] = need;
        if (zero) memset(mem + at, 0, need);
        return at;
    }
    ERR("guest heap exhausted allocating %u bytes", size);
    return 0;
}

void free(u32 p) {
    auto it = heap.span.find(p);
    if (it == heap.span.end()) { if (p) ERR("free of unknown block %08X", p); return; }
    u32 len = it->second;
    heap.span.erase(it);
    heap.used.erase(p);
    auto next = heap.free_.lower_bound(p);
    if (next != heap.free_.begin()) {
        auto prev = std::prev(next);
        if (prev->first + prev->second == p) { p = prev->first; len += prev->second; heap.free_.erase(prev); }
    }
    if (next != heap.free_.end() && p + len == next->first) { len += next->second; heap.free_.erase(next); }
    heap.free_[p] = len;
}

u32 alloc_size(u32 p) {
    auto it = heap.used.find(p);
    return it == heap.used.end() ? 0xFFFFFFFFu : it->second;
}

// ---------------------------------------------------------------- API registry
static std::map<std::pair<std::string, std::string>, Api> &registry() {
    static std::map<std::pair<std::string, std::string>, Api> r;
    return r;
}
static std::vector<Api> &bound() { static std::vector<Api> b; return b; }

RegisterApi::RegisterApi(const char *dll, const char *name, int nargs, ApiFn fn) {
    registry()[{dll, name}] = Api{dll, name, nargs, fn};
}

u32 api_address(const Api &api) {
    auto &b = bound();
    for (size_t i = 0; i < b.size(); i++)
        if (b[i].fn == api.fn && b[i].nargs == api.nargs && !strcmp(b[i].name, api.name)) return kApiBase + (u32)i * 16;
    b.push_back(api);
    return kApiBase + (u32)(b.size() - 1) * 16;
}

u32 import_address(const std::string &dll, const std::string &name) {
    auto it = registry().find({dll, name});
    if (it != registry().end()) return api_address(it->second);
    // Unimplemented imports get a unique address, so calling one names itself.
    static std::map<std::string, u32> missing;
    std::string full = dll + "!" + name;
    if (auto m = missing.find(full); m != missing.end()) return m->second;
    bound().push_back(Api{"?", strdup(full.c_str()), 0, nullptr});
    return missing[full] = kApiBase + (u32)(bound().size() - 1) * 16;
}

u32 call(u32 fn, std::initializer_list<u32> args) {
    CPU saved = cpu;
    for (auto it = std::rbegin(args); it != std::rend(args); ++it) { cpu.esp -= 4; w32(cpu.esp) = *it; }
    cpu.esp -= 4;
    w32(cpu.esp) = 0xDEAD0000;
    rt_icall(&cpu, fn);
    u32 r = cpu.eax;
    // Callee-saved registers come back by convention; restore everything else.
    u32 pos = cpu.trace_pos;
    cpu.eax = saved.eax; cpu.ecx = saved.ecx; cpu.edx = saved.edx; cpu.ebx = saved.ebx;
    cpu.esp = saved.esp; cpu.ebp = saved.ebp; cpu.esi = saved.esi; cpu.edi = saved.edi;
    cpu.trace_pos = pos;
    return r;
}

// ---------------------------------------------------------------- COM
static std::vector<Object *> objects;
static std::map<const Method *, u32> vtables;

u32 expose(Object *o, const Method *methods, int count) {
    u32 &vt = vtables[methods];
    if (!vt) {
        vt = alloc((u32)count * 4);
        for (int i = 0; i < count; i++)
            w32(vt + 4 * (u32)i) = api_address(Api{"com", methods[i].name, methods[i].nargs, methods[i].fn});
    }
    o->guest = alloc(16);
    objects.push_back(o);
    w32(o->guest) = vt;
    w32(o->guest + 4) = (u32)objects.size();
    return o->guest;
}

Object *object(u32 guest) {
    if (!guest) return nullptr;
    u32 i = w32(guest + 4);
    if (i == 0 || i > objects.size() || !objects[i - 1] || objects[i - 1]->guest != guest) return nullptr;
    return objects[i - 1];
}

u32 release(Object *o) {
    if (!o) return 0;
    if (--o->refs > 0) return (u32)o->refs;
    u32 g = o->guest;
    objects[w32(g + 4) - 1] = nullptr;
    delete o;
    free(g);
    return 0;
}

// ---------------------------------------------------------------- lifecycle
static std::vector<std::function<void()>> &resets() { static std::vector<std::function<void()>> r; return r; }
void on_reset(std::function<void()> fn) { resets().push_back(std::move(fn)); }

void exit_guest(int code) {
    exit_code = code;
    longjmp(exit_jmp, 1);
}

static bool load_image(const Module *mod, const std::string &path) {
    FILE *f = fopen(path.c_str(), "rb");
    if (!f) { ERR("cannot open %s", path.c_str()); return false; }
    std::vector<u8> d;
    fseek(f, 0, SEEK_END);
    d.resize((size_t)ftell(f));
    fseek(f, 0, SEEK_SET);
    size_t got = fread(d.data(), 1, d.size(), f);
    fclose(f);
    auto r32 = [&](size_t o) -> u32 { return o + 4 <= d.size() ? *(u32a *)&d[o] : 0; };
    auto r16 = [&](size_t o) -> u32 { return o + 2 <= d.size() ? *(u16a *)&d[o] : 0; };
    u32 pe = r32(0x3C);
    if (got != d.size() || r16(0) != 0x5A4D || r32(pe) != 0x4550 || r32(pe + 24 + 28) != mod->image_base ||
        r32(pe + 24 + 56) != mod->image_size) {
        ERR("%s is not the executable this build was generated from", path.c_str());
        return false;
    }
    u32 n = r16(pe + 6), sec = pe + 24 + r16(pe + 20);
    for (u32 i = 0; i < n; i++, sec += 40) {
        u32 vs = r32(sec + 8), va = r32(sec + 12), rs = r32(sec + 16), rp = r32(sec + 20), len = std::min(vs, rs);
        if ((u64)rp + len > d.size() || (u64)va + len > mod->image_size) return false;
        memcpy(mem + mod->image_base + va, &d[rp], len);
    }
    // Bind the import table to runtime functions.
    u32 b = mod->image_base;
    for (u32 imp = b + r32(pe + 24 + 96 + 8); w32(imp + 12); imp += 20) {
        std::string dll = str(b + w32(imp + 12));
        if (auto dot = dll.rfind('.'); dot != std::string::npos) dll.resize(dot);
        for (char &ch : dll) ch = (char)toupper(ch);
        u32 names = b + (w32(imp) ? w32(imp) : w32(imp + 16)), iat = b + w32(imp + 16);
        for (; w32(names); names += 4, iat += 4) {
            u32 v = w32(names);
            std::string fn = v >> 31 ? "ord" + std::to_string(v & 0xFFFF) : std::string(str(b + v + 2));
            w32(iat) = import_address(dll, fn);
        }
    }
    return true;
}

static void on_fault(int sig, siginfo_t *info, void *) {
    char why[128];
    u64 off = (u64)((u8 *)info->si_addr - mem);
    if (mem && off < mem_size) snprintf(why, sizeof why, "signal %d touching guest address %08X", sig, (u32)off);
    else snprintf(why, sizeof why, "signal %d at host address %p", sig, info->si_addr);
    dump_state(why);
    signal(sig, SIG_DFL);
    raise(sig);
}

int run(const Module *mod, const std::string &exe) {
    if (running) return -1;
    // Tear down the previous program while its memory is still there.
    for (size_t i = 0; i < objects.size(); i++) if (Object *o = objects[i]) { objects[i] = nullptr; delete o; }
    objects.clear();
    vtables.clear();
    if (!reserve_memory() || !clear_memory()) { ERR("cannot set up guest memory"); return -1; }
    running = true;
    heap.reset();
    for (auto &fn : resets()) fn();
    memset(mod->index, 0, (mod->text_end - mod->text_start) * sizeof(u16));
    for (u32 i = 0; i < mod->fn_count; i++) mod->index[mod->fns[i].addr - mod->text_start] = (u16)(i + 1);

    int result = -1;
    if (load_image(mod, exe)) {
        if (!getenv("RE2_NO_SIGNALS")) {
            static char altstack[64 * 1024];
            stack_t ss = {.ss_sp = altstack, .ss_size = sizeof altstack, .ss_flags = 0};
            sigaltstack(&ss, nullptr);
            struct sigaction sa = {};
            sa.sa_sigaction = on_fault;
            sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
            sigaction(SIGSEGV, &sa, nullptr);
            sigaction(SIGBUS, &sa, nullptr);
        }
        cpu = CPU{};
        cpu.mem = mem;
        cpu.mod = mod;
        cpu.fcw = 0x27F;
        cpu.fs = kTib;
        cpu.esp = kStackTop - 64;
        w32(kTib) = 0xFFFFFFFF;           // end of the exception handler chain
        w32(kTib + 4) = kStackTop;
        w32(kTib + 8) = kStackBase;
        w32(kTib + 0x18) = kTib;
        LOG("starting %s", mod->name);
        if (setjmp(exit_jmp) == 0) {
            w32(cpu.esp) = 0xDEAD0000;
            rt_icall(&cpu, mod->entry);
            exit_code = (int)cpu.eax;
        }
        result = exit_code;
        LOG("%s finished with code %d", mod->name, result);
    }
    running = false;
    return result;
}

// ---------------------------------------------------------------- diagnostics
// Values on the guest stack that point just behind a call instruction.
std::string stack_trace(int max) {
    std::string out;
    const CPU &c = cpu;
    if (!mem || !c.mod) return out;
    for (u32 a = c.esp & ~3u; a >= kStackBase && a < kStackTop && max; a += 4) {
        u32 v = w32(a);
        if (v > c.mod->text_start + 5 && v < c.mod->text_end &&
            (w8(v - 5) == 0xE8 || (w8(v - 2) == 0xFF && (w8(v - 1) & 0x38) == 0x10) || (w8(v - 6) == 0xFF && w8(v - 5) == 0x15) ||
             (w8(v - 3) == 0xFF && (w8(v - 2) & 0x38) == 0x10))) {
            char b[16];
            snprintf(b, sizeof b, " %X", v);
            out += b;
            max--;
        }
    }
    return out;
}
void dump_state(const char *why) {
    const CPU &c = cpu;
    fprintf(stderr, "[re2 error] %s\n  eax %08X ecx %08X edx %08X ebx %08X\n  esp %08X ebp %08X esi %08X edi %08X (as of the last call)\n",
            why, c.eax, c.ecx, c.edx, c.ebx, c.esp, c.ebp, c.esi, c.edi);
    fprintf(stderr, "  recent functions:");
    for (u32 i = 1; i <= 24 && i <= c.trace_pos; i++) fprintf(stderr, " %X", c.trace[(c.trace_pos - i) & 255]);
    fprintf(stderr, "\n  return addresses on the stack:%s", stack_trace(20).c_str());
    fprintf(stderr, "\n");
}

}  // namespace rt

using namespace rt;

extern "C" void rt_icall_slow(CPU *c, u32 addr) {
    u32 i = (addr - kApiBase) / 16;
    if (addr >= kApiBase && i < bound().size()) {
        const Api api = bound()[i];
        if (!api.fn) {
            ERR("call to unimplemented API %s", api.name);
            dump_state("unimplemented API");
            exit_guest(-2);
        }
        Args a{c->esp};
        if (log_level >= 2)
            logf(2, "%s(%X, %X, %X, %X) from %X", api.name, a[0], a[1], a[2], a[3], w32(c->esp));
        c->eax = api.fn(a);
        c->esp = a.esp + 4 + (api.nargs > 0 ? 4 * (u32)api.nargs : 0);
        return;
    }
    char why[96];
    snprintf(why, sizeof why, "call to %08X, which is not a known function", addr);
    dump_state(why);
    exit_guest(-3);
}

extern "C" void rt_trap(CPU *, u32 addr, const char *why) {
    static int count;
    if (count++ < 20) {
        char b[160];
        snprintf(b, sizeof b, "%s at %08X", why, addr);
        dump_state(b);
    }
    if (strstr(why, "division")) return;  // survivable: the quotient is 0
    exit_guest(-4);
}

// ---------------------------------------------------------------- x87 slow paths
extern "C" double rt_ld80(const u8 *p) {
    u64 man = *(const u64a *)p;
    u16 se = *(const u16a *)(p + 8);
    int e = se & 0x7FFF;
    double v = e == 0x7FFF ? (man << 1 ? NAN : INFINITY) : man ? ldexp((double)man, e - 16383 - 63) : 0.0;
    return se & 0x8000 ? -v : v;
}
extern "C" void rt_st80(u8 *p, double v) {
    u16 se = signbit(v) ? 0x8000 : 0;
    u64 man = 0;
    if (isnan(v)) { se |= 0x7FFF; man = 0xC000000000000000ull; }
    else if (isinf(v)) { se |= 0x7FFF; man = 0x8000000000000000ull; }
    else if (v != 0) {
        int e;
        double f = frexp(fabs(v), &e);
        man = (u64)ldexp(f, 64);
        se |= (u16)(e - 1 + 16383);
    }
    *(u64a *)p = man;
    *(u16a *)(p + 8) = se;
}
extern "C" void rt_fxam(CPU *c) {
    double v = c->st[c->top];
    u16 f = signbit(v) ? FC1 : 0;
    f |= isnan(v) ? FC0 : isinf(v) ? FC0 | FC2 : v == 0 ? FC3 : FC2;
    c->fsw = (u16)((c->fsw & ~(FC0 | FC1 | FC2 | FC3)) | f);
}
extern "C" void rt_fprem(CPU *c, bool ieee) {
    double &a = c->st[c->top], b = c->st[(c->top + 1) & 7];
    double q = ieee ? __builtin_roundeven(a / b) : trunc(a / b);
    a = ieee ? remainder(a, b) : fmod(a, b);
    u32 n = (u32)(u64)fabs(fmod(q, 8.0));
    c->fsw = (u16)((c->fsw & ~(FC0 | FC1 | FC2 | FC3)) | (n & 4 ? FC0 : 0) | (n & 2 ? FC3 : 0) | (n & 1 ? FC1 : 0));
}
