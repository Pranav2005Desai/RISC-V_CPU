# Design notes

The reasoning behind the main choices, and the trade-offs against the obvious alternatives.

## Why resolve branches in EX and not ID?

- **Branch in ID:** Resolving in ID cuts the taken-branch penalty from 2 cycles to 1. The cost is a comparator in ID plus a second forwarding path into ID, and the critical path then runs EX/MEM → forward mux → comparator → PC mux. A branch whose operand comes from the instruction just before it would also need an extra stall.
- **Branch in EX:** This keeps all forwarding in one place. The benchmarks show what that costs: on sort, 36,218 of 161,430 cycles (22%) are branch flushes. That is the argument for adding a BTB/BHT next, rather than moving the compare.

## Why does the decoder say `is_branch` / `is_jal` / `is_jalr` instead of a PC-select?

- The PC select for a branch depends on the comparison result, which only exists in EX.
- The decoder states intent, and EX combines intent with outcome into one `redirect` signal. That keeps the decoder free of anything the pipeline has not computed yet.

## Why `uses_rs1` / `uses_rs2`?

- Without them, the load-use check compares raw instruction fields.
- In LUI, AUIPC and JAL, the bits where rs1/rs2 would be are immediate bits. Those instructions would stall whenever the immediate happened to match a load's rd.
- Two decoder bits remove the false stalls.

## Why can the forwarding mux pick EX/MEM for a load and still be correct?

- When EX/MEM holds a load, its `result` field is the address, not the data.
- The load-use stall ensures no consumer that actually uses the operand reaches EX while the load sits in EX/MEM. The SVA `a_no_fwd_load_*` checks exactly this.
- The forward mux may still select EX/MEM for an operand the instruction ignores (for example rs2 of an ADDI). That is harmless and saves logic.

## Why a restoring divider?

- **Simple to verify.** One subtract and one compare per bit.
- **Small.** One 33-bit subtractor, against a radix-4 or SRT divider.
- **Trade-off:** 32 cycles per divide. primes spends 79% of its cycles stalled on the divider.
- **Cheaper improvements, in order:**
  1. Skip leading zero quotient bits (count leading zeros of the dividend)
  2. Radix-4: 2 bits per cycle, 16 cycles
  3. Let independent instructions keep flowing past the divider (needs scoreboarding)

## Why is multiply single-cycle?

- On an FPGA a 32x32 multiply maps onto DSP blocks.
- On an ASIC it would be the critical path of EX and would be pipelined over 2–3 stages, with the hazard unit treating MUL like a load: an extra stall for a dependent instruction.

## Why a write-through register file instead of a third forwarding path?

- **The problem:** An instruction in ID reads the register file in the same cycle that WB writes it. Without a bypass it would read the old value.
- **Alternatives:** Write on the falling edge (the textbook "write in the first half of the cycle"), or add a WB→ID forward. Both work.
- **Choice:** The write-through keeps everything on one clock edge, which matters for static timing and for FPGA register files.

## Why does the divider latch its operands?

See `bug_journal.md` #1. While EX is held, the forwarding sources drain, so an operand is only guaranteed correct in the first cycle.

## Verification strategy

- **Compliance** (`riscv-arch-test`) shows each instruction is implemented to spec, mostly in isolation.
- **Random programs vs. an ISS** target the pipeline itself:
  - Hazards only appear with particular instruction orders and distances, which directed tests rarely cover.
  - The small register pool makes dependencies the common case, and trace comparison reports the first wrong instruction.
- **Assertions** catch control bugs at the cycle they happen, before they become a wrong register value hundreds of cycles later.
- **Mutation testing** checks the checkers. A survived mutant is a stimulus gap; the x0 case in the bug journal is the example.

## Why freeze the whole pipeline on a data miss, including MEM/WB?

- The instruction in EX may be using a value forwarded from MEM/WB. If MEM/WB drained while EX waited, that value would disappear, and EX would fall back to the stale register value it read in ID.
- Holding MEM/WB keeps the forwarding source alive. The cost is that the WB stage repeats its register write every frozen cycle. That is harmless, because it writes the same value, but the retire port must report the instruction only once, so a `wb_fresh` flag marks the first cycle.

## Why does a fetch miss insert bubbles instead of freezing?

Instructions already past IF do not depend on the one being fetched, so they keep going and the miss overlaps with useful work. Only a data miss has to stop everything, because the instruction in MEM must finish before the younger ones can.

## Why a write-back, write-allocate D-cache?

- **Write-back:** stores that hit cost no memory traffic. sort makes 35k data accesses but only 66 write-backs.
- **Write-allocate:** a store miss brings the line in, so the following accesses to that line hit.
- **The cost is complexity:** dirty bits, write-backs on eviction, and a flush before anything outside the cache can read memory.

## Why true LRU with age counters?

- **Scaling:** for 2 ways it is one bit per set; for 8 ways, 3 bits per way. Hardware usually switches to tree pseudo-LRU above 4 ways.
- **A surprise:** the cache study shows LRU's weakness. With a strided access pattern slightly larger than a set, LRU evicts exactly the line that will be needed next (matmul32 at 8-way).

## Why verify against final memory contents, not just the instruction trace?

- **What the trace misses:** it checks every value the core reads and writes, but not what ends up in memory. A dirty line that is never written back, or is written to the wrong address, may never be read again inside the program.
- **The extra check:** after a flush, the testbench dumps the data region and compares it with the ISS. The write-back mutants (wrong address, dropped victim, flush skipping a set) are caught this way.
