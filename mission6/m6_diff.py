"""RV32IMAC differential tests for m6_soc. Requires Icarus and unicorn==2.1.4."""
from pathlib import Path
import random
import struct
import subprocess
import tempfile

import unicorn as uc
from unicorn.riscv_const import UC_RISCV_REG_X0, UC_RISCV_REG_PC

ROOT = Path(__file__).resolve().parent
BASE, DATA = 0x80000000, 0x80004000
RTL = ("m6_rvc", "m6_lane", "m6_math", "m6_csr", "m6_mmu", "m6_rv32",
       "m6_soc", "tb_m6_diff")


def reg(rd, a, b, fn, top=0):
    return top << 25 | b << 20 | a << 15 | fn << 12 | rd << 7 | 0x33


def imm(rd, a, value, fn=0, op=0x13):
    return (value & 4095) << 20 | a << 15 | fn << 12 | rd << 7 | op


def store(b, offset, fn=2):
    return ((offset & 0xfe0) << 20 | b << 20 | 8 << 15 |
            fn << 12 | (offset & 31) << 7 | 0x23)


def branch(a, b, fn, offset):
    return ((offset & 0x1000) << 19 | (offset & 0x7e0) << 20 |
            b << 20 | a << 15 | fn << 12 | (offset & 30) << 7 |
            (offset & 0x800) >> 4 | 0x63)


def atomic(rd, b, fn, ordering=0):
    return fn << 27 | ordering << 25 | b << 20 | 8 << 15 | 2 << 12 | rd << 7 | 0x2f


def encode(seq):
    return b"".join(i.to_bytes(4 if i & 3 == 3 else 2, "little") for i in seq)


def program(seed):
    rng = random.Random(seed)
    # Every GPR is initialized before the first checked group. x8 points
    # to the middle of the 1 KiB data area for both LW and C.LW.
    seq = [imm(k, 0, rng.randrange(-2048, 2048)) if k != 8 else DATA | 0x437
           for k in range(1, 32)] + [imm(8, 8, 512)]
    # Serialized FENCE aligns the next four ALU operations as a group.
    # Write x3 three times, select the youngest source twice, and consume
    # x0 after a discarded write. Exercise WAR as well as RAW and WAW.
    fence = 0x0ff0000f
    seq += [fence, imm(3, 0, -42), reg(3, 3, 3, 0), imm(3, 3, 7), reg(4, 3, 3, 0),
            imm(0, 3, 1), imm(5, 0, 5), reg(6, 4, 5, 0), imm(4, 0, -128)]
    # Independent stores, overlapping subword writes, store/load, load/use,
    # load followed by overwriting the destination, and a non-adjacent alias.
    seq += [fence, store(3, 0), store(4, 4), store(5, 8), store(6, 12),
            store(4, 1, 0), imm(7, 8, 1, 0, 3), reg(7, 7, 7, 0), store(7, 2, 1),
            imm(9, 8, 0, 2, 3), imm(9, 0, -2), reg(10, 9, 9, 0), store(10, 1, 0),
            fence, store(9, 0), imm(3, 3, -1), imm(4, 3, 2), imm(7, 8, 0, 2, 3)]
    # Mixed-width blocks. C.LW, C.ADDI, C.SW, C.ADD, C.LI and a backwards
    # C.BNEZ loop. C.JAL and C.JALR skip C.EBREAK, saving PC+2 in x1.
    seq += [0x4004, 0x0485, 0xc004, 0x9526, 0x4495, 0x14fd, 0xfcfd,
            0x2011, 0x9002, store(1, 16),
            0x297, imm(5, 5, 13), 0x9282, 0x9002, store(1, 20)]
    seq += [imm(4, 0, 12), imm(4, 4, -1), branch(4, 0, 1, -4),
            0x008002ef, 0x00100073, 0x317, imm(7, 6, 13, op=0x67), 0x00100073]
    # RV32M including MIN/-1 and zero divisors. LR/SC success then failure
    # and all nine arithmetic/logical/swap AMOs, each with visible results.
    seq += [0x80000137, imm(3, 0, -1)]
    for b in (0, 3, 7):
        for fn in range(8):
            seq += [reg(4, 2, b, fn, 1), store(4, 32 + 4 * fn)]
    seq += [atomic(9, 0, 2, 2), atomic(10, 3, 3, 1), atomic(11, 2, 3)]
    for k, fn in enumerate((0, 1, 4, 8, 12, 16, 20, 24, 28)):
        seq += [atomic(9, 2 + k % 6, fn, k % 4), store(9, 80 + k * 4)]

    # Jump to the last halfword of the first page. The next 32-bit ADDI
    # needs a split fetch. Padding is illegal if executed on the wrong path.
    head = encode(seq)
    delta = 4094 - len(head)
    jump = (delta & 0x7fe) << 20 | (delta & 0x800) << 9 | 0x2ef
    head = (head + encode([jump])).ljust(4094, b"\0")
    seq = [imm(5, 5, 39), store(5, 24)]
    registers = [k for k in range(32) if k != 8]
    for _ in range(600):
        rd, a, b = rng.choices(registers, k=3)
        fn = rng.randrange(8)
        kind = rng.randrange(9)
        if kind == 0:
            cond = rng.choice((0, 1, 4, 5, 6, 7))
            seq += [branch(a, b, cond, 8), imm(rd, rd, 1)]
        elif kind in (1, 2):
            width = rng.randrange(3)
            offset = rng.randrange(-512, 512) & -(1 << width)
            if kind == 1:
                seq.append(store(b, offset, width))
            else:
                load = width + (4 if width != 2 and rng.randrange(2) else 0)
                seq.append(imm(rd, 8, offset, load, 3))
        elif kind == 3:
            seq.append(reg(rd, a, b, fn, 1))
        elif kind == 4:
            seq.append(reg(rd, a, b, fn, 32 if fn in (0, 5) else 0))
        elif kind == 5:
            dst = rng.choice(registers[1:])
            seq.append(0x9002 | dst << 7 | rng.choice(registers[1:]) << 2)  # C.ADD
        elif kind == 6:
            dst = rng.choice(registers[1:])
            seq.append(1 | dst << 7 | rng.randrange(1, 32) << 2)  # C.ADDI
        else:
            value = rng.randrange(-2048, 2048)
            if fn in (1, 5):
                value = rng.randrange(32) | (1024 if fn == 5 and rng.randrange(2) else 0)
            seq += [imm(rd, a, value, fn), reg(rd, rd, rd, rng.randrange(8))]
    return head + encode(seq), rng.randbytes(1024)


