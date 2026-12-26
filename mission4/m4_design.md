# Mission 4 microarchitecture

[Project overview](README.md) · [Verilog top](m4_cpu.v) · [Boot kernel](m4_kernel.S) · [Measurements](m4_results.md)

The core implements a subset of A64. It builds on [Mission 3](../mission3/m3_design.md) and keeps its dual integer issue lanes, predictor, iterative integer multiply/divide, split caches and posted writes. This directory contains the complete hardware sources for the experimental core. It has no vendor RTL or dependency on files under Mission 3.

## Execution and retirement

```mermaid
flowchart TB
    VA[Fetch PC] --> I[Instruction TLB]
    I --> IC[1 KiB physical I-cache]
    IC --> Q[Four entries with PC and fault status]
    Q --> A[Head instruction]
    Q --> B[Second integer lane]
    A --> ALU[Integer lane and iterative math]
    A --> V[32 x 128-bit registers]
    V --> E[Packed integer unit]
    V --> F[Four FP32 or two FP64 lanes]
    A --> S[EL1 and EL0 control]
    A --> X[Exclusive monitor]
    I -. miss .-> W[Three-level page walker]
    D[Data TLB] -. miss .-> W
    W --> PT[64-bit descriptor port]
    X --> D
    V --> D
    ALU --> D
    B --> D
    D --> DC[1 KiB physical D-cache]
    DC --> P[Four posted stores]
    S --> VA
```

[m4_core.v](m4_core.v) issues ordinary independent integer operations in pairs. The second lane can receive the older lane's register and condition results in the same cycle. Loads cannot forward to the second lane. A branch in the first lane, dependencies without forwarding or a shared resource conflict force single issue. Integer multiply/divide, system instructions, atomic operations and vector instructions occupy the head alone. With translation enabled, memory operations also require the head. This makes a precise data abort possible before a younger instruction writes architectural state.

[m4_fetch.v](m4_fetch.v) fetches up to two instructions per cycle, with a 64-entry branch predictor and four queued instructions. A fetch ending at page offset 0xffc cannot take its second word from the next physical page. The next virtual address gets a fresh translation. A fetch fault is queued with its PC. A taken branch can discard it without entering the kernel. An interrupt waits until an in-flight instruction finishes, including both beats of a Q transfer. The next head PC is the restart address.

## OS profile

[m4_system.v](m4_system.v) resets into EL1h with IRQ masked, translation disabled and FP access disabled. It supports EL0t via ERET. Each exception banks the user stack pointer on a change of level and saves ELR_EL1 and SPSR_EL1. Only NZCV, the I mask and the mode bits are modeled in saved PSTATE. There is one EL1 exception register bank. A handler must preserve it before permitting nesting.

| Event | Vector relative to VBAR_EL1 | Saved return PC |
|---|---|---|
| EL0 synchronous | 0x400 | Next instruction for SVC, offending PC for faults |
| EL0 IRQ | 0x480 | First unexecuted instruction |
| EL1h synchronous | 0x200 | Same rule as EL0 |
| EL1h IRQ | 0x280 | First unexecuted instruction |

* **Control** includes VBAR_EL1, ELR_EL1, SPSR_EL1, ESR_EL1, FAR_EL1, SP_EL0, CurrentEL, DAIF.I, NZCV, TPIDR_EL0, CPACR_EL1.FPEN, FPCR and FPSR. DAIFSet and DAIFClr support immediate 2. SVC carries its 16-bit immediate in ESR. HLT #0 stops at EL1 and traps at EL0. Invalid opcodes trap with EC zero. PC alignment faults are reported at the branch.
* **Time** uses a 64-bit counter incremented once per active clock cycle. CNTPCT_EL0 and CNTFRQ_EL0 are readable in both modes. CNTFRQ is a nominal model parameter of 1 MHz. It is unrelated to the maximum physical clock. CNTP_CTL_EL0, CNTP_CVAL_EL0 and CNTP_TVAL_EL0 control a level interrupt. The external IRQ input latches pulses until service and coalesces pending events. WFI waits for either source.
* **Ordering** uses an in-order core with store drain on DSB, DMB, map changes, IC IALLU and TLBI VMALLE1. ISB flushes queued instructions. IC IALLU invalidates the instruction cache and discards an outstanding stale fill. Use DSB, IC IALLU, DSB and ISB after writing executable memory.
* **Exclusives** in [m4_atomic.v](m4_atomic.v) cover naturally aligned single-register W/X LDXR, LDAXR, STXR, STLXR, LDAR, STLR and CLREX. Atomic memory operations drain older stores first. A reservation matches the physical word and width. Another local store, CLREX, an exception, a context change or a failed exclusive store clears it. The core checks permissions even for an unsuccessful STXR and suppresses its cache write. This local monitor assumes a single CPU and no DMA writers.

### Translation and protection

[m4_mmu.v](m4_mmu.v) implements 39-bit low virtual addresses through TTBR0_EL1 and up to 48 physical address bits. SCTLR_EL1.M enables translation. TCR_EL1 reads as 25 for the fixed geometry. MAIR_EL1 stores a value but the caches use one normal-memory policy. For each miss the walker uses VA bits 38–30, 29–21 and 20–12 to read three 64-bit descriptors. It prioritizes data requests when idle. Separate direct-mapped 16-entry instruction and data TLBs cache successful and failed translations. Each lookup checks the current mode and access type.

