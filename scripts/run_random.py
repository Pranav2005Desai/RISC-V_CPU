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
import random
import sys
from concurrent.futures import ProcessPoolExecutor

from common import ROOT, PREFIX, MARCH, sh, symbols, elf_to_hex, run_sim, read_perf
from gen_random import Gen
from iss import ISS

WORK = os.path.join(ROOT, "build", "random")
LINK = os.path.join(ROOT, "sw", "link.ld")


def one(seed, length, soc=False):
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
    iss = ISS(elf)
    if not iss.run(iss_trace):
        return seed, False, "ISS did not halt", {}

    syms = symbols(elf)
    extra = []
    if soc:
        # random memory latency and random stalls on every AXI channel;
        # memory is dumped after the cache flush and compared with the ISS
        lat = random.Random(seed).randint(1, 30)
        begin, end = syms["buf"], syms["buf_end"]
        dump = os.path.join(d, "mem.dump")
        extra = [f"+MEMLAT={lat}", "+MEMRAND", f"+MEMDUMP={dump}",
                 f"+DUMPBEGIN={begin:08x}", f"+DUMPEND={end:08x}"]
    ok, log = run_sim(hexf, syms["tohost"], trace=rtl_trace, perf=perf, extra=extra)
    if not ok:
        return seed, False, log.strip().splitlines()[-1] if log.strip() else "sim failed", {}

    exp = open(iss_trace).read().splitlines()
    got = open(rtl_trace).read().splitlines()
    for i, (e, g) in enumerate(zip(exp, got)):
        if e != g:
            return seed, False, f"retire #{i}: expected [{e}] got [{g}]", {}
    if len(exp) != len(got):
        return seed, False, f"retired {len(got)} instructions, expected {len(exp)}", {}
    if soc:
        want = iss.dump(begin, end)
        have = open(dump).read().split()
        for i, (w, h) in enumerate(zip(want, have)):
            if w != h:
                return seed, False, f"memory after flush differs at {begin + 4 * i:08x}: got {h} expected {w}", {}
        if len(want) != len(have):
            return seed, False, "memory dump length differs", {}
    return seed, True, f"{len(got)} instructions", read_perf(perf)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("-n", type=int, default=200)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--len", type=int, default=400)
    ap.add_argument("--soc", action="store_true", help="cached system: random memory timing + memory check")
    args = ap.parse_args()

    seeds = range(args.seed, args.seed + args.n)
    totals = {}
    fails = []
    with ProcessPoolExecutor() as pool:
        for seed, ok, msg, perf in pool.map(one, seeds, [args.len] * args.n, [args.soc] * args.n):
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
        if "dc_misses" in totals:
            print(f"  I-cache hits/misses  : {totals['ic_hits']} / {totals['ic_misses']}")
            print(f"  D-cache hits/misses  : {totals['dc_hits']} / {totals['dc_misses']}")
            print(f"  dirty write-backs    : {totals['dc_writebacks']}")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
