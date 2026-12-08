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


# Bugs in the cache / memory-stall logic, checked on the cached system with
# random memory timing (trace vs. ISS and memory contents after flush).
SOC_MUTATIONS = [
    ("store hit does not set the dirty bit", "rtl/cache.sv",
     "              dirty[idx][hit_way] <= 1'b1;", ""),
    ("write-back goes to the new line's address", "rtl/cache.sv",
     "assign m_awaddr  = {tags[wb_idx][wb_way], wb_idx, {OFF_W{1'b0}}};",
     "assign m_awaddr  = {m_tag, wb_idx, {OFF_W{1'b0}}};"),
    ("dirty victim dropped without write-back", "rtl/cache.sv",
     "state  <= (WRITABLE && valid[idx][victim] && dirty[idx][victim]) ? WB_AW : RF_AR;",
     "state  <= RF_AR;"),
    ("refill writes each beat one word late", "rtl/cache.sv",
     "data[m_idx][m_way][beat] <= m_rdata;", "data[m_idx][m_way][beat + 1'b1] <= m_rdata;"),
    ("flush skips the last set", "rtl/cache.sv",
     "if (f_set == IDX_W'(SETS - 1)) begin", "if (f_set == IDX_W'(SETS - 2)) begin"),
    # Equivalent: the data cache only accepts R beats in RF_R, which it can
    # only reach once its own AR has been granted, so stray RVALIDs during an
    # instruction refill are never consumed.
    ("arbiter shows I-cache read data to the D-cache too (equivalent)", "rtl/axi_rd_arbiter.sv",
     "assign m1_rvalid = (state == DATA) &&  grant && s_rvalid;",
     "assign m1_rvalid = (state == DATA) && s_rvalid;"),
    ("arbiter takes RREADY from the D-cache only", "rtl/axi_rd_arbiter.sv",
     "assign s_rready  = (state == DATA) && (grant ? m1_rready : m0_rready);",
     "assign s_rready  = (state == DATA) && m1_rready;"),
    ("instruction retired twice during a memory stall", "rtl/rv32_core.sv",
     "assign ret_valid      = mem_wb.valid && wb_fresh;", "assign ret_valid      = mem_wb.valid;"),
    ("fetch uses the instruction before the I-cache is ready", "rtl/rv32_core.sv",
     "    else if (!imem_ready) begin\n      if_id <= '{valid: 1'b0, pc: '0, inst: NOP};   // fetch miss: bubble\n    end\n",
     ""),
    # Equivalent: a freeze can only begin in the divide's first EX cycle (MEM
    # holds bubbles afterwards), and everything it reads is frozen with it, so
    # a divide that runs on and restarts produces the same result, later.
    ("divider keeps running while the pipeline is frozen (equivalent)", "rtl/muldiv.sv",
     "    else if (hold) begin\n", "    else if (1'b0) begin\n"),
    ("ID/EX not held during a memory stall", "rtl/rv32_core.sv",
     "      id_ex.ctrl <= CTRL_NOP;\n    end\n    else if (freeze) begin\n      // hold\n    end\n",
     "      id_ex.ctrl <= CTRL_NOP;\n    end\n"),
    ("EX/MEM not held during a memory stall", "rtl/rv32_core.sv",
     "      ex_mem <= '0;\n    end\n    else if (freeze) begin\n      // hold\n    end\n",
     "      ex_mem <= '0;\n    end\n"),
]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("-n", type=int, default=30)
    ap.add_argument("--soc", action="store_true", help="cache / memory-stall mutations")
    args = ap.parse_args()

    muts = SOC_MUTATIONS if args.soc else MUTATIONS
    killed = 0
    for name, path, old, new in muts:
        work = os.path.join(ROOT, "build", "mutant")
        shutil.rmtree(work, ignore_errors=True)
        shutil.copytree(ROOT, work, ignore=shutil.ignore_patterns("build", ".git"))
        f = os.path.join(work, path)
        src = open(f).read()
        if old not in src:
            sys.exit(f"mutation '{name}': pattern not found in {path}")
        open(f, "w").write(src.replace(old, new, 1))

        b = subprocess.run(["make", "-C", work, "soc" if args.soc else "sim"],
                           capture_output=True, text=True)
        if b.returncode:
            print(f"  ?     {name}: mutant does not build")
            continue
        env = dict(os.environ)
        cmd = [sys.executable, os.path.join(work, "scripts", "run_random.py"), "-n", str(args.n)]
        if args.soc:
            env["SIM"] = os.path.join(work, "build", "Vtb_soc")
            cmd.append("--soc")
        else:
            env.pop("SIM", None)
        r = subprocess.run(cmd, capture_output=True, text=True, env=env)
        dead = r.returncode != 0
        equivalent = "(equivalent)" in name
        killed += dead or equivalent
        nfail = sum(1 for line in r.stdout.splitlines() if "FAIL" in line)
        status = "KILLED" if dead else ("EQUIV" if equivalent else "SURVIVED")
        print(f"  {status:8} {name}"
              + (f"  ({nfail}/{args.n} programs failed)" if dead else ""))

    n_eq = sum("(equivalent)" in m[0] for m in muts)
    print(f"\n{killed - n_eq}/{len(muts) - n_eq} non-equivalent mutations detected"
          + (f" ({n_eq} equivalent)" if n_eq else ""))
    sys.exit(0 if killed == len(muts) else 1)


if __name__ == "__main__":
    main()
