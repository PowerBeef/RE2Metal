// Support code for recompiled x86 functions. Included by every generated file.
#pragma once
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
typedef int8_t i8;
typedef int16_t i16;
typedef int32_t i32;
typedef int64_t i64;

typedef u16 __attribute__((aligned(1), may_alias)) u16a;
typedef u32 __attribute__((aligned(1), may_alias)) u32a;
typedef u64 __attribute__((aligned(1), may_alias)) u64a;
typedef float __attribute__((aligned(1), may_alias)) f32a;
typedef double __attribute__((aligned(1), may_alias)) f64a;

typedef struct CPU {
    u32 eax, ecx, edx, ebx, esp, ebp, esi, edi;
    u32 cf, zf, sf, of, pf;  // only meaningful where the recompiler proved flags cross a call
    u32 fs;                  // guest address of the thread information block
    u8 *mem;                 // host address of guest address 0
    const struct Module *mod;
    double st[8];
    u32 top;
    u16 fcw, fsw;
    u32 trace_pos;
    u32 trace[256];          // most recently entered functions, for crash reports
} CPU;

typedef void (*GuestFn)(CPU *);

typedef struct { u32 addr; GuestFn fn; } FnEntry;

typedef struct Module {
    const char *name;        // "leon" or "claire"
    const char *exe_sha256;  // the executable this code was generated from
    u32 image_base, image_size, entry, text_start, text_end;
    const FnEntry *fns;
    u32 fn_count;
    u16 *index;              // text offset -> fns index + 1, filled in by the runtime
} Module;

void rt_icall_slow(CPU *c, u32 addr);
void rt_trap(CPU *c, u32 addr, const char *why);

static inline void rt_icall(CPU *c, u32 addr) {
    const Module *m = c->mod;
    u32 o = addr - m->text_start;
    if (__builtin_expect(o < m->text_end - m->text_start, 1)) {
        u16 i = m->index[o];
        if (__builtin_expect(i != 0, 1)) { m->fns[i - 1].fn(c); return; }
    }
    rt_icall_slow(c, addr);
}

// ---------------------------------------------------------------- memory
#define M8(a)  (*(u8 *)(m + (u32)(a)))
#define M16(a) (*(u16a *)(m + (u32)(a)))
#define M32(a) (*(u32a *)(m + (u32)(a)))
#define M64(a) (*(u64a *)(m + (u32)(a)))
#define MF32(a) (*(f32a *)(m + (u32)(a)))
#define MF64(a) (*(f64a *)(m + (u32)(a)))

// ---------------------------------------------------------------- registers
#define SYNC_IN  eax = c->eax; ecx = c->ecx; edx = c->edx; ebx = c->ebx; esp = c->esp; ebp = c->ebp; esi = c->esi; edi = c->edi;
#define SYNC_OUT c->eax = eax; c->ecx = ecx; c->edx = edx; c->ebx = ebx; c->esp = esp; c->ebp = ebp; c->esi = esi; c->edi = edi;
#define FLAGS_IN  cf = c->cf; zf = c->zf; sf = c->sf; of = c->of; pf = c->pf;
#define FLAGS_OUT c->cf = cf; c->zf = zf; c->sf = sf; c->of = of; c->pf = pf;
#define PROLOGUE(a) \
    u8 *const m = c->mem; \
    u32 eax, ecx, edx, ebx, esp, ebp, esi, edi, cf = 0, zf = 0, sf = 0, of = 0, pf = 0; \
    i32 df = 1; \
    c->trace[c->trace_pos++ & 255] = (a); \
    (void)m; (void)cf; (void)zf; (void)sf; (void)of; (void)pf; (void)df; \
    SYNC_IN
#define TAIL __attribute__((musttail)) return

#define LO8(r)  ((r) & 0xFFu)
#define HI8(r)  (((r) >> 8) & 0xFFu)
#define LO16(r) ((r) & 0xFFFFu)
#define SETLO8(r, v)  r = (r & 0xFFFFFF00u) | ((u32)(v) & 0xFFu)
#define SETHI8(r, v)  r = (r & 0xFFFF00FFu) | (((u32)(v) & 0xFFu) << 8)
#define SETLO16(r, v) r = (r & 0xFFFF0000u) | ((u32)(v) & 0xFFFFu)

