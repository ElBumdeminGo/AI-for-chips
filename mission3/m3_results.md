# Mission 3 · Cycle measurements

**43.49% higher simulated throughput** across ten single-thread kernels at two external wait cycles, compared with the scalar version of this prototype with the same predictor, caches and write buffer. This clears the 30% goal for that comparison only. At eight wait cycles the improvement is 16.35%. **No Kirin 9050 Pro performance uplift has been measured.**

## Fair comparison

The primary comparison isolates the additional lane and forwarding. Both sides execute identical A64 machine code at an assumed equal frequency. The 30% target means the ratio of scalar cycles to full-design cycles is at least 1.30. Equal weighting uses the geometric mean of the ten ratios. Each program starts at reset with empty caches, predictor and store queue. Results include fetch, pipeline startup, cold fills, branches, computation and draining all program stores. A speculative instruction fill can outlive the architectural stop.

| Extra wait cycles per external transfer | Scalar with write buffer → full | Kernels ≥ 30% | Scalar without write buffer → full |
|---:|---:|---:|---:|
| 0 | +48.33% | 8 / 10 | +48.33% |
| 2 | +43.49% | 8 / 10 | +57.78% |
| 8 | +16.35% | 2 / 10 | +45.19% |

Wait cycles are added to the handshake on each 16-byte transaction. Instruction and data channels operate independently. The choices above are sensitivity points, without calibration to any handset. The larger percentages in the last column include the benefit of changing the store path. They cannot be attributed to issue width alone.

## Per-kernel results at two wait cycles

| Kernel | Scalar with buffer | Full | Throughput change |
|:-------|-------------------:|-----:|------------------:|
| Prefix sum | 514 | 326 | +57.67% |
| Four-way sum | 246 | 184 | +33.70% |
| Linked-list traversal | 463 | 398 | +16.33% |
| Histogram | 545 | 358 | +52.23% |
| Clipping | 534 | 345 | +54.78% |
| Insertion sort | 436 | 284 | +53.52% |
| Smoothing | 564 | 374 | +50.80% |
| Population count | 524 | 281 | +86.48% |
| Sum of absolute differences | 616 | 426 | +44.60% |
| Dot product | 1,182 | 1,152 | +2.60% |

Population count can forward the subtract result to the following bitwise operation. The linked-list traversal waits for dependent loads. The dot product spends most cycles in the iterative multiplier. At eight wait cycles, more issue bandwidth cannot hide the cost of draining memory traffic, particularly when both versions can buffer writes.

**Frequency sensitivity.** The actual throughput ratio would be the simulated ratio multiplied by the candidate-to-baseline clock ratio, assuming unchanged memory timing in cycles. At the middle setting the full design must retain at least 90.6% of the scalar clock to reach +30%. A 10% frequency loss would reduce the estimated improvement to about 29.1%. Timing closure is a deciding test because the bypass path can traverse two ALUs in one cycle.

## Reproducibility

The [raw CSV](m3_cycles.csv) contains 180 measurements. Six configurations run ten benchmarks at three latency settings. The [test runner](m3_run.py) also runs 14 directed or randomized programs and four precise-stop checks per configuration. All **288 system cases** passed. The [cache testbench](tb_m3_cache.v) passed 11 instruction fills, four data fills and 513 writes. The initial nine-kernel development suite was expanded to include the multiply-bound dot product in every final comparison.

| Mode | Two lanes | Predictor | Same-cycle forwarding | Store buffer |
|:-----|:---------:|:---------:|:---------------------:|:------------:|
| scalar | no | yes | no | no |
| independent | yes | yes | no | no |
| bypass | yes | yes | yes | no |
| no-predict | yes | no | yes | yes |
| scalar-fifo | no | yes | no | yes |
| full | yes | yes | yes | yes |

At two wait cycles, relative to unbuffered scalar, independent dual issue alone gained 18.82%. Adding bypass raised that to 37.46%. Adding the store queue raised it to 57.78%. These are cumulative ratios, not additive contributions.

Use `python m3_run.py --check` to compare the full RTL results with the CSV. Python 3.12, Icarus Verilog 13.0 and Yosys 0.72 were used. The default top passed generic synthesis and structural checks. Expanding all memories to generic logic produced 126,765 cells, including 77,373 multiplexers. This count is tool-specific and gives no clock, area or power estimate for a production process.

[Build instructions and limitations](m3_design.md) · [Workload source](m3_programs.py) · [Independent reference](m3_reference.py)
