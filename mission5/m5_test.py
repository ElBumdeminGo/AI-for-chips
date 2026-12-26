"""Differential RV32IMA tests. Requires Icarus Verilog and unicorn==2.1.4."""

import random
import struct
import subprocess
import tempfile
from pathlib import Path

import unicorn as uc
from unicorn.riscv_const import UC_RISCV_REG_X0

ROOT = Path(__file__).resolve().parent
BASE = 0x80000000
DATA = BASE + 0x4000
EBREAK = 0x00100073


def reg(rd, a, b, fn, top=0):
    return top << 25 | b << 20 | a << 15 | fn << 12 | rd << 7 | 0x33


def imm(rd, a, value, fn=0, opcode=0x13):
    return (value & 4095) << 20 | a << 15 | fn << 12 | rd << 7 | opcode


def store(b, offset, fn=2):
    return ((offset & 0xFE0) << 20 | b << 20 | 1 << 15 |
            fn << 12 | (offset & 31) << 7 | 0x23)


def branch(a, b, fn, offset):
    return ((offset & 0x1000) << 19 | (offset & 0x7E0) << 20 |
            b << 20 | a << 15 | fn << 12 | (offset & 30) << 7 |
            (offset & 0x800) >> 4 | 0x63)


def atomic(rd, b, fn, ordering=0):
    return fn << 27 | ordering << 25 | b << 20 | 1 << 15 | 2 << 12 | rd << 7 | 0x2F


def program(seed):
    rng = random.Random(seed)
    # Define every GPR before reading it. x1 addresses the middle of data RAM.
    seq = [DATA | 0xB7, imm(1, 1, 512)]
    seq += [imm(k, 0, rng.randrange(-2048, 2048)) for k in range(2, 32)]
    # RAW in both sources, WAW, x0, store forwarding, and load/use.
    seq += [imm(0, 0, 1), imm(3, 0, -42), reg(3, 3, 3, 0),
            imm(4, 0, -128), store(4, -1, 0), imm(5, 1, -1, 0, 3),
            reg(5, 5, 3, 0), store(5, 4), imm(6, 1, -1, 4, 3), store(6, 8)]
    # Every multiply/divide operation, including MIN/-1 and division by zero.
    seq += [0x80000137, imm(3, 0, -1)]
    for b in (0, 3, 7):
        for fn in range(8):
            seq += [reg(4, 2, b, fn, 1), store(4, 16 + 4 * fn)]
    # LR/SC success then failure without reservation. Observe both status
    # registers and all nine AMO return values before reusing them.
    seq += [atomic(8, 0, 2, 2), atomic(9, 3, 3, 1), atomic(10, 2, 3),
            store(8, 64), store(9, 68), store(10, 72)]
    for i, fn in enumerate((0, 1, 4, 8, 12, 16, 20, 24, 28)):
        seq += [atomic(8, 2 + i % 6, fn, i % 4), store(8, 80 + i * 4)]
    # Backward loop, then two jumps over illegal words. JALR's target
    # includes a low bit that must be cleared before instruction fetch.
    seq += [imm(4, 0, 12), imm(4, 4, -1), branch(4, 0, 1, -4),
            0x008002EF, 0, 0x00000317, imm(7, 6, 13, opcode=0x67), 0]
    for i in range(1000):
        rd, a, b = (rng.randrange(2, 32) for _ in range(3))
        fn = rng.randrange(8)
        kind = rng.randrange(8)
        if kind == 0:
            # The skipped instruction has an observable side effect.
            cond = rng.choice((0, 1, 4, 5, 6, 7))
            seq += [branch(a, b, cond, 8), imm(rd, rd, 1)]
        elif kind in (1, 2):
            width = rng.randrange(3)
            offset = rng.randrange(-512, 512) & -(1 << width)
            if kind == 1:
                seq.append(store(b, offset, width))
            else:
                load = width + (4 if width != 2 and rng.randrange(2) else 0)
                seq.append(imm(rd, 1, offset, load, 3))
        elif kind == 3:
            seq.append(reg(rd, a, b, fn, 1))
        elif kind == 4:
            seq.append(reg(rd, a, b, fn, 32 if fn in (0, 5) else 0))
        else:
            offset = rng.randrange(-2048, 2048)
            if fn in (1, 5):
                offset = rng.randrange(32) | (1024 if fn == 5 and i % 2 else 0)
            seq.append(imm(rd, a, offset, fn))
            seq.append(reg(rd, rd, rd, rng.randrange(8)))
    return seq, rng.randbytes(1024)


