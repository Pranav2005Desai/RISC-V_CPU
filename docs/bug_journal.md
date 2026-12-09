# Bug journal

Bugs found during bring-up and verification: what failed, why, and what changed.

## 1. Divider returned the divide-by-zero result for normal divides

**Found by:** `riscv-arch-test` M suite. `div-01`, `divu-01`, `rem-01` and `remu-01` failed; all multiply tests passed.

**Symptom:** The first failing retire in the trace comparison was `divu x5, x15, x31`. It returned `0xFFFFFFFF` (the divide-by-zero answer), but x31 was not zero.

**Cause:**

- The divider holds EX for 34 cycles. While it waits, EX/MEM receives bubbles and older instructions drain out of MEM/WB, so the forwarded operand that was correct in the first cycle is gone by the last. EX falls back to the stale register value read in ID, which here was 0.
- The special-case check (`b == 0`) and the stall condition were recomputed from the live operands every cycle. In the final cycle the check saw the stale 0 and selected the divide-by-zero result.

**Fix:** The operands are only trusted in the cycle the divide starts (IDLE):

- The special-case decision is made only in IDLE.
- The DONE cycle uses only the latched quotient and remainder.
- The stall is `(IDLE && !special) || BUSY`.

**Lesson:** A multi-cycle unit inside a forwarding pipeline must capture its operands at the start. The forwarding network only guarantees them for one cycle.

## 2. Random regression never exercised x0 (verification gap)

**Found by:** The mutation check. A mutant with the `rs == 0` guard removed from the forwarding logic survived 20 random programs.

**Cause:** The generator drew registers only from x1–x8. No program wrote x0 with a non-zero result and then read x0, so a forwarding unit that forwards x0 like a normal register was never caught.

**Fix:** The generator now picks x0 about 5% of the time, as both destination and source. The x0 mutant is now killed (19/20 programs fail), and the real RTL still passes 1000/1000.

**Lesson:** Passing tests only prove what the stimulus actually exercises. The mutation check is what showed the hole.

