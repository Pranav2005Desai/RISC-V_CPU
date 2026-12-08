#!/usr/bin/env python3
"""Random RV32IM program generator aimed at the pipeline's hazard logic.

The programs draw on a small register pool so that most instructions depend
on one of the previous few, which exercises forwarding from EX/MEM and MEM/WB,
load-use stalls, branch/jump flushes and divider stalls in many combinations.
Operands are seeded with corner values (0, -1, INT_MIN, INT_MAX, 1) so the
multiply/divide special cases come up often.

Control flow is forward-only, except for short counted loops, so every
program terminates. The program ends by storing to `tohost`.

usage: gen_random.py <seed> <out.S> [num_instructions]
"""
import random
import sys

POOL = [f"x{i}" for i in range(1, 9)]     # x1..x8: random data registers
BASE = "x30"                               # data buffer pointer
ALIAS = ["x26", "x27", "x28"]              # buf + 2, 4 and 8 KiB: the 4 and 8 KiB bases
                                           # alias buf's cache sets (conflict misses,
                                           # evictions); with offsets up to 2 KiB the
                                           # bases together touch every set of a cache
                                           # with up to 4 KiB per way
REGION = 12288                             # bytes reserved after buf
TMP = "x31"                                # used for JALR address
LOOP = "x29"                               # loop counter
CORNER = [0, 1, 0xFFFFFFFF, 0x80000000, 0x7FFFFFFF, 2, 0xFFFFFFFE, 0x80000001]

R_OPS = ["add", "sub", "sll", "slt", "sltu", "xor", "srl", "sra", "or", "and"]
I_OPS = ["addi", "slti", "sltiu", "xori", "ori", "andi"]
SH_OPS = ["slli", "srli", "srai"]
M_OPS = ["mul", "mulh", "mulhsu", "mulhu", "div", "divu", "rem", "remu"]
LOADS = [("lw", 4), ("lh", 2), ("lhu", 2), ("lb", 1), ("lbu", 1)]
STORES = [("sw", 4), ("sh", 2), ("sb", 1)]
BRANCHES = ["beq", "bne", "blt", "bge", "bltu", "bgeu"]