def reference(code, initial):
    cpu = uc.Uc(uc.UC_ARCH_RISCV, uc.UC_MODE_RISCV32)
    cpu.mem_map(BASE, 0x5000)
    cpu.mem_write(BASE, code)
    cpu.mem_write(DATA, initial)
    pcs, writes, states = [], [], {}

    def snapshot():
        states[len(pcs)] = [cpu.reg_read(UC_RISCV_REG_X0 + k) for k in range(1, 32)]

    def step(machine, address, size, _):
        if len(pcs) >= 32:
            snapshot()
        pcs.append(address)

    def write(machine, kind, address, size, value, _):
        writes.extend((len(pcs) - 1, address + i, value >> (8 * i) & 255)
                      for i in range(size))

    cpu.hook_add(uc.UC_HOOK_CODE, step)
    cpu.hook_add(uc.UC_HOOK_MEM_WRITE, write)
    cpu.emu_start(BASE, BASE + len(code), count=15000)
    if cpu.reg_read(UC_RISCV_REG_PC) != BASE + len(code):
        raise ValueError("reference did not reach end of program")
    snapshot()
    return pcs, writes, states, list(struct.unpack("<256I", cpu.mem_read(DATA, 1024)))


def compare(label, got, want):
    if got != want:
        i = next((k for k, (a, b) in enumerate(zip(got, want)) if a != b),
                 min(len(got), len(want)))
        raise ValueError(f"{label} at {i}: got {got[i:i+2]}, expected {want[i:i+2]}")


def simulate(folder, width, expected, end):
    run = subprocess.run(["vvp", "diff.vvp", f"+width={width}"], cwd=folder,
                         text=True, capture_output=True, timeout=90, check=True)
    pcs, writes, states, data = expected
    actual, stored, final = [], [], []
    cycles = full = stalls = snapshots = 0
    stop = None
    for line in run.stdout.splitlines():
        fields = line.split()
        if not fields:
            continue
        if fields[0] == "R":
            n = int(fields[1])
            cycles += 1
            full += n == width
            stalls += n == 0
            group = [int(v, 16) for v in fields[2:2+n]]
            compare(f"PC after {len(actual)} retired", group, pcs[len(actual):len(actual)+n])
            actual.extend(group)
        elif fields[0] == "B":
            stored.append((int(fields[1]), int(fields[2], 16), int(fields[3], 16)))
        elif fields[0] == "X":
            n = int(fields[1])
            compare(f"x1..31 after {n} retired", [int(v, 16) for v in fields[2:]], states[n])
            snapshots += 1
        elif fields[0] == "D":
            final.append(int(fields[1], 16))
        elif fields[0] == "STOP":
            stop = [int(v, 16) for v in fields[1:4]] + [int(fields[4])]
        elif fields[0] == "FAIL":
            raise ValueError(line)
    if stop != [end, 3, end, cycles] or not full or not stalls or not snapshots:
        raise ValueError(f"bad stop or missing coverage {stop=} {full=} {stalls=} {snapshots=}")
    compare("retired PCs", actual, pcs)
    compare("ordered store bytes", stored, writes)
    compare("final data", final, data)
    return cycles


def main():
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        subprocess.run(["iverilog", "-g2005", "-Wall", "-s", "tb_m6_diff",
                        "-o", "diff.vvp", *(ROOT / f"{name}.v" for name in RTL)],
                       cwd=folder, check=True)
        for seed in (42, 101, 2026):
            code, initial = program(seed)
            expected = reference(code, initial)
            image = (code + encode([0x9002])).ljust(16384, b"\0")  # C.EBREAK
            for name, fmt, buf in (("code", "<8192H", image), ("data", "<256I", initial)):
                (folder / f"{name}.hex").write_text(
                    "".join(f"{v:0{4 if name == 'code' else 8}x}\n" for v in struct.unpack(fmt, buf)),
                    encoding="ascii")
            counts = [simulate(folder, width, expected, BASE + len(code)) for width in (1, 2, 4)]
            print(f"PASS seed={seed} retired={len(expected[0])} store_bytes={len(expected[1])} "
                  f"cycles(width=1,2,4)={counts}", flush=True)


if __name__ == "__main__":
    main()
