# AI for chips

**[Mission 6 · Linux with Sv32 virtual memory](mission6/)** — [CPU RTL](mission6/m6_rv32.v) · [MMU](mission6/m6_mmu.v) · [Linux process isolation log](mission6/mmu_uart.txt) · [90.91% higher simulated throughput than Mission 5 on the same NOMMU boot and shell command](mission6/m6_results.md)

**[Mission 5 · Linux on RISC-V](mission5/)** — [CPU RTL](mission5/m5_rv32.v) · [Linux 6.1.14 NOMMU boot log](mission5/uart2.txt) · [35.03% higher simulated throughput from reset through a shell command, dual issue vs single issue](mission5/m5_results.md)

**[Mission 4 · Kernel, SIMD and floating point](mission4/)** — [Top-level Verilog](mission4/m4_cpu.v) · [Boot kernel](mission4/m4_kernel.S) · [Simulation results](mission4/m4_results.md)

**[Mission 3 · Dual-issue CPU](mission3/)** — [Top-level Verilog](mission3/m3_cpu.v) · [Architecture](mission3/m3_design.md) · [Simulation results](mission3/m3_results.md)

Independent microarchitecture experiments for mobile processors. The design goal is **30% higher throughput**. This repository contains original register-transfer level (RTL) blocks, tests and performance models. The vendor chips are research targets. No vendor RTL, phone modifications or measured commercial-chip speedups are included.

| Study | Hardware proposal | Main finding |
|:------|:------------------|:-------------|
| [Snapdragon 8 Elite Extreme Gen 6](DESIGN_RESULTS.md) | Eight outstanding loads and an online prefetch predictor | **+45.02%** modeled read throughput versus a four-load stride baseline. Most of the gain comes from the larger window. |
| [Kirin 9030 Pro and 9050 Pro](KIRIN.md) | Two-thread issue selection with a bound on background waiting | Two competing integer streams took 293 foreground issue cycles instead of 510, with no change in total cycles. |
| [Kirin graphics study](BANKING.md) | Selectable scratchpad bank layout | **40.01% fewer** serialized read rounds on held-out offsets. Always enabling the new layout made the full sweep worse. |

These experiments measure different quantities. Their gains cannot be added. The 30% target remains open for real applications.

## Run the experiments

Python 3.10 or later with the standard library is sufficient for the models. Run from the repository root.

```sh
python redesign.py
python experiment.py --sweep
python scheduling.py
python banking.py
python verify.py
```

With Icarus Verilog on PATH, `python verify.py --rtl` also runs the hardware testbenches and compares the pipelined predictor with Python on generated inputs. See [device testing](DEVICE.md) for an independent C11 memory probe and Android arm64 build instructions.

## Mission 1 · CPU memory parallelism