class Gen:
    def __init__(self, seed):
        self.r = random.Random(seed)
        self.lines = []
        self.label = 0

    def reg(self):
        # x0 now and then, as both destination (write must be dropped) and
        # source (must read zero, never a forwarded value)
        if self.r.random() < 0.05:
            return "x0"
        return self.r.choice(POOL)

    def emit(self, s):
        self.lines.append("    " + s)

    def new_label(self):
        self.label += 1
        return f"L{self.label}"

    def value(self):
        if self.r.random() < 0.4:
            return self.r.choice(CORNER)
        return self.r.getrandbits(32)

    def li(self, rd, v):
        v &= 0xFFFFFFFF
        self.emit(f"li {rd}, {v - (1 << 32) if v >> 31 else v}")

    def mem_off(self, size):
        # mostly a small hot region (reuse, hits); sometimes anywhere in 2 KiB
        hi = 256 if self.r.random() < 0.6 else 2048
        return self.r.randrange(0, hi, size)

    def base(self):
        return self.r.choice([BASE, BASE] + ALIAS)

    # one straight-line instruction (no control flow)
    def simple(self):
        k = self.r.choices(
            ["r", "i", "sh", "lui", "auipc", "m", "load", "store", "loaduse", "li"],
            weights=[20, 14, 6, 3, 2, 14, 10, 10, 8, 3])[0]
        if k == "r":
            self.emit(f"{self.r.choice(R_OPS)} {self.reg()}, {self.reg()}, {self.reg()}")
        elif k == "i":
            self.emit(f"{self.r.choice(I_OPS)} {self.reg()}, {self.reg()}, "
                      f"{self.r.randint(-2048, 2047)}")
        elif k == "sh":
            self.emit(f"{self.r.choice(SH_OPS)} {self.reg()}, {self.reg()}, {self.r.randint(0, 31)}")
        elif k == "lui":
            self.emit(f"lui {self.reg()}, {self.r.getrandbits(20)}")
        elif k == "auipc":
            self.emit(f"auipc {self.reg()}, {self.r.getrandbits(20)}")
        elif k == "m":
            self.emit(f"{self.r.choice(M_OPS)} {self.reg()}, {self.reg()}, {self.reg()}")
        elif k == "load":
            op, n = self.r.choice(LOADS)
            self.emit(f"{op} {self.reg()}, {self.mem_off(n)}({self.base()})")
        elif k == "store":
            op, n = self.r.choice(STORES)
            self.emit(f"{op} {self.reg()}, {self.mem_off(n)}({self.base()})")
        elif k == "loaduse":
            # load immediately followed by a consumer of the loaded register
            op, n = self.r.choice(LOADS)
            rd = self.reg()
            self.emit(f"{op} {rd}, {self.mem_off(n)}({self.base()})")
            if self.r.random() < 0.3:
                sop, sn = self.r.choice(STORES)
                self.emit(f"{sop} {rd}, {self.mem_off(sn)}({self.base()})")   # load -> store data
            else:
                self.emit(f"{self.r.choice(R_OPS + M_OPS)} {self.reg()}, {rd}, {self.reg()}")
        else:
            self.li(self.reg(), self.value())

    def control(self):
        k = self.r.choice(["branch", "jal", "jalr"])
        if k == "branch":
            lbl = self.new_label()
            self.emit(f"{self.r.choice(BRANCHES)} {self.reg()}, {self.reg()}, {lbl}")
            for _ in range(self.r.randint(0, 3)):
                self.simple()
            self.lines.append(f"{lbl}:")
        elif k == "jal":
            lbl = self.new_label()
            self.emit(f"jal {self.reg()}, {lbl}")
            for _ in range(self.r.randint(0, 2)):
                self.simple()
            self.lines.append(f"{lbl}:")
        else:
            # auipc/jalr pair that skips the next instruction
            self.emit(f"auipc {TMP}, 0")
            self.emit(f"jalr {self.reg()}, 12({TMP})")
            self.simple()

    def loop(self):
        top = self.new_label()
        self.emit(f"li {LOOP}, {self.r.randint(2, 6)}")
        self.lines.append(f"{top}:")
        for _ in range(self.r.randint(2, 6)):
            self.simple()
        self.emit(f"addi {LOOP}, {LOOP}, -1")
        self.emit(f"bnez {LOOP}, {top}")

    def program(self, n):
        self.lines += [".section .text.init", ".globl _start", "_start:"]
        self.emit(f"la {BASE}, buf")
        for reg, off in zip(ALIAS, (2048, 4096, 8192)):
            self.emit(f"li {reg}, {off}")
            self.emit(f"add {reg}, {reg}, {BASE}")
        for r in POOL:
            self.li(r, self.value())
        count = 0
        while count < n:
            p = self.r.random()
            if p < 0.12:
                self.control()
            elif p < 0.15:
                self.loop()
            else:
                self.simple()
            count += 1
        # make the final register values visible in memory too
        for i, r in enumerate(POOL):
            self.emit(f"sw {r}, {256 + 4 * i}({BASE})")
        self.lines += [
            "    li x1, 1",
            "halt:",
            "    la x2, tohost",
            "    sw x1, 0(x2)",
            "    j halt",
            "",
            ".section .data",
            ".align 4",
            "buf:",
        ]
        for _ in range(72):
            self.lines.append(f"    .word {self.value():#010x}")
        self.lines.append(f"    .space {REGION}")
        self.lines.append(".globl buf_end")
        self.lines.append("buf_end:")
        self.lines += [
            "",
            ".section .tohost, \"aw\", @progbits",
            ".align 6",
            ".globl tohost",
            "tohost: .word 0",
            "",
        ]
        return "\n".join(self.lines)


if __name__ == "__main__":
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    n = int(sys.argv[3]) if len(sys.argv) > 3 else 400
    with open(sys.argv[2], "w") as f:
        f.write(Gen(int(sys.argv[1])).program(n))
