# Mission 6 CPU and memory protection

[Results](m6_results.md) · [Boot assets](BOOT.md) · [CPU](m6_rv32.v) · [SoC](m6_soc.v)

This is a single-hart, little-endian RV32IMAC research processor. It extends
Mission 5's integer lanes, atomic operations, polled UART, timer and Linux
testbench. The added supervisor mode and translation hardware let the Linux
kernel control the physical memory visible to each process.

```mermaid
flowchart TD
    PC[Virtual PC] --> IT[Instruction TLB]
    IT --> IF[Physical 16-byte fetch window]
    IF --> DEC[RV32C expansion and four integer lanes]
    DEC --> REG[In-order prefix retirement]
    DEC --> DT[Four read ports on replicated data TLB]
    IT -->|Miss| PT[Shared Sv32 walker]
    DT -->|Head miss| PT
    PT --> RAM[Exclusive SRAM]
    DT --> RAM
    DT --> IO[Slot zero UART and timer]
    REG --> CS[Privilege and trap control]
    CS -->|SATP and fences| IT
    CS -->|SATP and fences| DT
    CS --> PC
```

## From reset to protected userspace

1. The [M-mode firmware](m6_sbi.S) reserves scratch space outside the kernel
   mapping, sets exception and interrupt delegation and enters S mode with
   paging off. It implements the legacy SBI services needed on this board.
   An M-mode timer interrupt disables MTIE and sets STIP. Linux receives the
   delegated supervisor interrupt and rearms the timer through an ECALL.
2. Linux constructs its own Sv32 page tables. The [CSR file](m6_csr.v)
   implements `satp`, machine and supervisor trap state, counters, privilege
   checks, MRET, SRET and SFENCE.VMA. The first instruction page fault after
   Linux enables paging transfers control to the kernel's virtual mapping.
3. Linux loads [a static /init](m6_init.S) from an external initramfs. This
   program uses write, mmap, clone, waitid, mprotect and exit through normal
   Linux system calls. A parent and four children exercise private mappings,
   denied stores, a kernel-range read and execution from a writable data page.
   Each child runs with separate address-space state. The parent verifies
   the PID, reason and status from waitid plus the unchanged parent word.
4. The [host](m6_sim.cpp) checks UART output, cause codes and retired U-mode
   instructions. It counts distinct root page numbers observed on U-mode
   retirement. A recycled root can be used by more than one child, so the
   count is a lower bound on distinct processes.

## Sv32 semantics

[The MMU](m6_mmu.v) uses a shared hardware walker, a 32-entry instruction
TLB and four identical 32-entry data TLB replicas with one common refill.
Each entry caches a single 4 KiB slice, even for a 4 MiB leaf. All replicas
are direct mapped. The core stalls when a head request misses. Each PTE
read costs one additional walk cycle after the request cycle. A younger
miss ends the bundle and retries as the oldest instruction. A store hit
without a dirty bit re-enters the walker.

| Mechanism | Rule |
| --- | --- |
| Bare or machine fetch | Use the virtual address as physical. MPRV can select a lower effective privilege for data. |
| Address spaces | Preserve all nine ASID bits. Flush every entry on any SATP write or legal SFENCE.VMA, including selective fences and global mappings. This permits untagged TLBs. |
| First level | Index 1,024 four-byte PTEs by VA bits 31–22. A 4 MiB leaf requires an aligned physical base. |
| Second level | Use bits 21–12 for a 4 KiB leaf. Reject a pointer at the final level, invalid PTEs, W without R and non-leaves with U, A or D set. |
| Permissions | Check U/S and R/W/X on both refill and hit. MXR permits reads of executable pages. SUM permits supervisor data accesses to user pages. Supervisor fetch from a user page remains forbidden. |
| Accessed and dirty | Update A and, for a store, D on permitted leaf walks. There is one writer and all normal retirement stops while the walker owns the PTE port. This serialization would require arbitration with another hart or DMA. |
| Faults | Causes 12, 13 and 15 identify instruction, load and store page faults. Inaccessible PTE memory and unsupported high physical bits generate access faults. Bad addresses retain the faulting VA. |
| Cross-page fetch | An instruction starting at offset 4094 can span nonadjacent frames. Preserve its first halfword, translate the next VA separately and reassemble it. If that fails, EPC points at the instruction and TVAL at the missing half. |

The page walker checks the 22-bit physical page number before using the
board's 32-bit address bus. RAM occupies 128 MiB at `0x80000000` in the
Sv32 run. Only the first 64 MiB are enabled in the legacy boot. Mapping an
unimplemented physical address cannot wrap it into an accessible RAM word.
The firmware is trusted, and the kernel owns the page tables. There is no
PMP boundary against a compromised supervisor, DMA, SMP, guest virtualization,
external interrupt controller or side-channel protection. The kernel's
optional kernel-text hardening is separate from process isolation.

## Four-slot execution

The core advances over a contiguous prefix of up to four 16- or 32-bit
instructions. Each integer result can feed the following slots. A dependency
on a prior load, a taken control transfer, conflicting memory accesses, a
page boundary or a younger exception ends the prefix. Older writes retire
before the faulting instruction is retried at the head. Later writes to the
same register take precedence. A store to the current physical instruction
page also stops further issue. Multiplication, division, atomics, system
instructions and I/O execute alone. The LR/SC monitor uses physical words.

The simulator provides a 128-bit fetch window, four independent 32-bit
read-before-write data ports and a walker port. The SRAM contract is ideal.
The CPU computes virtual and physical addresses, masks, store values, PTE
updates, traps and timing. The host supplies bytes, applies strobes at clock
edges and observes the serial link. It never substitutes a guest instruction,
answers a syscall, supplies a translation or skips idle clocks.

Relative to Mission 5 the wider fetch and data interfaces, extra read and
write bandwidth and longer forwarding chain have hardware costs. The
cycle results assume equal frequencies. Physical design, memory arbitration,
cache misses, power and maximum clock frequency remain open questions.

## Reference contracts

* [RISC-V supervisor ISA and Sv32](https://docs.riscv.org/reference/isa/priv/supervisor.html)
* [RISC-V machine ISA](https://docs.riscv.org/reference/isa/priv/machine.html)
* [Linux RISC-V boot requirements](https://docs.kernel.org/arch/riscv/boot.html)
* [Linux 5.15 generic syscall table](https://github.com/torvalds/linux/blob/v5.15/include/uapi/asm-generic/unistd.h)
* [Mission 5 design and platform](../mission5/m5_design.md)
