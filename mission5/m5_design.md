# Mission 5 architecture and Linux boot contract

[Overview](README.md) · [Profile selector](m5_cpu.v) · [Linux board](m5_soc.v) · [Measured results](m5_results.md)

## Two hardware profiles

The `RISCV` parameter on [m5_cpu.v](m5_cpu.v) selects one of two designs at elaboration. The new profile uses its own decoder, register file, execution lanes and platform. The old profile instantiates the original [Mission 4 CPU](../mission4/m4_cpu.v) with system mode enabled. No instruction-set switching occurs while software runs. The RISC-V Linux run exercises neither the A64 datapath nor its SIMD, FP or MMU hardware.

| Selection | CPU | Memory contract | Software |
|---|---|---|---|
| RISCV=1, default | RV32IMA, machine and user modes | Two-word fetch and one data word, zero wait | Linux 6.1.14 NOMMU with Buildroot |
| RISCV=0 | Mission 4 A64 subset | Independent cache-line ports and page-table port | Original protected two-task kernel |

The Linux simulation directly instantiates the same `m5_soc` used by the RISC-V branch. This keeps the A64 ports out of the Verilator harness. Both elaboration paths are checked separately.

```mermaid
flowchart TB
    MEM[64 MiB external SRAM model] -->|two words at PC| F[Fetch window]
    F --> A[Older RV32I lane]
    F --> B[Younger RV32I lane]
    A -->|integer bypass| B
    F --> M[Multiply and divide]
    F --> X[Atomics and reservation]
    F --> CSR[CSR file and trap entry]
    A --> G[In-order issue and retirement]
    B --> G
    M --> G
    X --> G
    CSR --> G
    G --> R[Integer registers and PC]
    G --> D[One 32-bit data port]
    D --> MEM
    D --> UART[Polled UART]
    D --> T[CLINT]
    T --> CSR
```

## What changes between the two measurements

Both runs use the same compiled model. The testbench selects one fixed value of `wide` before reset. Clearing it allows one instruction per cycle. Setting it lets the core attempt two consecutive instructions. There is no change to the memory response, image, device tree, timer, serial scheduling or compiler settings between measurements.

[m5_rv32.v](m5_rv32.v) checks two possible instructions at each PC. The first receives its operands from the register file with x0 forced to zero. [m5_lane.v](m5_lane.v) decodes base integer operations, loads, stores, comparisons and jumps. Lane two can consume the first ALU result immediately. The design suppresses the older write when both instructions write the same register.

The following cases keep the second instruction for the next cycle.

* A taken branch or jump redirects the first lane.
* Both instructions would use the data port. A load followed by a possible consumer also waits, including conservative matches on immediate fields.
* The first store modifies the next instruction word.
* Either operation needs the system, atomic or multiply/divide hardware.
* The younger instruction could raise an exception, including a misaligned access, bad branch target or inaccessible address. A fault at the head writes no GPR or memory.

The second lane may execute a branch if the first falls through. The design needs a 64-bit fetch window starting at a 4-byte boundary, four register reads, two write ports and a combinational bypass. These choices cost area and may reduce the achievable clock. No branch predictor, artificial penalty on the scalar control or host instruction shortcut is used.

### Integer extensions, traps and counters

[m5_math.v](m5_math.v) handles signed, unsigned and mixed multiply-high, multiply-low, division and remainder. Division by zero returns the architectural quotient and remainder. Magnitude arithmetic also handles signed minimum divided by minus one. A local monitor remembers the word address of LR.W. A following SC.W writes on a match and returns status. Other stores, exceptions and returns clear the reservation. Word AMOs read the old word and commit the new value at the edge. The single-hart synchronous store contract gives acquire/release ordering without a separate write queue. There are no other bus masters.

[m5_csr.v](m5_csr.v) implements the M/U transition, direct and vectored trap addresses, machine software and timer interrupts, trap state, scratch, cycle, time and retirement counters. Unsupported instructions and CSRs cause an illegal-instruction trap. Linux probes a PMP address register early in boot. The captured cause 2 at PC 0x8000007c is the kernel's probe of unimplemented CSR 0x3b0. The kernel resumes via its trap handler. No PMP protection is provided. WFI acts as a hint and keeps the simulated clock running. All memory writes complete at the edge, and instruction reads see updated RAM on the next cycle. FENCE and FENCE.I can retire without draining outstanding requests.

