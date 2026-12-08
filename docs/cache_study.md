# Data-cache design study

`scripts/cache_study.py` rebuilds the cached system for each data-cache configuration and runs five C benchmarks. Every run is also trace-checked against the ISS, so a configuration that broke correctness would show up as a failure; none did.

**Setup**

- Memory: first beat after 20 cycles, then one word per cycle.
- I-cache: fixed at 2 KiB, 2-way, 16 B lines.
- Baseline D-cache: 4 KiB, 2-way, 16 B lines.

**What each benchmark stresses**

| Benchmark | Working set | Access pattern |
|---|---|---|
| crc32 | 1 KiB buffer | Sequential reads |
| sort | 1 KiB array | Insertion sort: mostly sequential, heavy reuse |
| matmul | 3 KiB (three 16×16 int matrices) | Row walk on `a`, column walk on `b` (stride 64 B) |
| matmul32 | 12 KiB (three 32×32 matrices) | Same, but the column walk of `b` has stride 128 B |
| stream | 16 KiB array | 4 sequential read-modify-write passes |

For reference, CPI with ideal (zero-latency) memory is about 1.28 for crc32, matmul, matmul32 and stream, and 1.49 for sort.

Memory first-beat latency 20 cycles, then 1 word per cycle. I-cache fixed at 2 KiB, 2-way, 16 B lines. Each cell: D-cache miss rate / CPI. Traffic: bytes moved between the D-cache and memory (refills + write-backs), all five benchmarks.

### Capacity (2-way, 16 B lines)

| Config | crc32 miss% / CPI | sort miss% / CPI | matmul miss% / CPI | matmul32 miss% / CPI | stream miss% / CPI | Traffic (KiB) |
|---|---:|---:|---:|---:|---:|---:|
| 1 KiB | 2.9 / 1.32 | 0.2 / 1.53 | 16.1 / 2.66 | 50.7 / 5.12 | 15.0 / 2.92 | 843 |
| 2 KiB | 2.9 / 1.33 | 0.2 / 1.53 | 10.0 / 2.20 | 50.6 / 5.12 | 15.0 / 2.92 | 831 |
| 4 KiB | 2.9 / 1.33 | 0.2 / 1.53 | 1.9 / 1.52 | 9.1 / 2.08 | 15.0 / 2.92 | 340 |
| 8 KiB | 2.9 / 1.33 | 0.2 / 1.53 | 1.9 / 1.53 | 5.3 / 1.78 | 15.0 / 2.92 | 291 |
| 16 KiB | 2.9 / 1.34 | 0.2 / 1.53 | 1.9 / 1.54 | 1.1 / 1.41 | 2.5 / 1.59 | 67 |

### Associativity (4 KiB, 16 B lines)

| Config | crc32 miss% / CPI | sort miss% / CPI | matmul miss% / CPI | matmul32 miss% / CPI | stream miss% / CPI | Traffic (KiB) |
|---|---:|---:|---:|---:|---:|---:|
| direct-mapped | 2.9 / 1.33 | 0.2 / 1.53 | 1.9 / 1.52 | 9.4 / 2.18 | 15.0 / 2.92 | 365 |
| 2-way | 2.9 / 1.33 | 0.2 / 1.53 | 1.9 / 1.52 | 9.1 / 2.08 | 15.0 / 2.92 | 340 |
| 4-way | 2.9 / 1.33 | 0.2 / 1.53 | 1.9 / 1.52 | 12.9 / 2.36 | 15.0 / 2.92 | 384 |
| 8-way | 2.9 / 1.33 | 0.2 / 1.53 | 1.9 / 1.52 | 20.2 / 2.90 | 15.0 / 2.92 | 468 |

### Line size (4 KiB, 2-way)

