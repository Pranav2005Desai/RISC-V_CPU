"""Shared helpers: toolchain calls, symbol lookup and simulator runs."""
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SIM = os.path.abspath(os.environ.get("SIM", os.path.join(ROOT, "build", "Vtb_top")))
PREFIX = os.environ.get("RISCV_PREFIX", "riscv64-unknown-elf-")
MARCH = ["-march=rv32im", "-mabi=ilp32"]


def sh(cmd, check=True):
    r = subprocess.run(cmd, capture_output=True, text=True)
    if check and r.returncode:
        sys.exit(f"command failed: {' '.join(cmd)}\n{r.stdout}{r.stderr}")
    return r.stdout


def symbols(elf):
    out = sh([PREFIX + "nm", elf])
    syms = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) == 3:
            syms[parts[2]] = int(parts[0], 16)
    return syms


def elf_to_hex(elf, hexfile, base=0x80000000):
    """Byte-wide hex for $readmemh, addresses relative to the memory base."""
    sh([PREFIX + "objcopy", "-O", "verilog", f"--change-addresses=-{base:#x}", elf, hexfile])


def run_sim(hexfile, tohost, trace=None, sig=None, perf=None, max_cycles=2_000_000, extra=()):
    args = [SIM, f"+HEX={hexfile}", f"+TOHOST={tohost:08x}", f"+MAXCYC={max_cycles}", *extra,
            *os.environ.get("SIM_ARGS", "").split()]
    if trace:
        args.append(f"+TRACE={trace}")
    if perf:
        args.append(f"+PERF={perf}")
    if sig:
        path, begin, end = sig
        args += [f"+SIG={path}", f"+BEGIN={begin:08x}", f"+END={end:08x}"]
    r = subprocess.run(args, capture_output=True, text=True)
    log = r.stdout + r.stderr
    ok = "HALT" in log and "FAIL" not in log and "SVA:" not in log \
        and "Assertion failed" not in log and r.returncode == 0
    return ok, log


def read_perf(path):
    perf = {}
    with open(path) as f:
        for line in f:
            k, v = line.split()
            perf[k] = int(v)
    return perf
