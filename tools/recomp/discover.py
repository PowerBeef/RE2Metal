"""Function, basic-block and jump-table discovery for 32-bit MSVC executables."""
import re
from bisect import bisect_right

from capstone import CS_ARCH_X86, CS_MODE_32, Cs
from capstone.x86 import X86_OP_IMM, X86_OP_MEM, X86_REG_INVALID

JCC = {"jo", "jno", "jb", "jae", "je", "jne", "jbe", "ja", "js", "jns", "jp", "jnp",
       "jl", "jge", "jle", "jg", "jecxz", "jcxz", "loop", "loope", "loopne"}
# Never produced by the compiler: reaching one means we are decoding data.
PRIVILEGED = {"in", "out", "insb", "insd", "outsb", "outsd", "hlt", "cli", "sti", "arpl", "bound",
              "les", "lds", "lcall", "ljmp", "iretd", "retf", "into", "salc", "int1", "aaa", "aas",
              "aam", "aad", "daa", "das", "syscall", "sysenter", "int", "enter", "xlatb"}


class Function:
    __slots__ = ("entry", "insns", "leaders", "tables", "calls", "tails", "bad")

    def __init__(self, entry):
        self.entry = entry
        self.insns = {}      # address -> CsInsn
        self.leaders = set()  # basic block starts
        self.tables = {}     # jmp address -> sorted list of targets
        self.calls = set()
        self.tails = set()
        self.bad = []        # addresses that did not decode


