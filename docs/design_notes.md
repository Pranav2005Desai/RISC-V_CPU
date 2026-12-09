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

