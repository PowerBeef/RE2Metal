"""Translates discovered x86 functions to C."""
from capstone.x86 import X86_OP_IMM, X86_OP_MEM, X86_OP_REG, X86_REG_FS, X86_REG_INVALID

from discover import JCC

R32 = ["eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi"]
R16 = {"ax": "eax", "cx": "ecx", "dx": "edx", "bx": "ebx", "sp": "esp", "bp": "ebp", "si": "esi", "di": "edi"}
R8L = {"al": "eax", "cl": "ecx", "dl": "edx", "bl": "ebx"}
R8H = {"ah": "eax", "ch": "ecx", "dh": "edx", "bh": "ebx"}

COND = {
    "o": "of", "no": "!of", "b": "cf", "ae": "!cf", "e": "zf", "ne": "!zf",
    "be": "(cf | zf)", "a": "!(cf | zf)", "s": "sf", "ns": "!sf", "p": "pf", "np": "!pf",
    "l": "(sf != of)", "ge": "(sf == of)", "le": "(zf | (sf != of))", "g": "(!zf & (sf == of))",
}
READS_FLAGS = {"adc", "sbb", "rcl", "rcr", "pushfd", "lahf", "cmc", "loope", "loopne"}
FULL_WRITE = {"add", "sub", "cmp", "test", "and", "or", "xor", "neg", "adc", "sbb", "sahf", "popfd",
              "imul", "mul", "bsr", "bsf"}
FARITH = ["add", "mul", "com", "comp", "sub", "subr", "div", "divr"]


def reads_flags(i):
    m = i.mnemonic
    if m in READS_FLAGS:
        return True
    if m[0] == "j" and m in JCC:
        return m not in ("jecxz", "jcxz")
    return (m.startswith("set") or m.startswith("cmov")) and m not in ("setalc",)


def writes_flags(i):
    m = i.mnemonic
    return m in FULL_WRITE or "scas" in m or "cmps" in m


