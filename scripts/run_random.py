#!/usr/bin/env python3
"""Random-program regression: RTL retire trace vs. reference model.

For each seed: generate a program, assemble it, run it on the ISS and on the
RTL, and compare the two retire traces instruction by instruction (PC,
encoding, destination register and value, store address, byte mask and data).
Hazard events from the performance counters are summed to show what the
regression actually exercised.

usage: run_random.py [-n N] [--seed S] [--len L] [--keep]
"""
import argparse
import os
import sys
from concurrent.futures import ProcessPoolExecutor

from common import ROOT, PREFIX, MARCH, sh, symbols, elf_to_hex, run_sim, read_perf
from gen_random import Gen
from iss import ISS

WORK = os.path.join(ROOT, "build", "random")
LINK = os.path.join(ROOT, "sw", "link.ld")


def one(seed, length):
    d = os.path.join(WORK, f"seed{seed}")
    os.makedirs(d, exist_ok=True)
    asm, elf, hexf = (os.path.join(d, "prog" + e) for e in (".S", ".elf", ".hex"))
    with open(asm, "w") as f:
        f.write(Gen(seed).program(length))
    sh([PREFIX + "gcc", *MARCH, "-nostdlib", "-nostartfiles", "-T", LINK, asm, "-o", elf])
    elf_to_hex(elf, hexf)

    iss_trace = os.path.join(d, "iss.trace")
    rtl_trace = os.path.join(d, "rtl.trace")
    perf = os.path.join(d, "perf.txt")
    if not ISS(elf).run(iss_trace):
        return seed, False, "ISS did not halt", {}

    ok, log = run_sim(hexf, symbols(elf)["tohost"], trace=rtl_trace, perf=perf)
    if not ok:
        return seed, False, log.strip().splitlines()[-1] if log.strip() else "sim failed", {}

    exp = open(iss_trace).read().splitlines()
    got = open(rtl_trace).read().splitlines()
    for i, (e, g) in enumerate(zip(exp, got)):
        if e != g:
            return seed, False, f"retire #{i}: expected [{e}] got [{g}]", {}
    if len(exp) != len(got):
        return seed, False, f"retired {len(got)} instructions, expected {len(exp)}", {}
    return seed, True, f"{len(got)} instructions", read_perf(perf)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("-n", type=int, default=200)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--len", type=int, default=400)
    args = ap.parse_args()

    seeds = range(args.seed, args.seed + args.n)
    totals = {}
    fails = []
    with ProcessPoolExecutor() as pool:
        for seed, ok, msg, perf in pool.map(one, seeds, [args.len] * args.n):
            if ok:
                for k, v in perf.items():
                    totals[k] = totals.get(k, 0) + v
            else:
                fails.append(seed)
                print(f"  FAIL seed {seed}: {msg}")

    print(f"\n{args.n - len(fails)}/{args.n} random programs matched the reference model")
    if totals:
        print(f"  instructions retired : {totals['instret']}")
        print(f"  cycles               : {totals['cycles']}")
        print(f"  EX/MEM forwards      : {totals['fwd_mem']}")
        print(f"  MEM/WB forwards      : {totals['fwd_wb']}")
        print(f"  load-use stalls      : {totals['load_use']}")
        print(f"  taken branch/jumps   : {totals['redirects']}")
        print(f"  divider stall cycles : {totals['div_stall']}")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