class Program:
    def __init__(self, pe, extra_entries=(), log=print):
        self.pe, self.log = pe, log
        self.md = Cs(CS_ARCH_X86, CS_MODE_32)
        self.md.detail = True
        self.text = next(s for s in pe.sections if s.executable)
        self.t0, self.t1 = self.text.va, self.text.va + self.text.vsize
        self.cache = {}
        self.strong = {pe.entry} | set(extra_entries)  # call targets: jumps to them are tail calls
        self.weak = set()                              # address-taken code
        self.table_bytes = {}                          # start -> end of jump tables
        self.funcs = {}

    # -- decoding -----------------------------------------------------------
    def insn(self, va):
        i = self.cache.get(va)
        if i is None:
            if not self.t0 <= va < self.t1:
                return None
            o = va - self.pe.base
            i = next(self.md.disasm(self.pe.image[o:o + 16], va, 1), False)
            self.cache[va] = i
        return i or None

    def in_text(self, va):
        return self.t0 <= va < self.t1

    def jump_table(self, insn):
        """Targets of `jmp [reg*4 + table]`, or None when the table is not in .text."""
        op = insn.operands[0]
        if op.type != X86_OP_MEM or op.mem.index == X86_REG_INVALID or op.mem.scale != 4:
            return None
        base = op.mem.disp & 0xFFFFFFFF
        if op.mem.base != X86_REG_INVALID or not self.in_text(base):
            return None

        def valid(slot):
            if not self.t0 <= slot <= self.t1 - 4:
                return None
            v = self.pe.u32(slot)
            return v if self.in_text(v) and abs(v - insn.address) < 0x8000 and self.insn(v) else None

        targets, end = set(), base
        while (v := valid(end)) is not None and (end - base) < 4096:
            targets.add(v)
            end += 4
        # The C runtime's memcpy indexes its tables with negative values.
        start = base
        while (base - start) < 32 and (v := valid(start - 4)) is not None:
            targets.add(v)
            start -= 4
        if end > start:
            self.table_bytes[start] = max(end, self.table_bytes.get(start, 0))
        return sorted(targets)

    # -- one function -------------------------------------------------------
    def explore(self, entry):
        f = Function(entry)
        f.leaders.add(entry)
        work = [entry]
        while work:
            va = work.pop()
            while va not in f.insns:
                if va != entry and va in self.strong:
                    f.tails.add(va)
                    f.leaders.add(va)
                    break
                i = self.insn(va)
                if i is None or i.mnemonic in PRIVILEGED:
                    f.bad.append(va)
                    f.leaders.add(va)
                    break
                f.insns[va] = i
                m, nxt = i.mnemonic, va + i.size
                if m in JCC:
                    t = i.operands[0].imm & 0xFFFFFFFF
                    f.leaders.update((t, nxt))
                    work.append(t)
                elif m == "jmp":
                    op = i.operands[0]
                    if op.type == X86_OP_IMM:
                        t = op.imm & 0xFFFFFFFF
                        f.leaders.add(t)
                        work.append(t)
                    else:
                        tab = self.jump_table(i)
                        if tab is not None:
                            f.tables[va] = tab
                            f.leaders.update(tab)
                            work.extend(tab)
                    break
                elif m == "ret":
                    break
                elif m == "call" and i.operands[0].type == X86_OP_IMM:
                    f.calls.add(i.operands[0].imm & 0xFFFFFFFF)
                elif m == "int3":
                    break
                va = nxt
        return f

    # -- whole program ------------------------------------------------------
    def plausible_start(self, va):
        if not self.in_text(va) or self.insn(va) is None:
            return False
        if va % 16 == 0:
            return True
        o = va - self.pe.base
        prev = self.pe.image[o - 3:o]
        return prev[2] in (0x90, 0xCC, 0xC3) or (prev[0] == 0xC2 and prev[2] == 0)

    def pointer_candidates(self):
        img, base = self.pe.image, self.pe.base
        out = set()
        for s in self.pe.sections:
            if s.executable or s.name == ".rsrc":
                continue
            a = s.va - base
            for o in range(a, a + min(s.rawsize, s.vsize) - 3, 4):
                v = int.from_bytes(img[o:o + 4], "little")
                if self.plausible_start(v):
                    out.add(v)
        return out

    def discover(self):
        work = list(self.strong)
        seen = set()

        def drain():
            while work:
                e = work.pop()
                if e in seen or not self.in_text(e):
                    continue
                seen.add(e)
                f = self.explore(e)
                self.funcs[e] = f
                for t in f.calls | f.tails:
                    if self.in_text(t):
                        self.strong.add(t)
                        work.append(t)
                for i in f.insns.values():
                    for op in i.operands:
                        if op.type == X86_OP_IMM and i.mnemonic not in JCC and i.mnemonic not in ("jmp", "call"):
                            v = op.imm & 0xFFFFFFFF
                            if self.in_text(v) and self.plausible_start(v):
                                self.weak.add(v)
                                work.append(v)

        drain()
        n0 = len(self.funcs)
        ptrs = self.pointer_candidates()
        self.weak |= ptrs
        work.extend(ptrs)
        drain()
        n1 = len(self.funcs)
        # Anything left between known functions that looks like code.
        for _ in range(8):
            gaps = [g for g in self.gaps() if g not in seen]
            fresh = []
            for g in gaps:
                f = self.explore(g)
                if not f.bad and len(f.insns) >= 2:
                    fresh.append(g)
            if not fresh:
                break
            self.weak.update(fresh)
            work.extend(fresh)
            drain()
        self.log(f"  functions: {n0} by direct call, {n1 - n0} by pointer, {len(self.funcs) - n1} by gap scan")
        # Second pass: every strong entry is known now, so tail calls resolve the same way everywhere.
        self.funcs = {e: self.explore(e) for e in self.funcs}
        return self.funcs

    def covered(self):
        cov = bytearray(self.t1 - self.t0)
        for f in self.funcs.values():
            for a, i in f.insns.items():
                cov[a - self.t0:a - self.t0 + i.size] = b"\1" * i.size
        for a, e in self.table_bytes.items():
            cov[a - self.t0:e - self.t0] = b"\2" * (e - a)
        return cov

    def gaps(self):
        cov = bytes(self.covered())
        img = self.pe.image
        out = []
        for m in re.finditer(rb"\0+", cov):
            va = self.t0 + m.start()
            end = self.t0 + m.end()
            while va < end and img[va - self.pe.base] in (0x90, 0xCC):
                va += 1
            aligned = (va + 15) & ~15
            for cand in {va, aligned}:
                if cand < end and self.plausible_start(cand):
                    out.append(cand)
        return sorted(out)


def owner(sorted_entries, va):
    i = bisect_right(sorted_entries, va) - 1
    return sorted_entries[i] if i >= 0 else None
