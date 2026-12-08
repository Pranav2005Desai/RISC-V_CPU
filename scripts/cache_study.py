#!/usr/bin/env python3
"""Data-cache design-space sweep.

Builds the cached system for each configuration, runs the C benchmarks with a
fixed memory latency and reports D-cache miss rate, memory traffic and CPI.
Three sweeps around a 4 KiB, 2-way, 16-byte-line baseline:
capacity, associativity and line size. Every run is also checked against the
ISS trace, so a configuration that breaks the design shows up as a failure.

usage: cache_study.py [--memlat 20] [--md docs/cache_study.md]
"""
import argparse
import os
import subprocess
import sys

from common import ROOT, PREFIX, MARCH, sh, symbols, read_perf
import common
from iss import ISS
import run_bench

BENCH = ["crc32", "sort", "matmul", "matmul32", "stream"]

# (label, D_SETS, D_WAYS, D_LINE words)
SIZE = [("1 KiB", 32, 2, 4), ("2 KiB", 64, 2, 4), ("4 KiB", 128, 2, 4),
        ("8 KiB", 256, 2, 4), ("16 KiB", 512, 2, 4)]
WAYS = [("direct-mapped", 256, 1, 4), ("2-way", 128, 2, 4),
        ("4-way", 64, 4, 4), ("8-way", 32, 8, 4)]
LINE = [("16 B", 128, 2, 4), ("32 B", 64, 2, 8), ("64 B", 32, 2, 16)]


def build(sets, ways, line):
    sim = os.path.join(ROOT, "build", "study", f"s{sets}_w{ways}_l{line}", "Vtb_soc")
    if not os.path.exists(sim):
        subprocess.run(["make", "-C", ROOT, "soc", f"SOC_SIM={sim}",
                        f"D_SETS={sets}", f"D_WAYS={ways}", f"D_LINE={line}"],
                       check=True, capture_output=True)
    return sim


def run_cfg(sim, memlat, elfs):
    common.SIM = sim
    out = {}
    for name, (elf, hexf, iss_trace) in elfs.items():
        d = os.path.dirname(sim)
        trace, perf = os.path.join(d, name + ".trace"), os.path.join(d, name + ".perf")
        ok, log = common.run_sim(hexf, symbols(elf)["tohost"], trace=trace, perf=perf,
                                 max_cycles=50_000_000, extra=[f"+MEMLAT={memlat}"])
        match = ok and open(trace).read() == open(iss_trace).read()
        out[name] = (match, read_perf(perf))
    return out


def table(title, cfgs, memlat, elfs, line_words_of):
    lines = [f"### {title}", "",
             "| Config | " + " | ".join(f"{b} miss% / CPI" for b in BENCH) + " | Traffic (KiB) |",
             "|---|" + "---:|" * (len(BENCH) + 1)]
    ok_all = True
    for label, sets, ways, line in cfgs:
        res = run_cfg(build(sets, ways, line), memlat, elfs)
        cells = []
        traffic = 0
        for b in BENCH:
            match, p = res[b]
            ok_all &= match
            mr = 100.0 * p["dc_misses"] / max(p["dc_hits"], 1)
            cpi = p["cycles"] / p["instret"]
            traffic += (p["dc_misses"] + p["dc_writebacks"]) * line * 4
            cells.append(f"{mr:.1f} / {cpi:.2f}" + ("" if match else " **FAIL**"))
        lines.append(f"| {label} | " + " | ".join(cells) + f" | {traffic / 1024:.0f} |")
        print(lines[-1], flush=True)
    return lines, ok_all


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--memlat", type=int, default=20)
    ap.add_argument("--md", default=os.path.join(ROOT, "build", "cache_study.md"))
    args = ap.parse_args()

    # build the benchmarks once and get the reference traces
    os.makedirs(run_bench.WORK, exist_ok=True)
    elfs = {}
    for b in BENCH:
        name, elf, hexf = run_bench.build(os.path.join(ROOT, "sw", "bench", b + ".c"))
        iss_trace = os.path.join(run_bench.WORK, name + ".iss.trace")
        ISS(elf).run(iss_trace, 50_000_000)
        elfs[name] = (elf, hexf, iss_trace)

    out = [f"Memory first-beat latency {args.memlat} cycles, then 1 word per cycle. "
           "I-cache fixed at 2 KiB, 2-way, 16 B lines. Each cell: D-cache miss rate / CPI. "
           "Traffic: bytes moved between the D-cache and memory (refills + write-backs), "
           "all five benchmarks.", ""]
    ok = True
    for title, cfgs in [("Capacity (2-way, 16 B lines)", SIZE),
                        ("Associativity (4 KiB, 16 B lines)", WAYS),
                        ("Line size (4 KiB, 2-way)", LINE)]:
        lines, good = table(title, cfgs, args.memlat, elfs, None)
        out += lines + [""]
        ok &= good
    with open(args.md, "w") as f:
        f.write("\n".join(out))
    print(f"\nwritten to {args.md}")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
