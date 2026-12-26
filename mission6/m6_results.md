# Mission 6 measurements

[CPU and MMU](m6_design.md) · [Boot files](BOOT.md) · [Replay script](m6_bench.py)

## Mission 5 comparison

**The same Linux boot, login and shell command completed in 47.62% fewer
cycles. That corresponds to 90.91% higher throughput at equal clock.** This
exceeds the 30% target on the shared workload. The baseline is the fastest
published Mission 5 configuration, with two slots and the 64-byte UART
receive queue. Both cores ran Linux 6.1.14 NOMMU with Buildroot.

| From reset release to | Mission 5 cycles | Mission 6 cycles | Throughput change |
| --- | ---: | ---: | ---: |
| Kernel banner | 215,664 | 115,875 | +86.12% |
| First U-mode retirement | 18,721,138 | 9,582,756 | +95.36% |
| Login prompt | 33,670,963 | 16,813,924 | +100.26% |
| Shell prompt | 37,509,986 | 18,734,382 | +100.22% |
| Completed command response | 39,431,636 | 20,654,171 | **+90.91%** |

Both testbenches used the [same pinned kernel and DTB](../mission5/m5_image.py),
64 MiB address map, 16 MHz simulated core clock, 1 MHz timer, 160,000-cycle
delay before each input line and 1,600 cycles between acknowledged bytes.
The interval includes the final newline of the shell response. The command
uses split quotes to prevent a matching echo. Both runs completed 973 user
system calls. Different time spent polling and servicing timers changes the
retirement count. Mission 5 retired 55,729,309 instructions and Mission 6
retired 58,305,098. We also reran the Mission 5 simulator and matched its
published counter and console logs after carriage-return normalization.

| Evidence | Serial transcript | Cycle counters |
| --- | --- | --- |
| Mission 5 dual issue | [UART](../mission5/uart2.txt) | [Counters](../mission5/counters2.txt) |
| Mission 6 four issue, same guest | [UART](legacy_uart.txt) | [Counters](legacy_counters.txt) |

Throughput change is `old cycles / new cycles - 1`. Cycle reduction is
`1 - new cycles / old cycles`. One deterministic simulation per
configuration supplies each table entry. This comparison measures the
whole design change, including four issue slots, 16-byte fetch and four
ideal SRAM data ports. Mission 5 provides eight fetch bytes and one data
port. The clock is an assumption and both hosts provide zero-wait SRAM.
The measured gain cannot be attributed to the MMU, which stays disabled
for the shared guest.

## Linux with virtual memory

The new CPU booted Linux 5.15.43 with Sv32 in Verilator. Linux entered
userspace at cycle **43,213,449** on the four-wide design. The last serial
newline of `M6_ISOLATION_PASS` arrived at cycle **46,985,730**. Every one
of the 3,426,194 user instructions retired with translation enabled.

| Guest action | Observed outcome |
| --- | --- |
| Write a private page after clone | The child read back its new value and exited with 42. The parent still read its original word. |
| Write to a page after mprotect removed write permission | User store page fault at `0x95bbc000` and SIGSEGV |
| Load from the kernel range | User load page fault at `0xc0400000` and SIGSEGV |
| Jump to a valid return instruction in writable, non-executable memory | User instruction page fault at `0x95bbc004` and SIGSEGV |

Addresses above come from the four-wide trace. Address randomization can
change them. The kernel reports the intentional faults on the serial console.
The parent checks all four results before printing its completion marker.
The three distinct physical roots observed at U-mode retirement include
reuse across children. The five ASID values in the trap log show separate
translation contexts. Page faults also occur for normal demand paging
and copy-on-write. The guest's reported kernel memory protection setting
concerns kernel image hardening. These experiments check isolation between
user processes and access from user mode. They do not establish a hardened
kernel or a complete platform security assessment.

### Same Sv32 workload at two issue widths

Both runs reached the same isolation marker. Enabling four slots instead
of two within Mission 6 delivered **59.09% higher throughput** and
**37.14% fewer cycles** at equal clock on the Sv32 test. This
separate comparison holds the hardware design constant and changes the
issue limit. Mission 5 lacks supervisor mode and cannot boot this image.

| Metric | [Dual issue](dual_counters.txt) | [Four issue](mmu_counters.txt) |
| --- | ---: | ---: |
| First U-mode retirement | 70,943,353 | 43,213,449 |
| Reset through final marker | 74,751,322 | 46,985,730 |
| Retired instructions | 130,370,221 | 130,270,671 |
| Retired U-mode instructions | 3,288,353 | 3,426,194 |
| Distinct user page-table roots | 3 | 3 |
| Walker cycles | 1,251,494 | 1,241,138 |
| TLB refills | 1,251,120 | 1,240,765 |
| A/D updates | 4 | 4 |
| Page faults across all modes | 15 | 15 |
| Supervisor timer interrupts | 453 | 285 |
| Serial evidence | [Dual log](dual_uart.txt) | [Four-wide log](mmu_uart.txt) |

The [firmware](m6_sbi.S), [init process](m6_init.S), kernel, DTB, clock,
memory system and board are identical between the two widths. The guest
uses the Linux time64-compatible waitid syscall. The simulation includes
timer activity and guest polling while serial output drains.

| Input | SHA-256 |
| --- | --- |
| Kernel | `9feee94f9fbb3f9a761485fb982c78977594d9c0db8b0b411b5677dfb5efc325` |
| DTB | `d2287595e896982e2dce84ee06610825976f16709f3118a65cfb533e40758bc2` |
| SBI firmware | `8ee4cbebd644916a95f6b051a26a0299f9ac111d54fecfa2463a2a31dee8ce55` |
| External initramfs | `f5b96acc67cd39f0256cad3613c5b6969e7a498caeef4565dbeba671f9771ae4` |

## Verification and cost

* [Directed and differential test output](test_results.txt) includes 274
  privileged CSR checks, 207 MMU checks with four hardware PTE updates,
  and [integrated page-boundary and permission cases](tb_m6_protect.v).
  The integrated test checks the precise fault address for a split instruction,
  execution across nonadjacent frames, a store to a read-only page and a
  user read from a valid supervisor-only mapping.
* [Compressed decoder testing](m6_rvc_test.py) covers all 65,536 halfwords.
  [Differential testing](m6_diff.py) compares PC, register snapshots, ordered
  store bytes and final memory with Unicorn 2.1.4. Three seeds ran at one,
  two and four slots. Each width retired 2,850 instructions with 1,117 bytes
  of stores. These synthetic programs run in bare mode.
* [Yosys 0.72 synthesis](m6_synth.ys) with `synth -noabc` and `check -assert`
  found zero problems and 71,061 generic logic cells for the board, versus
  [36,600 for Mission 5](../mission5/m5_results.md). This excludes external
  memory. The counts do not establish routed area, clock rate or power.
* Verilator 5.054 and GCC 16.2 compiled the simulation on Windows using C++20.
  GNU RISC-V binutils 2.47 assembled the guest. The Windows runs used native
  build commands. The equivalent GNU Make workflow is supplied for POSIX
  systems and has not been run as a unit here. Icarus reports a timescale
  warning for the delay-free combinational decoder.

Use `python3 -B m6_bench.py --replay` to validate the saved evidence and
recompute the ratios without running the simulator. See the [overview](README.md)
for fresh builds and full reruns. Results concern this single-hart RTL
platform only. No commercial processor or physical hardware was measured.

The replay and fresh Mission 6 benchmark commands both read the published
Mission 5 control. To rerun that control from source, use `make images` in
Mission 6 followed by `make -C ../mission5 bench` with the default caches.
