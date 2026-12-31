#!/usr/bin/env python3
"""Static recompiler: turns the user's own LeonU.exe / ClaireU.exe into C source.

    recomp.py <exe> <prefix> <output dir>

Nothing it writes may be redistributed: the output is a translation of a
copyrighted program and is meant to stay on the machine that produced it.
"""
import argparse
import hashlib
import json
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from discover import Program  # noqa: E402
from emit import Emitter      # noqa: E402
from pefile32 import PE32     # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parents[2]
BANNER = "// Generated from your own copy of the game by tools/recomp. Do not distribute.\n"


def write_if_changed(path, text):
    """Leaves unchanged files alone so incremental builds stay incremental."""
    if not path.exists() or path.read_text() != text:
        path.write_text(text)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("exe", type=pathlib.Path)
    ap.add_argument("prefix", choices=["leon", "claire"])
    ap.add_argument("out", type=pathlib.Path)
    ap.add_argument("--files", type=int, default=48, help="number of C files to split the code into")
    ap.add_argument("-v", "--verbose", action="store_true", help="also list problems in unreached code")
    a = ap.parse_args()

    pe = PE32(a.exe)
    sha = hashlib.sha256(pe.data).hexdigest()
    print(f"{a.exe.name}: entry 0x{pe.entry:X}, sha256 {sha[:16]}…")
    known = json.loads((ROOT / "config/hooks.json").read_text()).get(sha)
    if not known:
        print("  warning: this executable is not a tested release; continuing without release-specific fixes")
    hooks = {int(k, 16): v for k, v in known["hooks"].items()} if known else {}
    prog = Program(pe, extra_entries=hooks)
    prog.discover()
    em = Emitter(prog, a.prefix, hooks)
    a.out.mkdir(parents=True, exist_ok=True)

    entries = sorted(prog.funcs)
    write_if_changed(a.out / f"{a.prefix}_functions.h", BANNER + '#pragma once\n#include "recomp.h"\n' +
                     "".join(f"void {em.name(e)}(CPU *c);\n" for e in entries))
    total = sum(len(prog.funcs[e].insns) for e in entries)
    chunks, cur, size = [], [], 0
    for e in entries:
        cur.append(e)
        size += len(prog.funcs[e].insns)
        if size >= total / a.files:
            chunks.append(cur)
            cur, size = [], 0
    if cur:
        chunks.append(cur)
    names = set()
    for k, chunk in enumerate(chunks):
        p = a.out / f"{a.prefix}_{k:03d}.c"
        names.add(p.name)
        write_if_changed(p, BANNER + f'#include "{a.prefix}_functions.h"\n\n' +
                         "\n".join(em.function(prog.funcs[e]) for e in chunk))

    table = "".join(f"    {{0x{e:X}u, {em.name(e)}}},\n" for e in entries)
    p = a.out / f"{a.prefix}_module.c"
    names.add(p.name)
    write_if_changed(p, BANNER + f"""#include "{a.prefix}_functions.h"

static const FnEntry fns[] = {{
{table}}};
static u16 index_[0x{prog.t1 - prog.t0:X}];

const Module {a.prefix}_module = {{
    "{a.prefix}", "{sha}",
    0x{pe.base:X}u, 0x{pe.image_size:X}u, 0x{pe.entry:X}u, 0x{prog.t0:X}u, 0x{prog.t1:X}u,
    fns, sizeof fns / sizeof fns[0], index_,
}};
""")
    for old in a.out.glob(f"{a.prefix}_*.c"):
        if old.name not in names:
            old.unlink()

    real = {e: v for e, v in em.unimplemented.items() if e in prog.strong}
    print(f"  {len(entries)} functions, {total} instructions, {len(chunks)} files")
    print(f"  flags cross {len(em.flag_calls)} calls, {len(em.flag_import)} functions read caller flags")
    print(f"  unsupported instructions: {sum(map(len, real.values()))} in reachable code, "
          f"{sum(map(len, em.unimplemented.values()))} in total")
    for e, v in sorted((em.unimplemented if a.verbose else real).items()):
        print(f"    0x{e:X}{'' if e in prog.strong else ' (address only)'}: {len(v)}: {'; '.join(v[:3])}")


if __name__ == "__main__":
    main()
