# Mission 4 · Protected execution, SIMD and floating point

[Top-level RTL](m4_cpu.v) · [Architecture](m4_design.md) · [Boot kernel](m4_kernel.S) · [Results](m4_results.md) · [User-mode measurements](m4_user_cycles.csv)

This directory contains all Verilog sources for an independent single-core prototype based on [Mission 3](../mission3/). It runs a subset of A64 and boots a small two-task kernel in simulation. The commercial Kirin 9050 Pro remains a research target. **The 30% single-core improvement over the actual chip is unverified.**

## What runs

- An EL1 kernel switches between two EL0 tasks with separate page tables, timer interrupts, system calls, fault handling and demand paging. It saves integer, vector and floating-point status across switches.
- A 128-bit SIMD unit executes packed integer operations. Four FP32 lanes or two FP64 lanes execute scalar and vector add, subtract and multiply with fixed rounding.
- The CPU supports a local exclusive monitor, barriers, instruction-cache invalidation, and separate instruction and data translation caches.

The included kernel boots at six memory-delay settings. Full general-purpose OS support remains incomplete. Linux, Android and HarmonyOS have not booted on this design. The [hardware limits](m4_design.md) include partial instruction coverage, a restricted MMU and no phone platform devices.

## Performance in RTL simulation

Four matched workloads run scalar and SIMD versions on the same CPU. With up to three memory stall cycles per transfer, SIMD improves geometric mean throughput by **60.05% during user execution** and **18.30% from boot through exit**. The whole-run gain stays below 30% at every tested delay. No device timing, chip power or physical clock rate was measured.

## Reproduce

From this directory, use Python 3.10 or later with Icarus Verilog and vvp on PATH. Install the pinned Python packages in a virtual environment. Yosys is optional for synthesis.

```sh
python -m pip install -r m4_requirements.txt
python m4_boot.py
python m4_check.py --stress
yosys -s m4_synth.ys
```

Run [m4_user_bench.py](m4_user_bench.py) to check all 24 user-mode jobs or use [m4_run.py](m4_run.py) with `--check` to reproduce the 54 flat-mode rows. The combined test driver includes both.