[Qualcomm identifies Oryon as the CPU in the 8 Elite Extreme Gen 6](https://www.qualcomm.com/smartphones/products/8-series/snapdragon-8-elite-extreme-gen-6-mobile-platform). This experiment asks when a mobile core could hide more memory latency. All cache, queue and timing parameters below are assumptions. The four-load baseline is an experimental control, **not a description of Oryon**.

```mermaid
flowchart LR
    A[Ready demand] --> W[8-entry load window]
    W -->|accepted load| C[Cache and miss queue]
    C -->|completion bitmap| W
    W -->|PC and line| H[64 stream histories]
    H --> S[Stride fallback]
    H --> T[256 learned displacements]
    S --> P[Select and check page]
    T --> P
    P -->|speculative candidate| C
```

1. **Overlap independent reads.** [The load window](load_window.v) allocates one token per accepted request. A bitmap tracks out-of-order completions. The oldest complete load retires first. Its token can be reused on the same cycle. The upstream core must enforce dependencies and supply completion tokens exactly once.
2. **Learn the next useful location.** [The prefetch engine](prefetch_engine.v) records the four latest line addresses and deltas for each of 64 instruction streams. A 16-bit word-PC signature identifies a stream. The [correlation table](delta_table.v) learns how far a stream travels over four subsequent accesses, indexed by PC and the current signed line delta. Training happens only when the fourth later access arrives. Two matching observations enable a prediction. Changes restart confidence at one.
3. **Bound speculation.** A matching stride supplies a fallback. The engine emits at most one candidate after two cycles and suppresses crossings of the assumed 4 KiB page. The [cache model](simulator.py) drops duplicates and leaves at least one miss slot for a demand. The 1,656-byte history and 1,056-byte table require **2,712 bytes** before pipeline registers. A product design must account for ports, timing, context isolation and power.

The RTL implements token tracking and prediction. The cache, dependency checker, translation, data path, memory controller and miss allocation are external. There is no complete CPU or SoC implementation. Before integrating the predictor, filter non-cacheable accesses, enforce translation and permissions, and flush or partition history on address-space changes.

### What clears the target

The [paired comparison](DESIGN_RESULTS.md) uses identical demand traces at a fixed clock and holds bandwidth, miss slots and cache geometry constant.

| Change against four-load PC stride | Geometric mean read throughput |
|:-----------------------------------|------------------------------:|
| Online predictor alone | +12.33% |
| Eight-load window alone | +42.20% |
| Both together | +45.02% |

At eight loads, replacing stride alone adds **1.98%**. The first implementation to evaluate for area and energy is the wider window with the simpler predictor. The learned table needs a workload-specific case for its cost.

The combined design shows **zero gain** for the dependent pointer chase. Changing the assumed transfer interval from 4 to 16 cycles cuts the suite gain to 24.08%. Moving from an eight-load baseline to sixteen loads yields 25.37%. These stress tests and the [fixed-window predictor results](RESULTS.md) illustrate why a model result cannot establish a 30% phone speedup.

### Measurement contract

- [Eight synthetic traces](workloads.py) cover streaming, fixed stride, hot reuse, a dependent chain, tile packing, padded planes, sparse blocks and changing phases. Each starts cold with 8,192 sampled loads, seed 42. The design was explored on this suite. It is not an independent validation set.
- [The simulator](simulator.py) issues loads in order, observes compute gaps and dependency flags, and limits the number in flight. It models a 32 KiB eight-way LRU cache with 64-byte lines, 4-cycle hits, 100-cycle misses, 12 miss slots and one new transfer per 4 cycles. A demand can join an outstanding fetch. All transfers share the same queue. Fills and earlier predictions are processed before same-cycle demands.
- For equal work the throughput ratio is baseline cycles divided by candidate cycles. Results use the geometric mean of per-trace ratios, with equal trace weights. The deadline is the final demand retirement. Stores, branch recovery, TLB misses, contention with other cores, dynamic frequency and heat are omitted.
- [Raw counters](results.csv) cover all 192 fixed-window and sensitivity runs. Regenerate them with `python experiment.py --sweep --markdown RESULTS.md --csv results.csv`. Run `python redesign.py` to print the separate window comparison.

### Replay an external trace

```csv
pc,address,gap,dependent
0x100,0x4000,4,0
0x100,0x4040,4,0
0x104,0x8040,2,1
```

Use `python experiment.py --trace loads.csv --window 8`. Each row gives a four-byte-aligned instruction address, a data byte address below 2^48, the minimum cycles until the next issue, and whether this access needs the previous result. Export only traces you are authorized to share. The [native probe](probe.c) outputs aggregate timing, which is separate from this trace format.

## Mission 2 · Kirin redesign

[The evidence and CPU proposal](KIRIN.md) distinguish single-thread performance gaps from contention under simultaneous multithreading. The [issue controller](smt_issue.v) gives foreground work priority while bounding background wait. The [bank mapper](bank_map.v) changes the placement of tile words across 16 scratchpad banks. [The graphics experiment](BANKING.md) includes cases where that change backfires.

## Hardware checks

```sh
python verify.py --rtl
yosys -p "read_verilog delta_table.v prefetch_engine.v load_window.v; synth -top read_frontend -noabc; check -assert"
yosys -p "read_verilog smt_issue.v; synth -top smt_issue -noabc; check -assert"
yosys -p "read_verilog bank_map.v; synth -top bank_map -noabc; check -assert"
```

Verification covers functional behavior and generic synthesis. Physical timing closure, SRAM mapping, energy, area and sustained-device validation remain open. The next decision requires representative native traces, a calibrated baseline and matched power and thermal limits.
