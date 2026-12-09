# RV32IM 5-Stage Pipelined RISC-V Core

A classic in-order 5-stage RISC-V pipeline (IF, ID, EX, MEM, WB) implementing
RV32IM, written in SystemVerilog and verified with Verilator.

L1 instruction and data caches with an AXI4 memory interface are in development on the [`l1-caches`](https://github.com/Pranav2005Desai/RISC-V_CPU/tree/l1-caches) branch.

- Full forwarding (EX/MEM and MEM/WB into EX) plus register-file write-through
- Hazard unit: 1-cycle load-use stall, 2-cycle flush on taken branches and jumps
- RV32M: single-cycle multiplier, 32-iteration restoring divider that stalls the pipeline
- Passes all 46 `riscv-arch-test` RV32I and RV32M compliance tests
- 1000 random hazard-dense programs (812k instructions) match a reference ISS instruction for instruction
- 8/8 injected hazard-logic bugs caught by the regression (mutation check)
- SystemVerilog assertions on pipeline-control invariants
- Lint-clean under `verilator -Wall`

## Microarchitecture

```
  +----+  IF/ID  +----+  ID/EX  +----+  EX/MEM  +-----+  MEM/WB  +----+
  | IF |-------->| ID |-------->| EX |--------->| MEM |--------->| WB |
  +----+         +----+         +----+          +-----+          +----+
    ^              ^             ^  ^              |                |
    |              |             |  +-- fwd -------+                |
    |              |             +----- fwd ------------------------+
    |              +------------------- regfile write-through ------+
    +---- redirect (taken branch, JAL, JALR) from EX

  hazard unit: forwarding select, load-use stall, divider stall, flushes
```

| Stage | Work |
|---|---|
| IF  | PC register, instruction fetch, next-PC select (PC+4, hold, redirect target) |
| ID  | Decode to a control struct, immediate generation, register read |
| EX  | Operand forwarding, ALU, branch compare, target calculation, multiply/divide |
| MEM | Load/store alignment, byte enables, sign/zero extension |
| WB  | Register write, retire port, performance counters |

### Hazard handling

| Hazard | Detected | Resolution | Cost |
|---|---|---|---|
| RAW, distance 1 | EX/MEM rd = EX rs | Forward EX/MEM result | 0 |
| RAW, distance 2 | MEM/WB rd = EX rs | Forward MEM/WB value | 0 |
| RAW, distance 3 | WB rd = ID rs | Register-file write-through | 0 |
| Load-use | Load in EX, ID reads its rd | Hold PC and IF/ID, bubble into EX | 1 cycle |
| Control | Taken branch / JAL / JALR in EX | Redirect PC, flush IF/ID and ID/EX | 2 cycles |
| Divide | Divider busy | Hold PC, IF/ID, ID/EX, bubble into MEM | 33 cycles |

Details that matter:

- **Forwarding priority goes to the younger producer.** If both EX/MEM and MEM/WB write the same register, EX/MEM wins.
- **x0 is never forwarded.** An instruction writing x0 must not leak a value to a reader of x0.
- **No false load-use stalls.** The decoder marks whether an instruction actually reads rs1/rs2 (`uses_rs1`, `uses_rs2`), so LUI, JAL and AUIPC never stall on garbage register fields.
- **Redirect beats load-use.** If a branch in EX is taken, the instruction in ID is on the wrong path, so its stall is irrelevant and it is flushed instead.

### Multiply / divide

- **Multiply.** One 33x33 signed product (operands sign- or zero-extended by one bit) covers MUL, MULH, MULHSU and MULHU in a single cycle.
- **Divide.** A radix-2 restoring divider works on operand magnitudes, producing one quotient bit per cycle, and fixes the signs at the end. Latency in EX is 34 cycles.
- **Spec corner cases skip the iteration.** Divide-by-zero (quotient all ones, remainder = dividend) and signed overflow (INT_MIN / -1) are answered in one cycle.

## Verification

| Method | What it checks | Result |
|---|---|---|
| `riscv-arch-test` v2.7.4 | ISA compliance, signature vs. reference | 46/46 (I: 38, M: 8) |
| Random programs vs. ISS | Every retired instruction: PC, encoding, rd value, store address/mask/data | 1000/1000 programs, 812,674 instructions |
| Mutation check | That the regression detects real hazard bugs | 8/8 mutants killed |
| SVA (bound to the core) | Pipeline-control invariants, checked every cycle | No failures |
| C benchmarks vs. ISS | Compiled code end to end | 6/6 traces match |

**Reference model.** `scripts/iss.py` is an RV32IM instruction-set simulator written from the ISA spec, independent of the RTL. The testbench writes a retire trace from the core's WB-stage retire port in the same format, and the two traces are compared line by line. A bug is reported at the first instruction that differs.

**Random program generator.** `scripts/gen_random.py` builds programs from a small register pool (x0 to x8), so most instructions depend on one of the previous few. Memory accesses use four base registers spread over 12 KiB. Operands are seeded with corner values (0, -1, INT_MIN, INT_MAX). The mix includes back-to-back load-use pairs, load-to-store-data, forward branches, JAL, AUIPC+JALR, short counted loops and every M instruction. Across 1000 programs it exercised:

| Event | Count |
|---|---:|
| EX/MEM forwards | 128,960 |
| MEM/WB forwards | 81,396 |
| Load-use stalls | 52,416 |
| Taken branches / jumps (flushes) | 76,772 |
| Divider stall cycles | 850,278 |

**Mutation check.** `scripts/run_mutations.py` injects one bug at a time into a copy of the RTL and reruns the regression:

| Injected bug | Detected |
|---|:---:|
| No MEM/WB forwarding | yes |
| No EX/MEM forwarding | yes |
| Wrong forwarding priority (older producer wins) | yes |
| No load-use stall | yes |
| ID/EX not flushed on redirect | yes |
| No register-file write-through | yes |
| x0 forwarded like a normal register | yes |
| Divider one iteration short | yes |

The x0 mutant initially survived, which exposed a gap in the generator (it never used x0). See `docs/bug_journal.md`.

**Assertions** (`rtl/rv32_core_sva.sv`):

- A load result is never forwarded from EX/MEM.
- A redirect squashes IF/ID and ID/EX.
- A load-use stall leaves a bubble in EX.
- The PC holds during a stall.
- The divider stall is bounded.
- Stall and flush never hit the same register.
- The PC stays aligned.
- No illegal or misaligned instruction retires.

## Performance

CPI from the WB-stage performance counters, with ideal memory. All programs are compiled with `-O2 -march=rv32im`.

| Benchmark | Instructions | Cycles | CPI | Load-use | Branch/jump flush | Divider stall |
|---|---:|---:|---:|---:|---:|---:|
| crc32 | 68,633 | 87,583 | 1.28 | 0 | 18,948 | 0 |
| matmul (16x16) | 38,693 | 49,449 | 1.28 | 0 | 10,754 | 0 |
| matmul32 (32x32) | 268,842 | 344,622 | 1.28 | 0 | 75,778 | 0 |
| primes (trial division) | 70,213 | 478,642 | 6.82 | 0 | 32,194 | 376,233 |
| sort (insertion, 256) | 108,134 | 161,430 | 1.49 | 17,076 | 36,218 | 0 |
| stream (16 KiB, 4 passes) | 163,878 | 213,036 | 1.30 | 0 | 49,156 | 0 |

Stall columns are cycles lost.

- **Branches are the main loss** on crc32, matmul, sort and stream. A taken branch costs 2 cycles because it resolves in EX with predict-not-taken. That makes a BTB/BHT the next step.
- **primes is dominated by the divider:** 79% of its cycles are divide stalls. A radix-4 divider or early termination on small quotients would cut that sharply.
- **matmul has no load-use stalls.** GCC schedules the loads ahead of their uses.

## Repository layout

```
rtl/          rv32_pkg, decoder, regfile, alu, branch_unit, muldiv, lsu,
              hazard_unit, rv32_core (top), rv32_core_sva (bound assertions)
tb/           tb_top: memory model, tohost halt, signature / trace / perf output
compliance/   riscv-arch-test target header and linker script
sw/           crt0, linker script, C benchmarks
scripts/      iss.py (reference model), gen_random.py, run_random.py,
              run_compliance.py, run_bench.py, run_mutations.py
docs/         design notes, bug journal
```

## Running

Requires Verilator 5.x, a RISC-V GCC (`riscv64-unknown-elf-`), Python 3 with `pyelftools`.

```bash
make lint                                 # verilator -Wall
make sim                                  # build build/Vtb_top
make compliance ARCH_TEST=path/to/riscv-arch-test   # tag 2.7.4
make random N=1000                        # random programs vs. ISS
make bench                                # CPI table
python3 scripts/run_mutations.py          # mutation check
```

## Limitations and next steps

- **No Zicsr / traps.** FENCE, ECALL and EBREAK retire as no-ops, and misaligned or illegal instructions are caught by assertions rather than trapping.
- **Combinational-read memories.** The core expects a memory port that answers in the same cycle, with a READY signal per port for stalls. Synchronous block RAM needs one extra fetch stage, or reading on the falling edge.
- **Next steps:**
  - Zicsr with M-mode traps and precise exceptions
  - Branch prediction (BTB + 2-bit BHT)
  - L1 instruction and data caches with AXI4 (in progress, `l1-caches` branch)
  - FPGA implementation with Fmax and utilisation numbers