| Config | crc32 miss% / CPI | sort miss% / CPI | matmul miss% / CPI | matmul32 miss% / CPI | stream miss% / CPI | Traffic (KiB) |
|---|---:|---:|---:|---:|---:|---:|
| 16 B | 2.9 / 1.33 | 0.2 / 1.53 | 1.9 / 1.52 | 9.1 / 2.08 | 15.0 / 2.92 | 340 |
| 32 B | 1.5 / 1.31 | 0.1 / 1.52 | 1.0 / 1.43 | 8.1 / 2.08 | 7.5 / 2.26 | 437 |
| 64 B | 0.8 / 1.30 | 0.1 / 1.51 | 0.5 / 1.38 | 8.4 / 2.31 | 3.8 / 1.93 | 668 |


## Storage overhead (analytical)

Tag, valid, dirty and LRU state for each line, compared with the data storage.

| Configuration | Data | Tag bits | Metadata bits | Overhead |
|---|---:|---:|---:|---:|
| 1 KiB 2-way 16 B | 1 KiB | 23 | 1664 | 20.3% |
| 4 KiB direct-mapped 16 B | 4 KiB | 20 | 5888 | 18.0% |
| 4 KiB 2-way 16 B | 4 KiB | 21 | 6144 | 18.8% |
| 4 KiB 8-way 16 B | 4 KiB | 23 | 7168 | 21.9% |
| 4 KiB 2-way 64 B | 4 KiB | 21 | 1536 | 4.7% |
| 16 KiB 2-way 16 B | 16 KiB | 19 | 22528 | 17.2% |

## What the numbers show

1. **Capacity has a cliff, not a slope.**
   - matmul fits once the cache reaches 4 KiB: its miss rate drops from 10% to 1.9%.
   - matmul32 drops from 51% at 2 KiB to 9% at 4 KiB.
   - stream only stops missing when the whole 16 KiB array fits. Below that, every pass evicts the data the next pass needs, so 1 KiB and 8 KiB give the same 15%.
   - crc32 and sort fit everywhere.
   - Below the cliff, extra capacity buys almost nothing.

2. **More ways made matmul32 worse: 9.1% at 2-way, 20.2% at 8-way, same capacity.**
   - The column walk through `b` has a 128 B stride, which is 8 lines.
   - With 128 sets (2-way), those lines spread over 16 sets × 2 ways = 32 slots, enough for the 32-row column.
   - With 32 sets (8-way), they land on only 4 sets × 8 ways = 32 slots, which they now share with the rows of `a` and `c`. LRU evicts the `b` lines just before the next column reuses them.
   - Higher associativity means fewer sets. A power-of-two stride concentrates onto fewer of them.
   - Direct-mapped (9.4%) was almost as good as 2-way here.

3. **Longer lines help sequential code and cost traffic.**
   - stream's miss rate halves with each doubling of the line size (15% → 7.5% → 3.8%), as expected for a pure sequential walk.
   - matmul32 gets worse at 64 B (CPI 2.08 → 2.31): every miss now moves 16 words, most of which the strided walk never uses.
   - Total memory traffic doubles from 16 B to 64 B lines (340 → 668 KiB).
   - **Trade-off:**
     - 64 B lines give the lowest mean CPI for this mix (geometric mean 1.65, against 1.68 at 32 B and 1.80 at 16 B). They do so at the cost of matmul32 and twice the traffic.
     - 32 B lines are the balanced choice: almost all of the gain, never worse than 16 B, and +28% traffic.

4. **Longer lines also cut the overhead.** Tags and state are about 19% of the data storage at 16 B lines and under 5% at 64 B. That is part of why real L1 caches use 64 B lines.

5. **The miss penalty is what hurts.**
   - At 20 cycles of latency plus 4 beats, one miss costs about 25 cycles.
   - On stream at 4 KiB, the 15% miss rate turns a CPI of 1.30 (ideal memory) into 2.92.
   - The next steps are critical-word-first refill, a write buffer (so write-backs do not delay the refill), or a next-line prefetcher for stream.
