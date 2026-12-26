# Mission 6 · Linux with Sv32 virtual memory

[CPU RTL](m6_rv32.v) · [MMU](m6_mmu.v) · [Board](m6_soc.v) · [Architecture](m6_design.md) · [Results](m6_results.md)

Mission 6 extends the Mission 5 RISC-V core with supervisor mode, a hardware page walker, separate instruction and data TLBs, compressed instructions and four-wide in-order execution. The design runs a single hart with machine, supervisor and user privilege levels.

## Two separate experiments

**Process isolation.** Linux 5.15.43 enables Sv32 and launches [a static user process](m6_init.S). It creates four children and checks private writes, read-only memory, a kernel-range load and execution from a non-executable page. The parent prints `M6_ISOLATION_PASS` only after checking each child's PID, exit status and the original memory word. See the [serial transcript](mmu_uart.txt) and [RTL counters](mmu_counters.txt).

**Performance against Mission 5.** On the same Linux 6.1.14 NOMMU boot, login and shell command, the cycle count fell from 39,431,636 to 20,654,171. That is **90.91% higher throughput at equal clock** and **47.62% fewer cycles**. Mission 5 cannot run the Sv32 guest. The four-wide core also uses more SRAM bandwidth. Physical clock frequency, power and commercial-chip performance are unmeasured.

## Reproduce

Run from this directory in a checkout that includes [Mission 5](../mission5/). Python 3.10+ alone can check the recorded evidence.

```sh
python3 -B m6_bench.py --replay
```

For fresh simulations use GNU Make, Verilator 5, a C++20 compiler and GNU RISC-V binutils with RV32 support. See [boot inputs and pinned kernel](BOOT.md). Tests also use Icarus Verilog, Python Unicorn 2.1.4 and Yosys.

```sh
make images
make test
make boot
make bench
make synth
```

Use a new output directory for repeat benchmarks, for example `make OUT=build2 bench`. The simulator models ideal SRAM and a serial cable. The Verilog performs instruction execution, address translation, interrupt delivery and device operations. This is a research board with trusted firmware and kernel. It has no PMP, multicore coherence or DMA protection.