// ---------------------------------------------------------------- integer flags
#define PARITY(r) (!__builtin_parity((r) & 0xFFu))
#define MASK(n) ((u32)(0xFFFFFFFFull >> (32 - (n))))
#define SZP(n, r) zf = (r) == 0; sf = ((r) >> ((n) - 1)) & 1; pf = PARITY(r)
// Each macro leaves its result in r_, for the caller to store.
#define ADD(n, a, b) u32 a_ = (a), b_ = (b), r_ = (a_ + b_) & MASK(n); cf = r_ < a_; of = (((a_ ^ r_) & (b_ ^ r_)) >> ((n) - 1)) & 1; SZP(n, r_)
#define ADC(n, a, b) u32 a_ = (a), b_ = (b); u64 w_ = (u64)a_ + b_ + cf; u32 r_ = (u32)w_ & MASK(n); cf = (u32)(w_ >> (n)) & 1; of = (((a_ ^ r_) & (b_ ^ r_)) >> ((n) - 1)) & 1; SZP(n, r_)
#define SUB(n, a, b) u32 a_ = (a), b_ = (b), r_ = (a_ - b_) & MASK(n); cf = a_ < b_; of = (((a_ ^ b_) & (a_ ^ r_)) >> ((n) - 1)) & 1; SZP(n, r_)
#define SBB(n, a, b) u32 a_ = (a), b_ = (b); u64 w_ = (u64)a_ - b_ - cf; u32 r_ = (u32)w_ & MASK(n); cf = (u32)(w_ >> 63); of = (((a_ ^ b_) & (a_ ^ r_)) >> ((n) - 1)) & 1; SZP(n, r_)
#define LOGIC(n, expr) u32 r_ = (expr) & MASK(n); cf = 0; of = 0; SZP(n, r_)
#define INC(n, a) u32 r_ = ((a) + 1) & MASK(n); of = r_ == (1u << ((n) - 1)); SZP(n, r_)
#define DEC(n, a) u32 a_ = (a), r_ = (a_ - 1) & MASK(n); of = a_ == (1u << ((n) - 1)); SZP(n, r_)
#define NEG(n, a) u32 a_ = (a), r_ = (0u - a_) & MASK(n); cf = a_ != 0; of = r_ == (1u << ((n) - 1)) && a_; SZP(n, r_)

#define SHL(n, a, k) u32 a_ = (a), k_ = (k) & 31, r_ = a_; if (k_) { u64 w_ = (u64)a_ << k_; r_ = (u32)w_ & MASK(n); cf = (u32)(w_ >> (n)) & 1; of = ((r_ >> ((n) - 1)) & 1) ^ cf; SZP(n, r_); }
#define SHR(n, a, k) u32 a_ = (a), k_ = (k) & 31, r_ = a_; if (k_) { r_ = a_ >> k_; cf = (a_ >> (k_ - 1)) & 1; of = (a_ >> ((n) - 1)) & 1; SZP(n, r_); }
#define SAR(n, a, k) u32 a_ = (a), k_ = (k) & 31, r_ = a_; if (k_) { i64 s_ = (i64)((u64)a_ << (64 - (n))) >> (64 - (n)); r_ = (u32)(s_ >> k_) & MASK(n); cf = (u32)(s_ >> (k_ - 1)) & 1; of = 0; SZP(n, r_); }
#define ROL(n, a, k) u32 a_ = (a), k_ = (k) & 31, r_ = a_; if (k_) { u32 q_ = k_ % (n); r_ = q_ ? ((a_ << q_) | (a_ >> ((n) - q_))) & MASK(n) : a_; cf = r_ & 1; of = ((r_ >> ((n) - 1)) & 1) ^ cf; }
#define ROR(n, a, k) u32 a_ = (a), k_ = (k) & 31, r_ = a_; if (k_) { u32 q_ = k_ % (n); r_ = q_ ? ((a_ >> q_) | (a_ << ((n) - q_))) & MASK(n) : a_; cf = (r_ >> ((n) - 1)) & 1; of = ((r_ >> ((n) - 1)) ^ (r_ >> ((n) - 2))) & 1; }
#define RCL(n, a, k) u32 r_ = (a); for (u32 k_ = ((k) & 31) % ((n) + 1); k_; k_--) { u32 t_ = (r_ >> ((n) - 1)) & 1; r_ = ((r_ << 1) | cf) & MASK(n); cf = t_; } of = ((r_ >> ((n) - 1)) & 1) ^ cf
#define RCR(n, a, k) u32 r_ = (a); for (u32 k_ = ((k) & 31) % ((n) + 1); k_; k_--) { u32 t_ = r_ & 1; r_ = (r_ >> 1) | (cf << ((n) - 1)); cf = t_; } of = ((r_ >> ((n) - 1)) ^ (r_ >> ((n) - 2))) & 1
#define SHLD(a, b, k) u32 a_ = (a), k_ = (k) & 31, r_ = a_; if (k_) { r_ = (a_ << k_) | ((b) >> (32 - k_)); cf = (a_ >> (32 - k_)) & 1; of = ((r_ ^ a_) >> 31) & 1; SZP(32, r_); }
#define SHRD(a, b, k) u32 a_ = (a), k_ = (k) & 31, r_ = a_; if (k_) { r_ = (a_ >> k_) | ((b) << (32 - k_)); cf = (a_ >> (k_ - 1)) & 1; of = ((r_ ^ a_) >> 31) & 1; SZP(32, r_); }

#define EFLAGS (0x202u | cf | (pf << 2) | (zf << 6) | (sf << 7) | (df < 0 ? 0x400u : 0u) | (of << 11))
#define SET_EFLAGS(v) { u32 v_ = (v); cf = v_ & 1; pf = (v_ >> 2) & 1; zf = (v_ >> 6) & 1; sf = (v_ >> 7) & 1; df = (v_ & 0x400u) ? -1 : 1; of = (v_ >> 11) & 1; }

