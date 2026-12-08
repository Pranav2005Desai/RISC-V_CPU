#!/usr/bin/env python3
"""Check that the verification catches real pipeline bugs.

Each mutation injects one plausible hazard-logic bug into a copy of the RTL,
rebuilds the simulator and runs the random regression. A mutation is "killed"
if at least one program fails (trace mismatch, assertion or timeout).

usage: run_mutations.py [-n programs-per-mutant]
"""
import argparse
import os
import shutil
import subprocess
import sys

from common import ROOT

MUTATIONS = [
    ("no MEM/WB forwarding", "rtl/hazard_unit.sv",
     "return FWD_WB;", "return FWD_NONE;"),
    ("no EX/MEM forwarding", "rtl/hazard_unit.sv",
     "return FWD_MEM;", "return FWD_NONE;"),
    ("wrong forwarding priority", "rtl/hazard_unit.sv",
     "else if (mem_valid && mem_reg_write && mem_rd == rs)",
     "else if (mem_valid && mem_reg_write && mem_rd == rs && !(wb_valid && wb_reg_write && wb_rd == rs))"),
    ("no load-use stall", "rtl/hazard_unit.sv",
     "assign load_use = id_valid &&", "assign load_use = 1'b0 && id_valid &&"),
    ("no flush of ID/EX on redirect", "rtl/hazard_unit.sv",
     "      flush_id = 1'b1;\n      flush_ex = 1'b1;", "      flush_id = 1'b1;"),
    ("no register-file write-through", "rtl/regfile.sv",
     "else if (we && rd_addr == a)     return rd_data;", ""),
    ("x0 forwarded like a normal register", "rtl/hazard_unit.sv",
     "if (rs == 5'd0)\n      return FWD_NONE;\n    else ", ""),
    ("divider one iteration short", "rtl/muldiv.sv",
     "count    <= 6'd32;", "count    <= 6'd31;"),
]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("-n", type=int, default=30)
    args = ap.parse_args()

    killed = 0
    for name, path, old, new in MUTATIONS:
        work = os.path.join(ROOT, "build", "mutant")
        shutil.rmtree(work, ignore_errors=True)
        shutil.copytree(ROOT, work, ignore=shutil.ignore_patterns("build", ".git"))
        f = os.path.join(work, path)
        src = open(f).read()
        if old not in src:
            sys.exit(f"mutation '{name}': pattern not found in {path}")
        open(f, "w").write(src.replace(old, new, 1))

        b = subprocess.run(["make", "-C", work, "sim"], capture_output=True, text=True)
        if b.returncode:
            print(f"  ?     {name}: mutant does not build")
            continue
        r = subprocess.run([sys.executable, os.path.join(work, "scripts", "run_random.py"),
                            "-n", str(args.n)], capture_output=True, text=True)
        dead = r.returncode != 0
        killed += dead
        nfail = sum(1 for line in r.stdout.splitlines() if "FAIL" in line)
        print(f"  {'KILLED' if dead else 'SURVIVED':8} {name}"
              + (f"  ({nfail}/{args.n} programs failed)" if dead else ""))

    print(f"\n{killed}/{len(MUTATIONS)} mutations detected")
    sys.exit(0 if killed == len(MUTATIONS) else 1)


if __name__ == "__main__":
    main()
