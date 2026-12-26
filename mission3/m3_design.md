# Mission 3 · Single-core CPU design

[Huawei lists the Kirin 9050 Pro in the Mate XT 2](https://consumer.huawei.com/cn/phones/mate-xt-2-ultimate-design/specs/). [Mission 2](../KIRIN.md) identified a single-thread gap in published benchmarks, which motivates the experiment. Those benchmarks cannot identify the internal bottleneck. This independent hardware design tests whether issuing more work per thread and overlapping stores with computation improve a small integer workload.

The project provides all synthesizable source for the prototype. It does not reproduce the proprietary processor, boot phone software or implement a complete Arm architecture profile. No vendor source or phone benchmark was used to set pipeline timing.

## Hardware boundary

```mermaid
flowchart TB
  I[Instruction line bus] --> IC[1 KiB I-cache]
  BTB[64-entry predictor] --> F[Two-instruction fetch]
  IC --> F
  F --> Q[Four-entry queue]
  Q --> A[Older integer lane]
  Q --> B[Younger integer lane]
  RF[31 registers and SP plus NZCV] --> A
  RF --> B
  A -->|optional forwarding| B
  A --> M[Iterative multiply and divide]
  A --> D[Shared data port]
  B --> D
  D --> DC[1 KiB D-cache]
  DC --> S[Four-entry write buffer]
  S --> DM[Data line bus]
  A --> R[Ordered retirement]
  B --> R
  M --> R
  DC --> R
  R --> RF
  R -->|train on commit| BTB
  R -->|redirect| F
```

| Module | Responsibility |
|:-------|:---------------|
| [m3_cpu](m3_cpu.v) | Synthesizable top with two external memory ports, retirement trace and register inspection |
| [m3_fetch](m3_fetch.v) | Next-PC selection, branch target buffer, fetch queue and redirect recovery |
| [m3_core](m3_core.v) | Register file, issue, dependency checks, memory formatting, faults and retirement |
| [m3_execute](m3_execute.v) | Two instances of the combinational A64 integer lane |
| [m3_math](m3_math.v) | Single outstanding multi-cycle multiply-add or divide |
| [m3_cache](m3_cache.v) | Direct-mapped split L1 caches with 16-byte lines |
| [m3_stores](m3_stores.v) | Four-entry in-order store queue with empty-queue fall-through |

### Control and issue

The front end requests consecutive instruction pairs. Both PCs index a tagged, direct-mapped target table with two-bit saturating direction counters. A predicted first-slot jump discards the second fetched instruction. A four-slot FIFO records each instruction's PC and predicted successor. Only retiring branches update the table. A different actual successor discards the queued path and restarts fetch. With prediction disabled, fetch always advances sequentially.

The backend combines operand read, execution and retirement. The oldest instruction issues first. A second may join if the first is sequential, neither is exceptional, and there is at most one memory operation. A branch can end a pair. A load-use dependency always splits the pair. With bypass enabled the first ALU can forward its register result or flags directly to the second lane. Two writes to the same register leave the younger result. An in-flight memory pair waits together until its single request is accepted.

Multi-cycle arithmetic waits for the oldest position. Multiplication shifts and adds with an optional accumulator. Division uses restoring division on magnitudes with sign correction. W and X instructions take 32 or 64 calculation steps plus request and retirement edges. Division by zero returns zero. The minimum signed value divided by −1 returns that minimum value. This implementation favors a small arithmetic unit, so multiply-heavy code can see little benefit from the second lane.

### Implemented instruction families

Instructions are 32-bit words in little-endian memory. X registers are 64 bits, and W writes zero the upper half. Register 31 denotes SP or zero according to the encoding.

- ADD, ADDS, SUB and SUBS with immediates or shifted registers. AND, ORR, EOR, ANDS and inverted variants with shifted registers.
- MOVZ, MOVN, MOVK, SBFM, UBFM, CSEL, CSINC, CSINV, CSNEG. Aliases work when their underlying encodings are supported.
- MADD, MSUB, UDIV and SDIV in W and X forms, including MUL and MNEG aliases.
- B, BL, B.cond, CBZ, CBNZ, TBZ, TBNZ, BR, BLR, RET and NOP.
- Naturally aligned byte, halfword, word and doubleword integer LDR/STR with unsigned scaled offsets or LDUR/STUR with signed unscaled offsets. Narrow loads zero-extend.
- HLT #0 stops the harness. Other unsupported encodings stop with an illegal-instruction status.

The prototype omits virtual memory, exception levels and vector entry, interrupts, security states, system registers, barriers, atomics, SIMD, floating point, cache coherence and many A64 encodings. It has no operating-system ABI. Treat the ports as private, ordinary memory. No device I/O, self-modifying code, concurrent writers or bus errors are supported.

## Connecting memory

Use `m3_cpu` with an active-high synchronous reset for at least one rising edge. The reset PC defaults to zero. All registers, SP and NZCV start at zero. Reset invalidates the predictor and caches and discards queued stores. Coordinate reset with the bus and drain writes before reset when persistence matters.

- The independent `im_*` and `dm_*` ports use 64-bit, 16-byte-aligned byte addresses and 128-bit data. A transfer completes on a rising edge with valid and ready both asserted. Responders supply read data on that edge. The CPU holds a request stable until completion or reset.
- An all-zero `dm_mask` reads a line. Other masks write enabled bytes of `dm_wdata`, with bit 0 selecting the least significant byte at the lowest address. A fill may consume multiple wait cycles. An instruction fill can finish after a redirect without retiring wrong-path work.
- D-cache loads allocate on miss. Stores write through and only update a resident line. A buffer accepts posted stores in order. A load hit can read an updated line while its write drains. A load miss waits for all older writes. The buffer can accept a new write on the same edge that frees a full queue slot.
- Sample `retired` and `pc0` / `pc1` at rising edges. The count is 0, 1 or 2. Read the stopped register file using `debug_index` and `debug_value`. Index 31 is SP. `nzcv[3:0]` is ordered N, Z, C, V.
- `stopped` means architectural execution stopped and posted stores drained. A speculative instruction refill can remain outstanding. Keep servicing it or reset both bus endpoints. `stop_pc` gives the instruction address. Cause 1 means HLT, 2 illegal instruction, 3 misaligned data and 4 misaligned PC or branch target. The stopping instruction never retires. These are laboratory stop codes.

## Reproduction

From this directory, use Python 3.10+ and Icarus Verilog with `iverilog` and `vvp` on PATH. Use a separate Python environment for the assembler and emulator. Yosys is needed only for generic synthesis.

```sh
python -m pip install -r m3_requirements.txt
python m3_run.py --check
yosys -s m3_synth.ys
```

Run `python m3_run.py --csv my_cycles.csv` to generate fresh measurements. Change [the assembly kernels](m3_programs.py) to experiment with other programs. The [system bench](tb_m3_cpu.v) maps code at 0 and a separate 4 KiB data page at 0x1000. Limit code to 4 KiB and end with HLT #0. [The independent reference](m3_reference.py) uses Unicorn. [The runner](m3_run.py) checks the sequence of retired PCs, last PC and stop reason, final x0–x30, SP, NZCV and all 4,096 data bytes. It also checks four fault cases with explicit expected state. Final-state comparisons do not prove intermediate values or cover every legal encoding.

### Physical implementation risks

The path from register read through two ALUs, branch resolution or cache access can limit frequency. The register file has multiple combinational reads and two potential writes. Both caches assume asynchronous reads, including two instruction lines for a crossing fetch. Practical SRAMs may require extra stages. The generic synthesis script expands memories and checks structure only. Its cell count is not physical area. Before claiming a device speedup, map memories to real macros, close timing, measure energy and run matched native workloads on a calibrated baseline with comparable cooling and power limits.
