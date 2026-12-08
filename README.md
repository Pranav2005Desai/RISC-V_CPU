# RV32IM 5-Stage Pipelined RISC-V Core with L1 Caches

A classic in-order 5-stage RISC-V pipeline (IF, ID, EX, MEM, WB) implementing
RV32IM, written in SystemVerilog and verified with Verilator. The repository has two layers:

1. **The core** (`rv32_core`), run against ideal memory. This is described first.
2. **The cached system** (`rv32_soc`): the core with set-associative L1 instruction and data caches, write-back data cache, and an AXI4 memory interface. See [Cached system](#cached-system-l1-caches--axi4) below.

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

**Random program generator.** `scripts/gen_random.py` builds programs from a small register pool (x0 to x8), so most instructions depend on one of the previous few. Memory accesses use four base registers 2, 4 and 8 KiB apart, which makes them alias in the caches. Operands are seeded with corner values (0, -1, INT_MIN, INT_MAX). The mix includes back-to-back load-use pairs, load-to-store-data, forward branches, JAL, AUIPC+JALR, short counted loops and every M instruction. Across 1000 programs it exercised:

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
              cache, axi_rd_arbiter, rv32_soc (cached system)
tb/           tb_top: ideal memory, tohost halt, signature / trace / perf output
              tb_soc: AXI4 memory model with latency/random stalls, cache flush
              axi_protocol_checker: AXI4 SVA (shared with the AXI4 UVM project)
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
- **Combinational cache lookup.** The cache arrays are read combinationally (flip-flop or LUT-RAM storage). Mapping them to synchronous block RAM needs a registered lookup, which adds a pipeline stage or a cycle on every hit.
- **Next steps:**
  - Zicsr with M-mode traps and precise exceptions
  - Branch prediction (BTB + 2-bit BHT)
  - Write buffer and critical-word-first refill
  - FPGA implementation with Fmax and utilisation numbers

## Cached system: L1 caches + AXI4

```
  rv32_core --fetch--> I-cache (2 KiB, 2-way) --AR/R--+
            --ld/st--> D-cache (4 KiB, 2-way) --AR/R--+--> axi_rd_arbiter --> AXI4 read
                         write-back           --AW/W/B---------------------> AXI4 write
```

### Caches (`rtl/cache.sv`)

One parameterized module (sets, ways, line size) serves as both the I-cache and the D-cache.

- **Organization:** set-associative with true LRU (per-set age counters). The victim is an invalid way if there is one, otherwise the oldest.
- **Hits:** combinational lookup, so a hit completes in the same cycle with no stall.
- **D-cache write policy:** write-back, write-allocate. A store hit only sets the dirty bit. A miss on a dirty victim writes the whole line back (AW, W ×N, B), then refills (AR, R ×N), both as single INCR bursts.
- **Flush:** a flush port walks every line and writes back the dirty ones. The testbench uses it before reading memory.
- **Read arbiter** (`rtl/axi_rd_arbiter.sv`): shares one AXI read port between the two caches, one burst at a time. The D-cache wins a tie, because a data miss stops the whole pipeline.

### How the pipeline waits for memory

| Event | Effect | Why |
|---|---|---|
| I-cache miss | PC held, bubbles into ID | Older instructions keep flowing and finish |
| D-cache miss on a load or store in MEM | Whole pipeline frozen, **including MEM/WB** | Keeps the MEM/WB forwarding value alive for the instruction waiting in EX |
| Retire during a freeze | `wb_fresh` flag, retire once | MEM/WB is held, so it would otherwise retire again every cycle |
| Divide in EX during a freeze | Divider holds its state | Clean restart-free behavior (see the equivalent mutant below) |
| Redirect during an I-miss | PC takes the target; the cache finishes the old refill first | Refill addresses are latched at the miss |

### Verification

| Method | Result |
|---|---|
| `riscv-arch-test` through the caches (signature read after a flush) | 46/46, with fixed latency and with random AXI stalls |
| Random programs vs. ISS: random memory latency (1–30 cycles), random stalls on all 5 AXI channels, accesses that alias cache sets, then **memory compared with the ISS after a flush** | 1000/1000 programs, 815,674 instructions, 102,138 D-misses, 50,666 dirty write-backs |
| Other cache shapes (direct-mapped, 8-way, 64 B lines, 16 KiB 4-way) | 150/150 random programs each |
| AXI4 protocol checker (SVA, reused from the AXI4 UVM project) on the memory port | No violations |
| Cache self-checks | At most one hit way; refill beat count; no error responses |
| Mutation check (`run_mutations.py --soc`) | **10/10** non-equivalent bugs caught, 2 equivalent |

| Injected bug | Caught by |
|---|---|
| Store hit does not set the dirty bit | Memory compare / trace |
| Write-back to the new line's address | Memory compare / trace |
| Dirty victim dropped without write-back | Memory compare / trace |
| Refill writes each beat one word late | Trace |
| Flush skips the last set | Memory compare (4/20 programs) |
| Arbiter takes RREADY from the D-cache only | Timeout (I-refill hangs) |
| Instruction retired twice during a memory stall | Trace |
| Fetch uses the instruction before the I-cache is ready | Trace |
| ID/EX or EX/MEM not held during a memory stall | Trace |
| I-cache read data also shown to the D-cache | Equivalent: the D-cache only accepts R beats after its own AR is granted |
| Divider keeps running during a freeze | Equivalent: everything it reads is frozen with it, so it restarts with the same operands |

### Performance (4 KiB 2-way D-cache, memory latency 20 cycles)

| Benchmark | CPI, ideal memory | CPI, cached | D-miss rate |
|---|---:|---:|---:|
| crc32 | 1.28 | 1.33 | 2.9% |
| sort | 1.49 | 1.53 | 0.2% |
| matmul (16×16) | 1.28 | 1.52 | 1.9% |
| matmul32 (32×32, 12 KiB) | 1.28 | 2.08 | 9.1% |
| stream (16 KiB, 4 passes) | 1.30 | 2.92 | 15.0% |

The full capacity, associativity and line-size sweep is in [`docs/cache_study.md`](docs/cache_study.md). Highlights:

- **Capacity has a cliff, not a slope.** matmul32's miss rate goes from 51% at 2 KiB to 9% at 4 KiB.
- **More ways made matmul32 worse** (9% at 2-way, 20% at 8-way, same capacity). A 128 B-stride column walk lands on fewer sets when there are fewer of them.
- **64 B lines quarter stream's miss rate but double memory traffic.**

### Running

```bash
make soc                                    # D_SETS=128 D_WAYS=2 D_LINE=4 by default
make soc-compliance ARCH_TEST=path/to/riscv-arch-test
make soc-random N=1000                      # random memory timing + memory check
make soc-bench                              # CPI with caches
make cache-study                            # design-space sweep
python3 scripts/run_mutations.py --soc      # cache / stall mutations
```

## References

- *The RISC-V Instruction Set Manual, Volume I: Unprivileged ISA*
- Patterson & Hennessy, *Computer Organization and Design: RISC-V Edition*, ch. 4
- [riscv-arch-test](https://github.com/riscv-non-isa/riscv-arch-test)
