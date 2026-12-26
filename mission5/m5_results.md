# Linux boot results

[Architecture](m5_design.md) · [Raw cycles](m5_cycles.csv) · [Single-issue console](uart1.txt) · [Dual-issue console](uart2.txt)

**Reset through a successful shell command took 53,245,240 cycles at width one and 39,431,636 cycles at width two.** This is 35.03% higher throughput at equal clock and 25.94% fewer cycles. Both buffered runs executed the same Linux 6.1.14 NOMMU kernel and Buildroot userspace in Verilated RTL.

## Milestones

| End of interval from reset release | Single cycles | Dual cycles | Throughput gain | Fewer cycles |
|---|---:|---:|---:|---:|
| Linux banner prefix | 346,375 | 215,664 | +60.61% | 37.74% |
| First instruction retired in user mode | 28,904,205 | 18,721,138 | +54.39% | 35.23% |
| Buildroot login prompt | 46,526,366 | 33,670,963 | +38.18% | 27.63% |
| First shell prompt | 50,364,379 | 37,509,986 | +34.27% | 25.52% |
| Shell command response complete | 53,245,240 | 39,431,636 | +35.03% | 25.94% |

The speedup ratio is single cycles divided by dual cycles. Subtract one to obtain throughput gain. The reduction in elapsed cycles uses one minus dual cycles divided by single cycles. The two percentages answer different questions. A 30% throughput increase requires at most 76.92% of the original cycles at equal clock.

## What counts as a completed run

The [harness](m5_sim.cpp) starts the counter on the first rising edge after synchronous reset. It loads the unmodified kernel and board description before reset. Boot includes early initialization, the real kernel timer, unpacking the root filesystem, launching /init, starting the Buildroot console, a local login, shell startup and a command. The shell executes the following line.

```sh
uname -s; echo M5_''Linux_PASS
```

The guest must transmit a line containing Linux followed by the full completion marker. The two adjacent quotes ensure that the echoed input cannot count as that marker. The last newline on the UART ends the measurement. The harness adds the same 160,000-cycle delay before each input line and waits 1,600 cycles after each acknowledged character. It never jumps the clock forward while Linux waits for input.

| Counter | Single issue | Dual issue |
|---|---:|---:|
| Retired instructions | 53,243,955 | 55,729,309 |
| Two-instruction retirements | 0 | 16,298,880 |
| User instructions | 1,251,463 | 1,251,463 |
| User system calls | 973 | 973 |
| Timer interrupts | 311 | 233 |
| Other traps | 1 | 1 |

The [single](counters1.txt) and [dual](counters2.txt) counter logs record milestones and periodic progress. Each cycle retires one or two instructions or takes a trap. [The verifier](m5_bench.py) checks this identity along with the ordering of the milestones and console output. The published transcripts normalize carriage returns. Timing can change how many timer interrupts and polling instructions execute.

## Serial control experiment

The first receiver exposed one byte directly. Linux polled the serial port between characters. After the initial run we added a 64-byte receive FIFO and repeated both widths. The input bytes, guest image, timer, memory, measurement endpoints and instruction logic stayed the same. The FIFO changes when the serial link can acknowledge an incoming byte. No receive wait is removed from the measured interval.

| Receive path | Issue width | Reset to shell | Reset to command response |
|---|---|---:|---:|
| Direct | One | 54,204,338 | 85,884,924 |
| Direct | Two | 41,350,002 | 72,070,626 |
| FIFO | One | 50,364,379 | 53,245,240 |
| FIFO | Two | 37,509,986 | 39,431,636 |

With direct input, dual issue improved throughput by 31.09% through the shell prompt and 19.17% through command completion. With buffered input, the command comparison improves to 35.03%. At width two alone the FIFO reduced total cycles by 45.29%. Combining both changes reduced total cycles by 54.09% versus single issue with direct input. That combined comparison includes the peripheral improvement.

[Direct data](m5_direct.csv) · [Single console](direct_uart1.txt) · [Dual console](direct_uart2.txt) · [Single counters](direct_counters1.txt) · [Dual counters](direct_counters2.txt)

The direct runs used the original unbuffered source before adding the optional FIFO. The final RTL exposes that path as RX_FIFO=0. To compare it with the saved evidence run `make direct`. Replay the saved logs alone with `python3 m5_bench.py --replay --direct`.

## Interpretation and limits

Each receive path used one compiled model and one deterministic boot at each issue width. The control is the new RV32 core restricted to single issue. The comparison does not use Mission 4, a Kirin processor or a software emulator as its baseline. These results measure a specific Linux boot and shell workload. They do not establish general application performance.

The 64 MiB memory model supplies the instruction window and data word without wait cycles. Both variants use the same modeled clock, serial behavior, image hashes and boot arguments. A hardware result would also need frequency constraints, realistic SRAM timing and power measurements. At these measured cycle counts, retaining 30% higher throughput requires the dual configuration to run at least 96.27% as fast in clock frequency as the scalar one.

## Verification and tools

* Verilator 5.054 translated the Verilog to C++. GCC 16.2 compiled the model and harness on Windows with C++20 and -O2. The host build used the native Verilator binary and direct compiler invocation. The Makefile provides the conventional GNU Make build for other setups.
* Icarus Verilog checked both profiles, 67 lane tests, 87 CSR checks, UART polling at both widths and 870 FIFO assertions with 225 ordered bytes. Three generated programs matched Unicorn 2.1.4 in both configurations. The oracle checked 4,740 retired PCs and 1,609 stored bytes per configuration plus final register and data memory contents.
* Yosys 0.72 synthesized the RISC-V profile and passed the structural check. The generic mapping contains 36,600 cells before physical technology mapping. External RAM is excluded. Physical area and timing remain unmeasured.
