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

## 3. Flush bug went unnoticed: random programs used a quarter of the cache sets (verification gap)

**Found by:** The cache mutation check. A mutant whose flush skipped the last set survived all 20 random programs.

**Cause:**

- Random loads and stores used offsets of 0–255 bytes from three bases 4 KiB apart.
- In a cache with 1 KiB per way, that covers only the first quarter of the sets. No program ever left a dirty line in the last set, so a flush that skipped it changed nothing.

**Fix:**

- Offsets now reach 2 KiB 40% of the time.
- A fourth base at +2 KiB was added.
- The mutant is now caught.

**Lesson:** A cache needs stimulus that covers its index space, not just its hit/miss behavior. Coverage of "sets touched" would have flagged this before the mutant did.

## 4. Two mutants could not be killed, and that was correct (equivalent mutants)

Both survivors turned out to be changes with no observable effect, so no test could catch them:

- **"I-cache read data also shown to the D-cache."** The D-cache only accepts read beats in its refill state, which it can only reach once the arbiter has granted its own AR. The stray RVALIDs are never consumed.
- **"Divider keeps running during a freeze."**
  - A freeze can only begin in the divide's first EX cycle: after that, MEM holds bubbles, so no new memory stall can start.
  - Everything the divider reads is frozen with it. If it finishes during the freeze and restarts, it computes the same result again, just later.
  - The `hold` input therefore keeps the behavior clean and avoids wasted cycles. It is not needed for correctness.

**Lesson:** A surviving mutant is a question, not a verdict. Each needs a written argument for why it is equivalent; otherwise it is a gap in the checking.