def reference(words, initial):
    cpu = uc.Uc(uc.UC_ARCH_RISCV, uc.UC_MODE_RISCV32)
    cpu.mem_map(BASE, 0x5000)
    cpu.mem_write(BASE, struct.pack(f"<{len(words)}I", *words))
    cpu.mem_write(DATA, initial)
    trace, writes = [], []

    def on_instruction(machine, address, size, _):
        trace.append(address)

    def on_write(machine, kind, address, size, value, _):
        writes.extend((address + i, (value >> (8 * i)) & 255) for i in range(size))

    cpu.hook_add(uc.UC_HOOK_CODE, on_instruction)
    cpu.hook_add(uc.UC_HOOK_MEM_WRITE, on_write)
    cpu.emu_start(BASE, BASE + 4 * len(words), count=15000)
    regs = [cpu.reg_read(UC_RISCV_REG_X0 + i) for i in range(1, 32)]
    data = list(struct.unpack("<256I", cpu.mem_read(DATA, 1024)))
    return trace, writes, regs, data


def simulate(folder, dual, expected, end):
    mode = "dual" if dual else "single"
    cmd = ["vvp", "core.vvp"] + (["+dual"] if dual else [])
    sim = subprocess.run(cmd, cwd=folder, capture_output=True, text=True, timeout=60)
    if sim.returncode:
        raise RuntimeError(f"{mode} simulation failed\n{sim.stderr}\n{sim.stdout[-500:]}")
    groups = {"P": [], "B": [], "X": [], "D": []}
    cycles = None
    for line in sim.stdout.splitlines():
        fields = line.split()
        if not fields:
            continue
        key = fields[0]
        if key == "STOP":
            if [int(x, 16) for x in fields[1:4]] != [end, 3, end]:
                raise ValueError(f"{mode} unexpected trap {line}")
            cycles = int(fields[4])
        elif key in groups:
            nums = tuple(int(x, 16) for x in fields[1:])
            groups[key].append(nums if key == "B" else nums[0])
    if cycles is None:
        raise ValueError(f"{mode} failed to reach EBREAK")
    for label, observed, want in zip(("PC", "store byte", "GPR", "data"), groups.values(), expected):
        if observed != want:
            i = next((n for n, (a, b) in enumerate(zip(observed, want)) if a != b),
                     min(len(observed), len(want)))
            raise ValueError(f"{mode} {label} mismatch at {i}, "
                             f"got {observed[i:i+2]}, expected {want[i:i+2]}")
    return cycles


def main():
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        for top, output, names in (
            ("tb_m5_lane", "lane.vvp", ["m5_lane.v", "tb_m5_lane.v"]),
            ("tb_m5_rv32", "core.vvp", ["m5_lane.v", "m5_math.v", "m5_csr.v",
                                       "m5_rv32.v", "tb_m5_rv32.v"]),
        ):
            subprocess.run(["iverilog", "-g2005", "-Wall", "-s", top, "-o", output,
                            *(ROOT / name for name in names)], cwd=folder, check=True)
        subprocess.run(["vvp", "lane.vvp"], cwd=folder, check=True)
        for seed in (42, 101, 2026):
            words, initial = program(seed)
            expected = reference(words, initial)
            image = words + [EBREAK] + [0] * (4095 - len(words))
            for name, values in (("code", image), ("data", struct.unpack("<256I", initial))):
                (folder / f"{name}.hex").write_text(
                    "".join(f"{v:08x}\n" for v in values), encoding="ascii")
            end = BASE + 4 * len(words)
            single, dual = (simulate(folder, mode, expected, end) for mode in (False, True))
            if single != len(expected[0]) or not 0 < dual < single:
                raise ValueError("single/dual retirement counters did not exercise both modes")
            print(f"PASS seed={seed} retired={len(expected[0])} "
                  f"store_bytes={len(expected[1])} single_cycles={single} dual_cycles={dual}")


if __name__ == "__main__":
    main()