class Emitter:
    def __init__(self, prog, prefix, hooks=None):
        self.hooks = hooks or {}  # address -> name of a runtime function called instead
        self.p, self.prefix = prog, prefix
        self.funcs = prog.funcs
        self.unimplemented = {}
        self.flag_export = set()  # functions whose callers read flags after the call
        self.flag_calls = set()   # call sites that need flags back
        self.flag_import = set()  # functions that read flags before setting them
        self._flags_across_calls()

    # -- flag liveness across calls ------------------------------------------
    def _flags_across_calls(self):
        def live_after(f, start):
            """True if a flag read is reachable from start before a flag write."""
            seen, work = set(), [start]
            while work:
                a = work.pop()
                while a in f.insns and a not in seen:
                    seen.add(a)
                    i = f.insns[a]
                    if reads_flags(i):
                        return True
                    m = i.mnemonic
                    if writes_flags(i) or m in ("call", "ret"):
                        break
                    if m == "jmp":
                        op = i.operands[0]
                        if op.type == X86_OP_IMM:
                            a = op.imm & 0xFFFFFFFF
                            continue
                        work.extend(f.tables.get(a, ()))
                        break
                    if m in JCC:
                        work.append(i.operands[0].imm & 0xFFFFFFFF)
                    a += i.size
            return False

        for e, f in self.funcs.items():
            if live_after(f, e):
                self.flag_import.add(e)
            for a, i in f.insns.items():
                if i.mnemonic == "call" and live_after(f, a + i.size):
                    self.flag_calls.add((e, a))
                    if i.operands[0].type == X86_OP_IMM:
                        self.flag_export.add(i.operands[0].imm & 0xFFFFFFFF)
        # A function that tail-calls must pass the obligation on.
        work = list(self.flag_export)
        while work:
            f = self.funcs.get(work.pop())
            for t in f.tails if f else ():
                if t not in self.flag_export:
                    self.flag_export.add(t)
                    work.append(t)

    # -- operands --------------------------------------------------------------
    def reg(self, op, i):
        n = i.reg_name(op.reg)
        if n in R32:
            return n
        if n in R16:
            return f"LO16({R16[n]})"
        if n in R8L:
            return f"LO8({R8L[n]})"
        if n in R8H:
            return f"HI8({R8H[n]})"
        raise NotImplementedError(n)

    def addr(self, op, i):
        mem, parts = op.mem, []
        if mem.segment == X86_REG_FS:
            parts.append("c->fs")
        if mem.base != X86_REG_INVALID:
            b = i.reg_name(mem.base)
            if b not in R32:
                raise NotImplementedError("16-bit addressing")
            parts.append(b)
        if mem.index != X86_REG_INVALID and i.reg_name(mem.index) in R32:
            x = i.reg_name(mem.index)
            parts.append(x if mem.scale == 1 else f"{x} * {mem.scale}u")
        d = mem.disp & 0xFFFFFFFF
        if d or not parts:
            parts.append(f"0x{d:X}u")
        return " + ".join(parts)

    def rd(self, op, i):
        if op.type == X86_OP_REG:
            return self.reg(op, i)
        if op.type == X86_OP_IMM:
            v = op.imm & {1: 0xFF, 2: 0xFFFF}.get(op.size, 0xFFFFFFFF)
            return f"0x{v:X}u"
        return f"M{op.size * 8}({self.addr(op, i)})"

    def wr(self, op, i, expr):
        if op.type == X86_OP_REG:
            n = i.reg_name(op.reg)
            if n in R32:
                return f"{n} = {expr};"
            if n in R16:
                return f"SETLO16({R16[n]}, {expr});"
            if n in R8L:
                return f"SETLO8({R8L[n]}, {expr});"
            if n in R8H:
                return f"SETHI8({R8H[n]}, {expr});"
            raise NotImplementedError(n)
        cast = {1: "(u8)", 2: "(u16)"}.get(op.size, "")
        return f"M{op.size * 8}({self.addr(op, i)}) = {cast}({expr});"

    # -- control flow ------------------------------------------------------------
    def name(self, va):
        return f"{self.prefix}_{va:08X}"

    def goto(self, f, t):
        if t in f.insns:
            return f"goto L_{t:X};"
        if t in self.funcs:
            fl = "FLAGS_OUT " if t in self.flag_import else ""
            return f"{{ {fl}SYNC_OUT TAIL {self.name(t)}(c); }}"
        return f'{{ SYNC_OUT rt_trap(c, 0x{t:X}u, "jump to undecodable code"); return; }}'

    def call(self, f, i):
        ret = i.address + i.size
        op = i.operands[0]
        want = (f.entry, i.address) in self.flag_calls
        tail = " FLAGS_IN" if want else ""
        if op.type == X86_OP_IMM:
            t = op.imm & 0xFFFFFFFF
            if t not in self.funcs:
                return f'SYNC_OUT rt_trap(c, 0x{t:X}u, "call to undecodable code"); SYNC_IN'
            pre = "FLAGS_OUT " if t in self.flag_import else ""
            return f"esp -= 4; M32(esp) = 0x{ret:X}u; {pre}SYNC_OUT {self.name(t)}(c); SYNC_IN{tail}"
        # The target is read before the return address is pushed.
        return f"{{ u32 t_ = {self.rd(op, i)}; esp -= 4; M32(esp) = 0x{ret:X}u; SYNC_OUT rt_icall(c, t_); SYNC_IN{tail} }}"

    # -- x87, decoded from the raw bytes because operand forms are irregular --------
    def x87(self, i):
        b = bytes(i.bytes)
        while b[0] in (0x66, 0x67, 0x2E, 0x3E, 0x26, 0x64, 0x65, 0x36, 0x9B, 0xF2, 0xF3):
            b = b[1:]
        op, mod = b[0] - 0xD8, b[1]
        reg, rm = (mod >> 3) & 7, mod & 7

        def arith(k, dst, src):
            return {
                "add": f"{dst} += {src};", "mul": f"{dst} *= {src};",
                "sub": f"{dst} -= {src};", "subr": f"{dst} = {src} - {dst};",
                "div": f"{dst} /= {src};", "divr": f"{dst} = {src} / {dst};",
                "com": f"rt_fcom(c, {dst}, {src});",
                "comp": f"rt_fcom(c, {dst}, {src}); (void)rt_fpop(c);",
            }[k]

        if mod < 0xC0:
            a = self.addr(next(o for o in i.operands if o.type == X86_OP_MEM), i)
            if op in (0, 2, 4, 6):
                src = {0: f"(double)MF32({a})", 2: f"(double)(i32)M32({a})",
                       4: f"MF64({a})", 6: f"(double)(i16)M16({a})"}[op]
                return arith(FARITH[reg], "ST(0)", src)
            r = {
                (1, 0): f"rt_fpush(c, MF32({a}));", (1, 2): f"MF32({a}) = (float)ST(0);",
                (1, 3): f"MF32({a}) = (float)ST(0); (void)rt_fpop(c);",
                (1, 5): f"c->fcw = M16({a});", (1, 7): f"M16({a}) = c->fcw;",
                (3, 0): f"rt_fpush(c, (double)(i32)M32({a}));", (3, 2): f"M32({a}) = rt_fist32(c, ST(0));",
                (3, 3): f"M32({a}) = rt_fist32(c, ST(0)); (void)rt_fpop(c);",
                (3, 1): f"M32({a}) = (u32)(i32)ST(0); (void)rt_fpop(c);",
                (3, 5): f"rt_fpush(c, rt_ld80(m + (u32)({a})));",
                (3, 7): f"rt_st80(m + (u32)({a}), ST(0)); (void)rt_fpop(c);",
                (5, 0): f"rt_fpush(c, MF64({a}));", (5, 2): f"MF64({a}) = ST(0);",
                (5, 3): f"MF64({a}) = ST(0); (void)rt_fpop(c);",
                (5, 7): f"M16({a}) = (u16)rt_fstsw(c);",
                (7, 0): f"rt_fpush(c, (double)(i16)M16({a}));", (7, 2): f"M16({a}) = (u16)rt_fist16(c, ST(0));",
                (7, 3): f"M16({a}) = (u16)rt_fist16(c, ST(0)); (void)rt_fpop(c);",
                (7, 5): f"rt_fpush(c, (double)(i64)M64({a}));",
                (7, 7): f"M64({a}) = rt_fist64(c, ST(0)); (void)rt_fpop(c);",
            }.get((op, reg))
            if r is None:
                raise NotImplementedError("x87 memory form")
            return r

        s = f"ST({rm})"
        if op == 0:
            return arith(FARITH[reg], "ST(0)", s)
        if op == 1:
            if reg == 0:
                return f"{{ double v_ = {s}; rt_fpush(c, v_); }}"
            if reg == 1:
                return f"{{ double v_ = {s}; {s} = ST(0); ST(0) = v_; }}"
            r = {
                0xD0: ";", 0xE0: "ST(0) = -ST(0);", 0xE1: "ST(0) = fabs(ST(0));", 0xE4: "rt_fcom(c, ST(0), 0.0);",
                0xE5: "rt_fxam(c);", 0xE8: "rt_fpush(c, 1.0);", 0xE9: "rt_fpush(c, 3.3219280948873623);",
                0xEA: "rt_fpush(c, M_LOG2E);", 0xEB: "rt_fpush(c, M_PI);", 0xEC: "rt_fpush(c, 0.30102999566398120);",
                0xED: "rt_fpush(c, M_LN2);", 0xEE: "rt_fpush(c, 0.0);", 0xF0: "ST(0) = exp2(ST(0)) - 1.0;",
                0xF1: "ST(1) = ST(1) * log2(ST(0)); (void)rt_fpop(c);",
                0xF2: "ST(0) = tan(ST(0)); rt_fpush(c, 1.0); c->fsw &= (u16)~FC2;",
                0xF3: "ST(1) = atan2(ST(1), ST(0)); (void)rt_fpop(c);",
                0xF5: "rt_fprem(c, true);", 0xF6: "c->top = (c->top - 1) & 7;", 0xF7: "c->top = (c->top + 1) & 7;",
                0xF8: "rt_fprem(c, false);", 0xF9: "ST(1) = ST(1) * log2(ST(0) + 1.0); (void)rt_fpop(c);",
                0xFA: "ST(0) = sqrt(ST(0));",
                0xFB: "{ double v_ = ST(0); ST(0) = sin(v_); rt_fpush(c, cos(v_)); c->fsw &= (u16)~FC2; }",
                0xFC: "ST(0) = rt_fround(c, ST(0));", 0xFD: "ST(0) = scalbn(ST(0), (int)trunc(ST(1)));",
                0xFE: "ST(0) = sin(ST(0)); c->fsw &= (u16)~FC2;", 0xFF: "ST(0) = cos(ST(0)); c->fsw &= (u16)~FC2;",
            }.get(mod)
            if r is None:
                raise NotImplementedError("x87 D9")
            return r
        if op == 2 and mod == 0xE9:
            return "rt_fcom(c, ST(0), ST(1)); (void)rt_fpop(c); (void)rt_fpop(c);"
        if op == 3 and mod in (0xE2, 0xE3):
            return "c->fsw &= 0x7F00;" if mod == 0xE2 else "c->fcw = 0x37F; c->fsw = 0; c->top = 0;"
        # In the DC/DE register forms the subtract and divide directions are swapped.
        rev = {0: "add", 1: "mul", 4: "subr", 5: "sub", 6: "divr", 7: "div"}
        if op == 4 and reg in rev:
            return arith(rev[reg], s, "ST(0)")
        if op == 6:
            if mod == 0xD9:
                return "rt_fcom(c, ST(0), ST(1)); (void)rt_fpop(c); (void)rt_fpop(c);"
            if reg in rev:
                return arith(rev[reg], s, "ST(0)") + " (void)rt_fpop(c);"
        if op == 5:
            r = {0: ";", 2: f"{s} = ST(0);", 3: f"{s} = ST(0); (void)rt_fpop(c);",
                 4: f"rt_fcom(c, ST(0), {s});", 5: f"rt_fcom(c, ST(0), {s}); (void)rt_fpop(c);"}.get(reg)
            if r:
                return r
        if op == 7 and mod == 0xE0:
            return "SETLO16(eax, rt_fstsw(c));"
        raise NotImplementedError("x87 register form")

    # -- strings -----------------------------------------------------------------
    def string(self, i):
        parts = i.mnemonic.split()
        rep, m = (parts[0], parts[1]) if len(parts) == 2 else (None, parts[0])
        sz = {"b": 1, "w": 2, "d": 4}[m[-1]]
        k = m[:-1]
        if k == "movs":
            if rep:
                return f"rt_rep_movs(m, &edi, &esi, &ecx, {sz}, df);"
            return f"M{sz*8}(edi) = M{sz*8}(esi); edi += (u32)(df * {sz}); esi += (u32)(df * {sz});"
        if k == "stos":
            if rep:
                return f"rt_rep_stos(m, &edi, &ecx, eax, {sz}, df);"
            cast = {1: "(u8)", 2: "(u16)", 4: ""}[sz]
            return f"M{sz*8}(edi) = {cast}eax; edi += (u32)(df * {sz});"
        if k == "lods":
            dst = {1: "SETLO8(eax, M8(esi));", 2: "SETLO16(eax, M16(esi));", 4: "eax = M32(esi);"}[sz]
            one = f"{dst} esi += (u32)(df * {sz});"
            return f"while (ecx) {{ {one} ecx--; }}" if rep else one
        a, step = {
            "scas": (f"eax & MASK({sz*8})", f"edi += (u32)(df * {sz});"),
            "cmps": (f"rt_load(m, esi, {sz})", f"esi += (u32)(df * {sz}); edi += (u32)(df * {sz});"),
        }[k]
        one = f"SUB({sz*8}, {a}, rt_load(m, edi, {sz})); {step}"
        if rep:
            stop = "!zf" if rep in ("rep", "repe", "repz") else "zf"
            return f"while (ecx) {{ {one} ecx--; if ({stop}) break; }}"
        return f"{{ {one} }}"

    # -- everything else -----------------------------------------------------------
    def stmt(self, f, i):
        m, ops, va = i.mnemonic, i.operands, i.address
        n = ops[0].size * 8 if ops else 32
        rd, wr = (lambda k: self.rd(ops[k], i)), (lambda k, e: self.wr(ops[k], i, e))

        if m in ("mov", "lea"):
            src = rd(1) if m == "mov" else self.addr(ops[1], i)
            return ";" if ops[0].type == X86_OP_REG and i.reg_name(ops[0].reg) == src else wr(0, src)
        if m == "push":
            v = f"0x{ops[0].imm & 0xFFFFFFFF:X}u" if ops[0].type == X86_OP_IMM else rd(0)
            if ops[0].size == 2 and ops[0].type != X86_OP_IMM:
                return f"{{ u32 v_ = {v}; esp -= 2; M16(esp) = (u16)v_; }}"
            return f"{{ u32 v_ = {v}; esp -= 4; M32(esp) = v_; }}"
        if m == "pop":
            if ops[0].size == 2:
                return f"{{ u32 v_ = M16(esp); esp += 2; {wr(0, 'v_')} }}"
            return f"{{ u32 v_ = M32(esp); esp += 4; {wr(0, 'v_')} }}"
        if m in ("add", "adc", "sub", "sbb"):
            return f"{{ {m.upper()}({n}, {rd(0)}, {rd(1)}); {wr(0, 'r_')} }}"
        if m == "cmp":
            return f"{{ SUB({n}, {rd(0)}, {rd(1)}); (void)r_; }}"
        if m == "test":
            return f"{{ LOGIC({n}, {rd(0)} & {rd(1)}); (void)r_; }}"
        if m in ("and", "or", "xor"):
            if m == "xor" and ops[0].type == X86_OP_REG and ops[1].type == X86_OP_REG and ops[0].reg == ops[1].reg:
                return f"{wr(0, '0')} cf = of = sf = 0; zf = pf = 1;"
            return f"{{ LOGIC({n}, {rd(0)} { {'and': '&', 'or': '|', 'xor': '^'}[m] } {rd(1)}); {wr(0, 'r_')} }}"
        if m in ("inc", "dec", "neg"):
            return f"{{ {m.upper()}({n}, {rd(0)}); {wr(0, 'r_')} }}"
        if m == "not":
            return wr(0, f"~{rd(0)}")
        if m in ("shl", "sal", "shr", "sar", "rol", "ror", "rcl", "rcr"):
            k = "SHL" if m == "sal" else m.upper()
            cnt = rd(1) if len(ops) > 1 else "1u"
            return f"{{ {k}({n}, {rd(0)}, {cnt}); {wr(0, 'r_')} }}"
        if m in ("shld", "shrd"):
            return f"{{ {m.upper()}({rd(0)}, {rd(1)}, {rd(2)}); {wr(0, 'r_')} }}"
        if m in ("movzx", "movsx"):
            if m == "movzx":
                return wr(0, rd(1))
            return wr(0, f"(u32)(i32)(i{ops[1].size * 8}){rd(1)}")
        if m == "cdq":
            return "edx = (u32)((i32)eax >> 31);"
        if m == "cwde":
            return "eax = (u32)(i32)(i16)eax;"
        if m == "cbw":
            return "SETLO16(eax, (u32)(i32)(i8)eax);"
        if m == "cwd":
            return "SETLO16(edx, (u32)((i32)(i16)eax >> 31));"
        if m == "xchg":
            return f"{{ u32 x_ = {rd(0)}, y_ = {rd(1)}; {wr(0, 'y_')} {wr(1, 'x_')} }}"
        if m == "imul" and len(ops) >= 2:
            a, b = (rd(0), rd(1)) if len(ops) == 2 else (rd(1), rd(2))
            t = f"i{n}"
            return f"{{ i64 w_ = (i64)({t})({a}) * ({t})({b}); cf = of = w_ != ({t})w_; {wr(0, '(u32)w_')} }}"
        if m in ("imul", "mul"):
            s = "i" if m == "imul" else "u"
            if n == 32:
                return (f"{{ {s}64 w_ = ({s}64)({s}32)eax * ({s}32){rd(0)}; eax = (u32)w_; edx = (u32)((u64)w_ >> 32); "
                        f"cf = of = w_ != ({s}32)w_; }}")
            if n == 16:
                return (f"{{ {s}32 w_ = ({s}32)({s}16)eax * ({s}16){rd(0)}; SETLO16(eax, w_); SETLO16(edx, (u32)w_ >> 16); "
                        f"cf = of = w_ != ({s}16)w_; }}")
            return f"{{ {s}32 w_ = ({s}32)({s}8)eax * ({s}8){rd(0)}; SETLO16(eax, w_); cf = of = w_ != ({s}8)w_; }}"
        if m in ("idiv", "div"):
            if n == 32:
                return f"{{ u32 q_, x_; q_ = rt_{m}32(c, 0x{va:X}u, edx, eax, {rd(0)}, &x_); eax = q_; edx = x_; }}"
            s = "i" if m == "idiv" else "u"
            guard = f'if (!d_) {{ rt_trap(c, 0x{va:X}u, "integer division by zero"); d_ = 1; }}'
            if n == 16:
                return (f"{{ {s}32 n_ = ({s}32)((LO16(edx) << 16) | LO16(eax)), d_ = ({s}16){rd(0)}; {guard} "
                        f"SETLO16(eax, n_ / d_); SETLO16(edx, n_ % d_); }}")
            return (f"{{ {s}32 n_ = ({s}16)eax, d_ = ({s}8){rd(0)}; {guard} "
                    f"u32 q_ = (u32)(n_ / d_), x_ = (u32)(n_ % d_); SETLO8(eax, q_); SETHI8(eax, x_); }}")
        if m.startswith("set") and m[3:] in COND:
            return wr(0, f"{COND[m[3:]]} ? 1 : 0")
        if m.startswith("cmov") and m[4:] in COND:
            return f"if ({COND[m[4:]]}) {{ {wr(0, rd(1))} }}"
        if m in ("nop", "wait", "fwait"):
            return ";"
        if m == "leave":
            return "esp = ebp; ebp = M32(esp); esp += 4;"
        if m == "pushfd":
            return "esp -= 4; M32(esp) = EFLAGS;"
        if m == "popfd":
            return "SET_EFLAGS(M32(esp)); esp += 4;"
        if m == "pushal":
            return ("{ u32 s_ = esp; esp -= 32; M32(esp + 28) = eax; M32(esp + 24) = ecx; M32(esp + 20) = edx; M32(esp + 16) = ebx; "
                    "M32(esp + 12) = s_; M32(esp + 8) = ebp; M32(esp + 4) = esi; M32(esp) = edi; }")
        if m == "popal":
            return ("edi = M32(esp); esi = M32(esp + 4); ebp = M32(esp + 8); ebx = M32(esp + 16); edx = M32(esp + 20); "
                    "ecx = M32(esp + 24); eax = M32(esp + 28); esp += 32;")
        if m == "sahf":
            return "{ u32 h_ = HI8(eax); cf = h_ & 1; pf = (h_ >> 2) & 1; zf = (h_ >> 6) & 1; sf = (h_ >> 7) & 1; }"
        if m == "lahf":
            return "SETHI8(eax, EFLAGS);"
        if m in ("cld", "std"):
            return "df = 1;" if m == "cld" else "df = -1;"
        if m in ("clc", "stc", "cmc"):
            return {"clc": "cf = 0;", "stc": "cf = 1;", "cmc": "cf ^= 1;"}[m]
        if m in ("bsr", "bsf"):
            fn = "31u - (u32)__builtin_clz(v_)" if m == "bsr" else "(u32)__builtin_ctz(v_)"
            return f"{{ u32 v_ = {rd(1)}; zf = v_ == 0; if (v_) {{ {wr(0, fn)} }} }}"
        if m.split()[-1][:-1] in ("movs", "stos", "lods", "scas", "cmps"):
            return self.string(i)
        if m[0] == "f":
            return self.x87(i)
        raise NotImplementedError(m)

    def function(self, f):
        # Joining an already written block can create a new label, so repeat until stable.
        while True:
            n = len(f.leaders)
            text = self._function(f)
            if len(f.leaders) == n:
                break
        hook = self.hooks.get(f.entry)
        if hook:
            # The original stays available to the hook as <name>_original.
            name = self.name(f.entry)
            text = (f"void {hook}(CPU *c, GuestFn original);\n" + text.replace(f"void {name}(", f"static void {name}_original(", 1) +
                    f"void {name}(CPU *c) {{ {hook}(c, {name}_original); }}\n")
        return text

    def _function(self, f):
        self.unimplemented.pop(f.entry, None)
        out = [f"void {self.name(f.entry)}(CPU *c) {{", f"    PROLOGUE(0x{f.entry:X}u)"]
        if f.entry in self.flag_import:
            out.append("    FLAGS_IN")
        done, order = set(), [f.entry] + sorted(f.leaders - {f.entry})
        for lead in order:
            if lead in done or lead not in f.insns:
                continue
            va = lead
            while True:
                if va in done:  # joined a block that is already written
                    f.leaders.add(va)
                    out.append(f"    goto L_{va:X};")
                    break
                i = f.insns.get(va)
                if i is None:
                    out.append(f"    {self.goto(f, va)}")
                    break
                done.add(va)
                if va in f.leaders:
                    out.append(f"L_{va:X}: ;")
                m, nxt = i.mnemonic, va + i.size
                if m == "ret":
                    k = 4 + (i.operands[0].imm if i.operands else 0)
                    fl = "FLAGS_OUT " if f.entry in self.flag_export else ""
                    out.append(f"    esp += {k}; {fl}SYNC_OUT return;")
                    break
                if m == "jmp":
                    op = i.operands[0]
                    if op.type == X86_OP_IMM:
                        out.append(f"    {self.goto(f, op.imm & 0xFFFFFFFF)}")
                    elif va in f.tables:
                        out.append(f"    {{ u32 t_ = {self.rd(op, i)}; switch (t_) {{")
                        for t in f.tables[va]:
                            out.append(f"        case 0x{t:X}u: {self.goto(f, t)}")
                        out.append("        default: SYNC_OUT rt_icall(c, t_); return; } }")
                    else:
                        out.append(f"    {{ u32 t_ = {self.rd(op, i)}; SYNC_OUT rt_icall(c, t_); return; }}")
                    break
                if m == "int3":
                    out.append(f'    SYNC_OUT rt_trap(c, 0x{va:X}u, "breakpoint"); return;')
                    break
                if m == "call":
                    out.append(f"    {self.call(f, i)}")
                elif m in JCC:
                    t = i.operands[0].imm & 0xFFFFFFFF
                    cond = {"jecxz": "ecx == 0", "jcxz": "LO16(ecx) == 0", "loop": "--ecx != 0",
                            "loope": "--ecx != 0 && zf", "loopne": "--ecx != 0 && !zf"}.get(m) or COND[m[1:]]
                    out.append(f"    if ({cond}) {self.goto(f, t)}")
                else:
                    try:
                        s = self.stmt(f, i)
                    except (NotImplementedError, KeyError, StopIteration):
                        self.unimplemented.setdefault(f.entry, []).append(f"{va:X} {m} {i.op_str}")
                        s = f'SYNC_OUT rt_trap(c, 0x{va:X}u, "unsupported instruction"); return;'
                    out.append(f"    {s}")
                va = nxt
        return "\n".join(out) + "\n}\n"
