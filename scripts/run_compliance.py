#!/usr/bin/env python3
"""Run riscv-arch-test (v2.7.4, which ships reference signatures) on the core.

usage: run_compliance.py <path-to-riscv-arch-test> [suite ...]   (default: I M)

Each test is assembled, run on the RTL until it writes `tohost`, and its
signature region is compared word by word with the reference output.
"""
import glob
import os
import re
import sys

from common import ROOT, PREFIX, MARCH, sh, symbols, elf_to_hex, run_sim

HERE = os.path.join(ROOT, "compliance")
WORK = os.path.join(ROOT, "build", "compliance")


def build(src, env, out):
    name = os.path.basename(src)[:-2]
    pre = os.path.join(out, name + ".s")
    elf = os.path.join(out, name + ".elf")
    hexf = os.path.join(out, name + ".hex")
    sh([PREFIX + "gcc", "-E", "-DXLEN=32", "-DTEST_CASE_1=True",
        "-I", env, "-I", HERE, src, "-o", pre])
    # Newer binutils reject `la x0, sym` (jalr-01 uses it with rd = x0).
    # With rd = x0 it is a no-op pair, so emit those two instructions directly.
    asm = re.sub(r"\bla\s+x0\s*,[^;\n]*", "auipc x0, 0; addi x0, x0, 0", open(pre).read())
    open(pre, "w").write(asm)
    sh([PREFIX + "gcc", *MARCH, "-static", "-mcmodel=medany", "-nostdlib", "-nostartfiles",
        "-T", os.path.join(HERE, "link.ld"), pre, "-o", elf])
    elf_to_hex(elf, hexf)
    with open(elf + ".dump", "w") as f:
        f.write(sh([PREFIX + "objdump", "-d", elf]))
    return name, elf, hexf


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    at = os.path.abspath(sys.argv[1])
    suites = sys.argv[2:] or ["I", "M"]
    env = os.path.join(at, "riscv-test-suite", "env")

    total = fails = 0
    for suite in suites:
        d = os.path.join(at, "riscv-test-suite", "rv32i_m", suite)
        out = os.path.join(WORK, suite)
        os.makedirs(out, exist_ok=True)
        print(f"== rv32i_m/{suite}")
        for src in sorted(glob.glob(os.path.join(d, "src", "*.S"))):
            name, elf, hexf = build(src, env, out)
            ref = os.path.join(d, "references", name + ".reference_output")
            sig = os.path.join(out, name + ".signature")
            s = symbols(elf)
            ok, log = run_sim(hexf, s["tohost"],
                              sig=(sig, s["begin_signature"], s["end_signature"]))
            got = open(sig).read().split() if os.path.exists(sig) else []
            exp = open(ref).read().split()
            detail = ""
            if ok and got != exp:
                ok = False
                bad = [i for i, (g, e) in enumerate(zip(got, exp)) if g != e]
                if bad:
                    detail = f"{len(bad)} word(s) differ, first at +{4 * bad[0]:#x}"
                else:
                    detail = f"length {len(got)} vs {len(exp)}"
            elif not ok:
                detail = log.strip().splitlines()[-1] if log.strip() else "no output"
            total += 1
            fails += not ok
            print(f"  {'PASS' if ok else 'FAIL'}  {name:<16} {len(exp):4d} words  {detail}")

    print(f"\n{total - fails}/{total} tests passed")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
