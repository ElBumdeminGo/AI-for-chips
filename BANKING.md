# GPU scratchpad bank selection

**Keep linear indexing as the default.** A selectable XOR mapping eliminates
conflicts for aligned tile columns while preserving aligned rows and both
diagonals. Enabling it everywhere increased serialized read rounds in the
stride sweep. Profiling fixed-stride allocations reduced rounds by 40.01%
on a separate set of starting offsets.

These results describe a proposed 16 KiB scratchpad. The geometry is an
experiment. No proprietary Kirin GPU layout, cause of a benchmark gap, chip
speedup or application frame rate can be inferred from it.

## Address path

[bank_map.v](bank_map.v) maps a 12-bit index of a 32-bit word to one of 16
banks and one of 256 rows. All indices are relative to a scratchpad tile.

```text
row  = word >> 4
col  = word & 15
fold = (row >> 4) XOR (row & 15)
mask = ((fold << 1) & 15) XOR (3 if fold >= 8 else 0)
bank = col XOR mask    when enabled
bank = col             otherwise
```

Both row nibbles influence the bank so a stride of either 16 or 256 words
can visit all banks. Rotating and mixing the folded row prevents a main
diagonal from canceling the column bits. The row stays fixed and the mask
depends only on that row. Applying the map twice restores the original
address. No words alias or require padding within a tile.

Place one mapper per active lane before the bank arbiter. A compiler or
runtime supplies one mode bit per allocation. Reserve whole rows so different
layouts never share a physical row. Latch the mode before initialization and
use it for reads, writes, atomics and bulk copies until all accesses retire.
Changing live data to another layout requires a copy. Only the combinational
mapper is implemented in RTL. Allocation, arbitration and SRAM are external.

Yosys 0.72 with `synth -noabc` counted nine XOR and four AND cells per lane,
with no registers. Routing, mode distribution, SRAM timing and switching
power still need implementation checks. An added pipeline stage could erase
savings for short accesses.

## Synthetic read measurements

[banking.py](banking.py) sends identical 16-lane groups to each layout.
Each bank serves one distinct word per round. Repeated reads of a word
broadcast within a group. Group cost is the largest distinct-word count
in any bank. Sum costs without overlap. The last three columns count groups
where XOR took fewer, equal or more rounds than linear.

| Pattern | Linear | XOR | Fewer | Same | More |
|:--|--:|--:|--:|--:|--:|
| Aligned rows | 256 | 256 | 0 | 256 | 0 |
| Tile columns | 4,096 | 256 | 256 | 0 | 0 |
| Stride 256 | 4,096 | 256 | 256 | 0 | 0 |
| Main diagonal | 16 | 16 | 0 | 16 | 0 |
| Anti-diagonal | 16 | 16 | 0 | 16 | 0 |
| Broadcast | 256 | 256 | 0 | 256 | 0 |
| Stride 18 | 2 | 8 | 0 | 0 | 1 |
| Adversarial | 1 | 16 | 0 | 0 | 1 |
| Random gather | 12,508 | 12,614 | 1,178 | 1,656 | 1,262 |
| Stride sweep | 13,056 | 13,263 | 932 | 494 | 2,926 |

The adversarial permutation cancels the XOR mask. The gather draws 4,096
groups with replacement using seed 9030. The sweep uses every stride from
1 to 272 words and starts 0 through 15. Patterns overlap and have different
sizes, so there is no combined workload score.

**Mode selection.** For each stride, profile starts 0–7. Enable XOR only
when it costs fewer rounds in total. Freeze the choice for a new allocation
of the same stride and evaluate starts 8–15. Of 272 strides, 57 selected XOR.
On those 2,176 evaluation groups, all-linear took 6,528 rounds, all-XOR took
6,559 and the profiled layouts took 3,916. The reduction is
`1 - 3916/6528`. The test holds out offsets while reusing strides. It assumes
stable access patterns and excludes profiling cost, stores and concurrency.
Before adoption, replay real per-allocation traces across independent kernels
and check timing, occupancy, energy and end-to-end latency.

## Reproduce

Use Python 3.10+ with the standard library, Icarus Verilog and optionally
Yosys. The testbench checks both modes at every index for the expected
mapping, inversion, unique placement and complete coverage.

```sh
python -m unittest -v banking
python banking.py
iverilog -g2005 -Wall -s tb_bank_map -o bank_tb.vvp bank_map.v tb_bank_map.v
vvp bank_tb.vvp
yosys -p "read_verilog bank_map.v; synth -top bank_map -noabc; check; stat"
```