// Signed 32-bit division with the results x86 programs can observe. A divide
// error would have been an unhandled exception, so it is reported and yields 0.
static inline u32 rt_idiv32(CPU *c, u32 pc, u32 hi, u32 lo, u32 d, u32 *rem) {
    i64 n = (i64)(((u64)hi << 32) | lo);
    if (__builtin_expect(d == 0, 0)) { rt_trap(c, pc, "integer division by zero"); *rem = 0; return 0; }
    if (__builtin_expect((i32)d == -1, 0)) { *rem = 0; return 0u - lo; }
    *rem = (u32)(n % (i32)d);
    return (u32)(n / (i32)d);
}
static inline u32 rt_div32(CPU *c, u32 pc, u32 hi, u32 lo, u32 d, u32 *rem) {
    u64 n = ((u64)hi << 32) | lo;
    if (__builtin_expect(d == 0, 0)) { rt_trap(c, pc, "integer division by zero"); *rem = 0; return 0; }
    *rem = (u32)(n % d);
    return (u32)(n / d);
}

// ---------------------------------------------------------------- strings
static inline void rt_rep_movs(u8 *m, u32 *di, u32 *si, u32 *n, u32 sz, i32 df) {
    u32 d = *di, s = *si, k = *n, len = k * sz;
    if (df > 0 && (d + len <= s || s + len <= d)) {
        memcpy(m + d, m + s, len);
    } else {  // overlapping copies replicate, exactly as the hardware does
        for (u32 i = 0; i < k; i++) {
            u32 o = (u32)(df * (i32)(i * sz));
            switch (sz) {
                case 1: m[d + o] = m[s + o]; break;
                case 2: *(u16a *)(m + d + o) = *(u16a *)(m + s + o); break;
                default: *(u32a *)(m + d + o) = *(u32a *)(m + s + o); break;
            }
        }
    }
    *di = d + (u32)(df * (i32)len); *si = s + (u32)(df * (i32)len); *n = 0;
}
static inline void rt_rep_stos(u8 *m, u32 *di, u32 *n, u32 v, u32 sz, i32 df) {
    u32 d = *di, k = *n;
    if (df > 0 && (sz == 1 || v == 0)) {
        memset(m + d, (int)(v & 0xFF), (size_t)k * sz);
    } else {
        for (u32 i = 0; i < k; i++) {
            u32 a = d + (u32)(df * (i32)(i * sz));
            switch (sz) {
                case 1: m[a] = (u8)v; break;
                case 2: *(u16a *)(m + a) = (u16)v; break;
                default: *(u32a *)(m + a) = v; break;
            }
        }
    }
    *di = d + (u32)(df * (i32)(k * sz)); *n = 0;
}
static inline u32 rt_load(const u8 *m, u32 a, u32 sz) {
    return sz == 1 ? m[a] : sz == 2 ? *(const u16a *)(m + a) : *(const u32a *)(m + a);
}

// ---------------------------------------------------------------- x87
#define ST(i) (c->st[(c->top + (i)) & 7])
static inline void rt_fpush(CPU *c, double v) { c->top = (c->top - 1) & 7; c->st[c->top] = v; }
static inline double rt_fpop(CPU *c) { double v = c->st[c->top]; c->top = (c->top + 1) & 7; return v; }

enum { FC0 = 0x100, FC1 = 0x200, FC2 = 0x400, FC3 = 0x4000 };
static inline void rt_fcom(CPU *c, double a, double b) {
    u16 f = a != a || b != b ? FC0 | FC2 | FC3 : a < b ? FC0 : a == b ? FC3 : 0;
    c->fsw = (u16)((c->fsw & ~(FC0 | FC1 | FC2 | FC3)) | f);
}
static inline u32 rt_fstsw(CPU *c) { return (u32)(c->fsw & ~0x3800) | (c->top << 11); }
static inline double rt_fround(CPU *c, double v) {
    switch ((c->fcw >> 10) & 3) {
        case 0: return __builtin_roundeven(v);
        case 1: return floor(v);
        case 2: return ceil(v);
        default: return trunc(v);
    }
}
static inline u32 rt_fist32(CPU *c, double v) {
    v = rt_fround(c, v);
    return v >= -2147483648.0 && v <= 2147483647.0 ? (u32)(i32)v : 0x80000000u;
}
static inline u32 rt_fist16(CPU *c, double v) {
    v = rt_fround(c, v);
    return v >= -32768.0 && v <= 32767.0 ? (u32)(i32)v & 0xFFFFu : 0x8000u;
}
static inline u64 rt_fist64(CPU *c, double v) {
    v = rt_fround(c, v);
    return v >= -9223372036854775808.0 && v < 9223372036854775808.0 ? (u64)(i64)v : 0x8000000000000000ull;
}
double rt_ld80(const u8 *p);
void rt_st80(u8 *p, double v);
void rt_fxam(CPU *c);
void rt_fprem(CPU *c, bool ieee);

#ifdef __cplusplus
}
#endif
