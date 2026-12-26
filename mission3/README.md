# Mission 3 · Dual-issue single-core CPU

An independent RTL prototype for the Kirin 9050 Pro performance study. It runs a subset of AArch64 integer instructions on one hardware thread. The implementation includes fetch, branch prediction, two execution lanes, a register file, multiply and divide, split L1 caches, a write buffer and ordered retirement.

**The 30% performance goal remains unverified against the commercial Kirin 9050 Pro.** This project uses original Verilog and a scalar configuration of the same prototype as the control. It omits the MMU, privileged execution, interrupts, floating point and SIMD required by a phone-class CPU.

## Measured in RTL simulation

With the same predictor, caches and store buffer on both cores, the dual-issue design delivered **43.49% higher throughput** at two external wait cycles and **16.35% higher throughput** at eight. These are equal-clock geometric means across ten kernels. All 288 system cases passed. Actual clock frequency and energy remain unmeasured.

[Architecture and instruction set](m3_design.md) · [Results and controls](m3_results.md) · [Top-level RTL](m3_cpu.v) · [Raw measurements](m3_cycles.csv)

## Reproduce

From this folder, use Python 3.10+, Icarus Verilog and Yosys. Install the Python packages in a virtual environment.

```sh
python -m pip install -r m3_requirements.txt
python m3_run.py --check
yosys -s m3_synth.ys
```