| Descriptor or condition | Interpretation |
|---|---|
| L1/L2 and L3 bits 1–0 | 11 for a table and final 4 KiB page respectively |
| L3 bits 47–12 | Physical page number |
| L3 bits 6, 7 and 10 | EL0 permitted, read only and access flag |
| L3 bits 53 and 54 | EL1 and EL0 execute-never |
| Fault codes | 0x01 address size, 0x05–07 missing translation, 0x0b access flag, 0x0f permissions, 0x21 alignment |

After changing descriptors, use DSB SY, TLBI VMALLE1, DSB SY and ISB. Writing TTBR0_EL1, TCR_EL1 or SCTLR_EL1 also flushes translations. A walker response arriving after invalidation cannot refill the old entry. The implementation omits block descriptors, TTBR1, ASIDs, hierarchical restrictions, hardware AF updates, memory attribute enforcement and stage 2. The permission tests cover this limited architectural model. They establish no side-channel isolation.

## SIMD and floating point

[m4_vector.v](m4_vector.v) holds V0–V31 and the five low FPSR exception bits. Loads and stores use unsigned scaled offsets. S and D use one 64-bit memory beat. Aligned Q transfers use two beats, with load writeback on the final beat. The alignment rule prevents crossing a page halfway through an operation. Scalar register writes clear unused high bits.

| Family | Implemented forms |
|---|---|
| Packed integer | ADD and SUB with 16B, 8H, 4S or 2D arrangements, independent wrapping carries |
| Logic | AND, BIC, ORR, ORN, EOR, BSL, BIT, BIF on 16B |
| Transfers | DUP from GPR, UMOV, FMOV between S/W and D/X, high D lane transfers, register moves |
| Floating point | FADD, FSUB and FMUL on S, D, 4S and 2D |
| Memory | LDR and STR of S, D or Q with natural alignment |

[m4_fp.v](m4_fp.v) instantiates four binary32 lanes and two binary64 lanes. Scalar arithmetic activates lane zero. The first cycle computes and captures the result and flags, and the second commits them. Finite operands use integer significands, alignment with sticky bits, a full product, normalization and one rounding step. The fixed policy is round-to-nearest ties-to-even, gradual underflow, tininess before rounding and default quiet NaNs. FPSR accumulates the active lanes' flags. FPCR reads with DN set and writes do not change the policy. There is no FMA, divide, square root, conversion family, FP exception delivery or full Advanced SIMD implementation. The combinational multiply and normalization path is a timing risk.

## Connecting the core

Instantiate `m4_cpu` with synchronous active-high reset held for at least one rising edge. The default reset PC is zero. Set `SYSTEM=1` for the kernel. `SYSTEM=0` bypasses privilege and translation, enables FP, and turns faults into simulation stop codes. DUAL, BYPASS, PREDICT and POSTED default to one.

| Top-level interface | Contract |
|---|---|
| im | 16-byte aligned physical address, 128-bit read |
| dm | 16-byte aligned physical address, 128-bit data, little-endian 16-bit byte mask, zero for read |
| pt | 8-byte aligned physical address, 64-bit descriptor read |
| irq | Synchronous external interrupt request |
| stopped and cause | Drains pending writes, I fills and descriptor reads before reporting stop. Cause 1 is HLT. Flat mode also reports illegal, data alignment and branch alignment as 2, 3 and 4. |
| debug_index | Selects an X register or SP and corresponding V register. PC and retire count expose the current retirement group. |

Each port holds its request through a rising edge with valid and ready high. Responders must eventually acknowledge every issued request, including speculative instruction and descriptor reads. Reset aborts transactions and requires the memory model to reset its handshake state. The two 1 KiB direct-mapped caches use physical tags and 16-byte lines. Data stores write through and do not allocate a missing line. A load miss waits for older posted writes. There is no coherent external bus, MMIO memory type, physical fault response or debug transport.

## What boots

[m4_boot.py](m4_boot.py) expands the frame macros and places the [kernel and tasks](m4_kernel.S) into 128 KiB of simulated RAM. A loader supplies two page trees. The CPU itself configures translation, schedules tasks, services faults and writes a demand-page descriptor. The assembly saves X0–X30, all 32 vectors, SPSR, ELR, SP_EL0, FPSR and TLS. Each frame holds its own TTBR0. Both tasks use VA 0x6000 with separate backing pages. They request a timeslice with SVC 1, yield with 2, finish the second task with 3 and terminate the run with 4. Timer interrupts switch tasks without relying on a user yield. Each result includes register, stack, protection and page-remapping checks.

This is a small, fixed two-task kernel for validation. General-purpose operating systems need substantially broader instruction and system-register coverage, a platform interrupt controller, boot firmware, platform description, device support and a complete memory model. No Linux, Android or HarmonyOS image has booted on this core. See the [Linux arm64 boot protocol](https://docs.kernel.org/arch/arm64/booting.html), Arm's [exception model](https://developer.arm.com/-/media/Arm%20Developer%20Community/PDF/Learn%20the%20Architecture/Exception%20model.pdf) and [memory management guide](https://developer.arm.com/-/media/Arm%20Developer%20Community/PDF/Learn%20the%20Architecture/LearnTheArchitecture-MemoryManagement-101811_0100_00_en.pdf) for context.
