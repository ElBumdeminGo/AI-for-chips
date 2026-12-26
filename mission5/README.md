# Mission 5 · Booting Linux in RTL

[Boot results](m5_results.md) · [CPU selector](m5_cpu.v) · [RV32 core](m5_rv32.v) · [Linux board](m5_soc.v) · [Architecture](m5_design.md)

This project runs Linux 6.1.14 NOMMU and Buildroot on a single RISC-V hart in Verilator. The hardware implements two in-order RV32I lanes, multiplication and division, word atomics, machine and user modes, timer interrupts and a polled serial console. The host supplies 64 MiB of simulated RAM and the serial connection.

**Scope.** The new RISC-V profile runs this embedded Linux configuration without virtual memory. It lacks supervisor mode, Sv32 translation and process memory isolation. The original [Mission 4 A64 CPU](../mission4/) remains selectable at build time. Its Linux support is unchanged.

## The 30% experiment

The single-issue and dual-issue runs use the same CPU model, Linux image, device tree, memory timing and serial inputs. The timed interval starts at reset release and ends when the guest returns the result of a shell command. The verifier requires kernel startup, user instructions, timer interrupts, system calls, a Buildroot login, a shell and the output of `uname -s`.

[Single-issue console](uart1.txt) · [Dual-issue console](uart2.txt) · [Cycle counters](m5_cycles.csv)

The comparison uses equal simulated clock rates and ideal zero-wait memory. It measures the effect of issue width on this boot workload. No physical chip, Kirin comparison or frequency measurement is involved.

## Reproduce

For a quick check of the saved evidence, run `python3 m5_bench.py --replay` in this directory. This checks the transcripts and counters without invoking a simulator.

For fresh RTL runs, use Python 3.10+, Verilator 5, a C++20 compiler and GNU Make. The additional tests use Icarus Verilog and Unicorn. Synthesis uses Yosys. From a checkout of the full repository, run the following in a Python virtual environment.

```sh
cd mission5
python3 -m pip install unicorn==2.1.4
make test
make image
make bench
make synth
```

The [image loader](m5_image.py) downloads pinned upstream files to a separate cache and verifies their hashes. The [benchmark](m5_bench.py) then boots the simulator twice and checks the measured counters against the CSV. To retain new logs, run `python3 m5_bench.py build/Vm5_soc ~/.cache/ai-for-chips-m5 --logs fresh-logs` with an unused directory name.