The platform implements the subset needed for this image. It has no S-mode, Sv32, translation cache, physical memory protection, external interrupt controller, SMP, DMA coherence, storage controller or network stack hardware. M/U privilege restricts CSR access. It provides no process address-space isolation. The profile is unsuitable for untrusted multi-user operation. See the [RISC-V machine-level specification](https://docs.riscv.org/reference/isa/priv/machine.html) for the broader architecture.

## Boot and serial I/O

The [Linux RISC-V boot requirements](https://docs.kernel.org/arch/riscv/boot.html) describe the initial register convention. At reset the RTL sets a0 to hart zero, a1 to the DTB address and the PC to the kernel entry. No firmware, host system-call implementation or emulator executes Linux instructions.

| Address | Hardware behavior |
|---|---|
| 0x80000000 through 0x83ffffff | 64 MiB RAM, kernel at the base. The supplied DTB advertises 0x03ffc000 bytes to Linux. |
| 0x83fff000 | Device tree in the final page |
| 0x10000000 | Polled 8250-style UART with byte registers, divisor latch, status and loopback probe support |
| 0x11000000 | CLINT software interrupt |
| 0x11004000 | 64-bit machine time comparator, two 32-bit registers |
| 0x1100bff8 | 64-bit machine timer, one tick per 16 clocks |
| 0x11100000 | System control. A write of 0x5555 or 0x7777 signals shutdown or reboot to the harness. |

The timer division models a nominal 16 MHz clock and the DTB's 1 MHz timebase. Each simulated clock advances the same amount of guest time for both widths. This convention supplies a deterministic timer, with no evidence of silicon frequency. Timer-driven kernel work can change the dynamic instruction count between configurations.

The [C++ harness](m5_sim.cpp) loads the image and device tree into a little-endian word array. At clock low it presents instruction words and samples the data address. It presents the old RAM word for loads and re-evaluates atomic write data before the rising edge. Byte strobes update memory after the edge. The harness transmits the demo guest's local account name and a shell command over RX, then inspects only RTL TX for the response. The wire carries bytes, without modeling the serial bit rate. The supplied DTB's machine model contains the word QEMU. It is a fixed device-tree string. The simulation backend is Verilator.

The board has no external UART IRQ wire. The [Linux 8250 polling timer](https://github.com/torvalds/linux/blob/v6.1/drivers/tty/serial/8250/8250_core.c#L227-L238) calls the same [receive handler](https://github.com/torvalds/linux/blob/v6.1/drivers/tty/serial/8250/8250_port.c#L1810-L1823) that checks the interrupt identification register. An initial version returned the idle value even with input waiting. Both widths reached the login prompt and ignored incoming bytes. The final RTL reports enabled receive and transmit causes with receive taking priority. [The regression](tb_m5_uart.v) checks the actual register reads and the byte handshake at both widths.

### Isolating the serial bottleneck

With the initial direct receiver, the host had to hold each input character until Linux read the data register. The next character arrived after a fixed interval. This forced the guest to wait for another polling event even when a complete line was waiting outside the CPU. At the same issue width, long idle loops inflate both cycles and retired instructions.

The default board now has a 64-byte receive FIFO. When the guest enables FIFO mode, the serial source can transfer up to 64 bytes before the guest needs to drain the queue. The handshake acknowledges a byte only when accepted. If full, the sender holds the next byte until space becomes available. Clearing or disabling the FIFO discards queued input. With FIFO mode off, the queue holds a single character. The [queue test](tb_m5_queue.v) checks full backpressure, simultaneous enqueue and dequeue, pointer wrap and order.

Set `RX_FIFO=0` to recover the original direct path. The same serial input script runs on four combinations of receiver and issue width. Run `make direct` after `make image` to reproduce the direct control or `python3 m5_bench.py --replay --direct` to check the saved control evidence. The primary issue-width comparison holds the buffered receiver constant.

## Image provenance

[m5_image.py](m5_image.py) retrieves the [pinned kernel archive](https://github.com/cnlohr/mini-rv32ima-images/blob/7da8c6e486b7d510426b5c2283cd338abcf04eb7/images/linux-6.1.14-rv32nommu-cnl-1.zip) and [pinned device tree](https://github.com/cnlohr/mini-rv32ima/blob/84858f58cb41899705e2ff2d6ee3b2d5c0795bfe/mini-rv32ima/sixtyfourmb.dts). It checks size and SHA-256 before use. The archive, kernel, root filesystem, DTB and third-party emulator sources stay outside this repository. The [upstream project](https://github.com/cnlohr/mini-rv32ima) supplies the guest artifacts. The Verilog implementation here executes the kernel directly.

| Input | Bytes | SHA-256 |
|---|---:|---|
| Image | 3,476,752 | `5f596134705d5aa8e7c8c406695a560d08faaff4a86bc715659e53cbebba6c7e` |
| board.dtb | 1,536 | `0a840b89dc793b0e9d781b69e0c2df7640747708dd2e212acd9667da6c1760d8` |
