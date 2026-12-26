# Mission 4 measurements

[Design](m4_design.md) · [EL0 raw counts](m4_user_cycles.csv) · [Flat-mode raw counts](m4_cycles.csv) · [Test driver](m4_check.py)

**The 30% single-core target against a Kirin 9050 Pro remains unverified.** Both implementations in each pair run on the same dual-issue RTL at an assumed common clock. Only the instruction stream changes. The experiment measures opportunities for vectorization in four small data-parallel loops. No handset, vendor RTL, silicon frequency or power measurement enters the calculation.

## User-mode results

[m4_user_bench.py](m4_user_bench.py) boots the kernel with task A replaced by a matched workload. It enables the MMU and FP, enters EL0, runs one job, executes DSB SY to drain stores, and invokes SVC 4. The handler saves the context and stops. There is no timer preemption in these measurement runs. Each job makes 27 descriptor reads. The test checks the entire private data page against independent arithmetic and rejects unexpected exceptions.

| Maximum stall per port | Timed user code | Entire boot through exit |
|---:|---:|---:|
| 0 | +62.73% | +24.30% |
| 3 | +60.05% | +18.30% |
| 9 | +51.09% | +14.81% |

Each cell is the geometric mean of the four scalar-to-SIMD cycle ratios, minus one. The paired inputs, outputs and loop overhead match. Each job reads two 256-byte arrays, processes sixteen 16-byte blocks and produces 256 bytes of output. The scalar implementation is unrolled to do the same amount of work per iteration. AXPY computes a rounded multiply followed by a separate add.

At maximum stall 3, the counters break down as follows.

| Job | Scalar EL0 cycles | SIMD EL0 cycles | Scalar total | SIMD total |
|---|---:|---:|---:|---:|
| FP32 addition | 566 | 310 | 1,339 | 1,087 |
| FP32 AXPY | 700 | 350 | 1,475 | 1,127 |
| FP64 multiplication | 344 | 310 | 1,121 | 1,087 |
| Integer XOR and addition | 515 | 318 | 1,290 | 1,095 |

User time is the difference between CNTPCT_EL0 samples around the workload and drain. It excludes initial entry and the exit handler. Total time counts clocks from reset release through the final drained halt. The three memory responders independently rotate through one to N stall cycles when N is positive. Zero means always ready.

For AXPY the user interval halves. For FP64 multiply the two-wide implementation still needs two 64-bit beats per Q transfer and saves just 34 user cycles. Boot, page walks and context handling are significant fixed costs for these small inputs. **None of the three whole-run means reaches 30%.** Longer jobs, different instruction mixes or a physical clock constraint could change the outcome.

## Flat-mode control

[m4_run.py](m4_run.py) disables the system profile, starts with cold caches and uses a fixed external wait. Timing includes completion and drain. This setup isolates instruction execution from kernel entry and page walks. Its delay parameter differs from the rotating stalls above.

| Fixed wait | FP32 add | FP32 AXPY | FP64 multiply | Integer XOR/add | Geometric mean |
|---:|---:|---:|---:|---:|---:|
| 0 | +87.73% | +111.72% | +15.00% | +44.64% | +60.35% |
| 2 | +82.74% | +100.58% | +11.73% | +57.37% | +59.33% |
| 8 | +66.67% | +76.29% | +6.01% | +55.95% | +48.46% |

The CSV contains all 54 measured rows including the ten older integer workloads. Only the four explicitly paired workloads enter these means. There is no attempt to add gains to the different Mission 3 comparison.

## Validation

| Test | Evidence |
|---|---|
| Full two-task kernel | Six successful boots, two timer preemptions, five supervisor calls, seven intentional faults and 225 descriptor reads per run |
| Full-core differential and fault suite | 44 programs at three delays against Unicorn plus six precise-stop cases at three delays, 150 total |
| User jobs | 24 boots with independent output checks, separate user and total time |
| External IRQ | Six cases, a pulse during WFI or UDIV, with PC, saved flags, return and memory checks |
| FP access and instruction cache | Six cases covering denied FP access, preserved fault state, retry and execution after code replacement |
| Local exclusive monitor | 154 module checks plus three kernel-mode runs, four accepted and six rejected exclusive stores per run |
| Address translation | 442 checks, including dynamic permissions, high addresses, failed walks and flush while stalled |
| Floating point | 210,586 result and flag comparisons across binary32 and binary64 using the integer reference with `--stress` |
| Cache | Directed stalls, 11 instruction fills, four data fills and 513 stores |

The kernel exercises a load from a missing page, a forbidden write to the kernel, a vector write to read-only code, an unaligned load, an EL0 system-register write, an EL0 halt and an execute-never page. It checks fault PC and syndrome, applicable fault address, page-table repair, private data pages and restored state.

| Maximum stall | Boot cycles | Retired instructions |
|---:|---:|---:|
| 0 | 5,281 | 3,565 |
| 1 | 7,249 | 3,547 |
| 3 | 9,334 | 3,526 |
| 6 | 12,621 | 3,496 |
| 9 | 15,911 | 3,481 |
| 15 | 22,514 | 3,421 |

Retirement varies because the tasks poll until the fixed-cycle timer expires. Elapsed cycles include stalls. The simulator compares every retired PC in the flat differential suite along with X registers, SP, NZCV, vectors, low FPSR bits and the final data page. The boot tests check the kernel's own recorded results and memory invariants separately.

## Hardware feasibility

Yosys 0.72 completed [generic synthesis](m4_synth.ys) and `check -assert` for the default top with 243,728 generic cells. This count includes logic for six floating-point lanes and maps memories into generic cells. A technology library, physical SRAMs, timing constraints, placement, routing and power analysis are still required. The generic count provides no clock-frequency guarantee.

A handset comparison would need the same workload and correctness criteria on a verified Kirin 9050 Pro and a timed implementation of this core. Use the same precision and optimization policy, fix one hardware thread, record frequency and thermal state, repeat the runs and report uncertainty. The target would require at least 1.30 times the measured throughput of the actual baseline.
