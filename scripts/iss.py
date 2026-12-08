#!/usr/bin/env python3
"""Instruction-set simulator for RV32IM, used as the reference model.

It executes an ELF and writes a retire trace in the same format as the RTL
testbench (one line per instruction):

    pc inst rd rd_wdata mem_addr wmask masked_wdata

so the two can be compared line by line. Written straight from the ISA spec,
independently of the RTL.
"""
import sys
from elftools.elf.elffile import ELFFile

MASK = 0xFFFF_FFFF


def sext(v, bits):
    v &= (1 << bits) - 1
    return v - (1 << bits) if v >> (bits - 1) else v


def s32(v):
    return sext(v, 32)


class ISS:
    def __init__(self, elf_path):
        self.mem = {}
        self.x = [0] * 32
        with open(elf_path, "rb") as f:
            elf = ELFFile(f)
            for seg in elf.iter_segments():
                if seg["p_type"] != "PT_LOAD":
                    continue
                data = seg.data()
                for i, b in enumerate(data):
                    self.mem[seg["p_paddr"] + i] = b
            self.pc = elf.header["e_entry"]
            symtab = elf.get_section_by_name(".symtab")
            self.syms = {s.name: s["st_value"] for s in symtab.iter_symbols()} if symtab else {}

    # memory
    def rd8(self, a):
        return self.mem.get(a & MASK, 0)

    def rd(self, a, n):
        return sum(self.rd8(a + i) << (8 * i) for i in range(n))

    def wr(self, a, v, n):
        for i in range(n):
            self.mem[(a + i) & MASK] = (v >> (8 * i)) & 0xFF

    def step(self):
        pc = self.pc
        inst = self.rd(pc, 4)
        op = inst & 0x7F
        rd = (inst >> 7) & 0x1F
        f3 = (inst >> 12) & 7
        rs1 = (inst >> 15) & 0x1F
        rs2 = (inst >> 20) & 0x1F
        f7 = inst >> 25
        a, b = self.x[rs1], self.x[rs2]

        imm_i = sext(inst >> 20, 12)
        imm_s = sext(((inst >> 25) << 5) | ((inst >> 7) & 0x1F), 12)
        imm_b = sext((((inst >> 31) & 1) << 12) | (((inst >> 7) & 1) << 11) |
                     (((inst >> 25) & 0x3F) << 5) | (((inst >> 8) & 0xF) << 1), 13)
        imm_u = inst & 0xFFFFF000
        imm_j = sext((((inst >> 31) & 1) << 20) | (((inst >> 12) & 0xFF) << 12) |
                     (((inst >> 20) & 1) << 11) | (((inst >> 21) & 0x3FF) << 1), 21)

        npc = (pc + 4) & MASK
        wb = None
        maddr, wmask, wdata = 0, 0, 0

        if op == 0x37:                                   # LUI
            wb = imm_u
        elif op == 0x17:                                 # AUIPC
            wb = pc + imm_u
        elif op == 0x6F:                                 # JAL
            wb = pc + 4
            npc = (pc + imm_j) & MASK
        elif op == 0x67:                                 # JALR
            wb = pc + 4
            npc = (a + imm_i) & MASK & ~1
        elif op == 0x63:                                 # branches
            taken = {0: a == b, 1: a != b, 4: s32(a) < s32(b), 5: s32(a) >= s32(b),
                     6: a < b, 7: a >= b}[f3]
            if taken:
                npc = (pc + imm_b) & MASK
        elif op == 0x03:                                 # loads
            maddr = (a + imm_i) & MASK
            n = {0: 1, 1: 2, 2: 4, 4: 1, 5: 2}[f3]
            v = self.rd(maddr, n)
            wb = sext(v, 8 * n) if f3 in (0, 1) else v
        elif op == 0x23:                                 # stores
            maddr = (a + imm_s) & MASK
            n = {0: 1, 1: 2, 2: 4}[f3]
            self.wr(maddr, b, n)
            off = maddr & 3
            wmask = ((1 << n) - 1) << off
            wdata = ((b & ((1 << (8 * n)) - 1)) << (8 * off)) & MASK
        elif op == 0x13:                                 # OP-IMM
            sh = imm_i & 0x1F
            wb = {0: a + imm_i,
                  1: a << sh,
                  2: int(s32(a) < imm_i),
                  3: int(a < (imm_i & MASK)),
                  4: a ^ imm_i,
                  5: (s32(a) >> sh) if (inst >> 30) & 1 else (a >> sh),
                  6: a | imm_i,
                  7: a & imm_i}[f3]
        elif op == 0x33 and f7 == 1:                     # RV32M
            wb = self.muldiv(f3, a, b)
        elif op == 0x33:                                 # OP
            sh = b & 0x1F
            wb = {0: (a - b) if f7 == 0x20 else (a + b),
                  1: a << sh,
                  2: int(s32(a) < s32(b)),
                  3: int(a < b),
                  4: a ^ b,
                  5: (s32(a) >> sh) if f7 == 0x20 else (a >> sh),
                  6: a | b,
                  7: a & b}[f3]
        elif op in (0x0F, 0x73):                         # FENCE, ECALL, EBREAK
            pass
        else:
            raise RuntimeError(f"illegal instruction {inst:08x} at {pc:08x}")

        wbv = 0
        if wb is not None and rd != 0:
            wbv = wb & MASK
            self.x[rd] = wbv
        rd_out = rd if wb is not None else 0
        self.pc = npc
        return (f"{pc:08x} {inst:08x} {rd_out} {wbv:08x} "
                f"{maddr:08x} {wmask:1x} {wdata:08x}"), (op == 0x23 and maddr & ~3) == (
                    self.syms.get("tohost", -1) & ~3)

    @staticmethod
    def muldiv(f3, a, b):
        sa, sb = s32(a), s32(b)
        if f3 == 0:
            return sa * sb
        if f3 == 1:
            return (sa * sb) >> 32
        if f3 == 2:
            return (sa * b) >> 32
        if f3 == 3:
            return (a * b) >> 32
        if f3 == 4:                                     # DIV
            if b == 0:
                return MASK
            if sa == -(1 << 31) and sb == -1:
                return a
            q = abs(sa) // abs(sb)
            return -q if (sa < 0) != (sb < 0) else q
        if f3 == 5:                                     # DIVU
            return MASK if b == 0 else a // b
        if f3 == 6:                                     # REM
            if b == 0:
                return a
            if sa == -(1 << 31) and sb == -1:
                return 0
            r = abs(sa) % abs(sb)
            return -r if sa < 0 else r
        return a if b == 0 else a % b                   # REMU

    def dump(self, begin, end):
        """Memory words in [begin, end), one hex word per line (as the testbench dumps)."""
        return [f"{self.rd(a, 4):08x}" for a in range(begin, end, 4)]

    def run(self, trace_path, max_steps=2_000_000):
        with open(trace_path, "w") as f:
            for _ in range(max_steps):
                line, halt = self.step()
                f.write(line + "\n")
                if halt:
                    return True
        return False


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("usage: iss.py <elf> <trace-out>")
    ok = ISS(sys.argv[1]).run(sys.argv[2])
    sys.exit(0 if ok else 1)
