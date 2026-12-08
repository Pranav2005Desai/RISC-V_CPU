#!/usr/bin/env python3
"""Build the C benchmarks, check each against the reference model and report
CPI with a breakdown of where the lost cycles went.

usage: run_bench.py [--md results.md]
"""
import argparse
import glob
import os
import sys

from common import ROOT, PREFIX, MARCH, sh, symbols, elf_to_hex, run_sim, read_perf
from iss import ISS

SW = os.path.join(ROOT, "sw")
WORK = os.path.join(ROOT, "build", "bench")
CFLAGS = ["-O2", "-ffreestanding", "-fno-builtin", "-nostdlib", "-nostartfiles", "-static"]


def build(src):
    name = os.path.basename(src)[:-2]
    elf = os.path.join(WORK, name + ".elf")
    hexf = os.path.join(WORK, name + ".hex")
    sh([PREFIX + "gcc", *MARCH, *CFLAGS, "-T", os.path.join(SW, "link.ld"),
        os.path.join(SW, "crt0.S"), os.path.join(SW, "lib.c"), src, "-o", elf])
    elf_to_hex(elf, hexf)
    with open(elf + ".dump", "w") as f:
        f.write(sh([PREFIX + "objdump", "-d", elf]))
    return name, elf, hexf


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--md", help="write a markdown table here")
    ap.add_argument("--soc", action="store_true", help="cached system: add cache statistics")
    ap.add_argument("--memlat", type=int, default=20)
    args = ap.parse_args()
    os.makedirs(WORK, exist_ok=True)

    rows = []
    fails = 0
    for src in sorted(glob.glob(os.path.join(SW, "bench", "*.c"))):
        name, elf, hexf = build(src)
        iss_trace = os.path.join(WORK, name + ".iss.trace")
        rtl_trace = os.path.join(WORK, name + ".rtl.trace")
        perf_file = os.path.join(WORK, name + ".perf")
        ISS(elf).run(iss_trace)
        extra = [f"+MEMLAT={args.memlat}"] if args.soc else []
        ok, log = run_sim(hexf, symbols(elf)["tohost"], trace=rtl_trace, perf=perf_file,
                          max_cycles=20_000_000, extra=extra)
        match = ok and open(iss_trace).read() == open(rtl_trace).read()
        fails += not match
        p = read_perf(perf_file)
        rows.append((name, match, p))

    if args.soc:
        hdr = ("| Benchmark | Instructions | Cycles | CPI | I-misses | D-accesses | D-miss rate | "
               "Write-backs | I-stall | D-stall | Trace match |")
        sep = "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|:---:|"
    else:
        hdr = ("| Benchmark | Instructions | Cycles | CPI | Load-use | Branch/jump flush | "
               "Divider stall | Trace match |")
        sep = "|---|---:|---:|---:|---:|---:|---:|:---:|"
    lines = [hdr, sep]
    for name, match, p in rows:
        cpi = p["cycles"] / p["instret"]
        if args.soc:
            # every access ends with exactly one hit cycle (a miss is refilled, then hits)
            acc = p["dc_hits"]
            mr = 100.0 * p["dc_misses"] / acc if acc else 0.0
            lines.append(f"| {name} | {p['instret']} | {p['cycles']} | {cpi:.2f} | {p['ic_misses']} | "
                         f"{acc} | {mr:.1f}% | {p['dc_writebacks']} | {p['imem_stall']} | "
                         f"{p['dmem_stall']} | {'yes' if match else 'NO'} |")
        else:
            lines.append(f"| {name} | {p['instret']} | {p['cycles']} | {cpi:.2f} | "
                         f"{p['load_use']} | {2 * p['redirects']} | {p['div_stall']} | "
                         f"{'yes' if match else 'NO'} |")
    table = "\n".join(lines)
    print(table)
    print("\nStall columns are cycles lost. Each taken branch or jump costs 2 cycles."
          + (f" Memory first-beat latency {args.memlat} cycles." if args.soc else ""))
    if args.md:
        with open(args.md, "w") as f:
            f.write(table + "\n")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
