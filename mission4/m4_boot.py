"""Build the two-address-space kernel image, boot the complete RTL and verify RAM."""
import argparse
from pathlib import Path
import re
import struct
import subprocess
import tempfile

from keystone import Ks, KS_ARCH_ARM64, KS_MODE_LITTLE_ENDIAN
from m4_run import ROOT, RTL, lines


def frame(save):
    """Save x0 in the vector stub. Restore x0 after arming the timer."""
    transfer = "str" if save else "ldr"
    ops = []
    for offset, reg in enumerate(("elr_el1", "spsr_el1", "sp_el0", "fpsr", "tpidr_el0")):
        addr = f"[sp, #{768 + 8 * offset}]"
        ops.extend([f"mrs x1, {reg}", f"str x1, {addr}"] if save else
                   [f"ldr x1, {addr}", f"msr {reg}, x1"])
    regs = [f"{transfer} x{i}, [sp, #{i*8}]" for i in range(1, 31)]
    regs += [f"{transfer} q{i}, [sp, #{256+i*16}]" for i in range(32)]
    return regs + ops if save else ops + regs


def build():
    image = bytearray(128 * 1024)
    kernel = (ROOT / "m4_kernel.S").read_text(encoding="ascii")
    asm = Ks(KS_ARCH_ARM64, KS_MODE_LITTLE_ENDIAN)
    sections = {}
    for line in kernel.splitlines():
        line = line.split("//")[0].strip()
        if not line:
            continue
        if line.startswith(".at "):
            va = int(line.split()[1], 0)
            block = sections[va] = []
        elif line in (".save", ".restore"):
            block.extend(frame(line == ".save"))
        else:
            block.append(line)
    text = {0: 0, 1: 1, 2: 2, 4: 9, 5: 13}
    for va, block in sections.items():
        try:
            data = bytes(asm.asm("\n".join(block), addr=va)[0])
        except Exception as err:
            raise ValueError(f"assembly error at block {va:#x}: {err}") from err
        pa = text[va >> 12] * 4096 + (va & 4095)
        if len(data) + (va & 4095) > 4096 or any(image[pa:pa+len(data)]):
            raise ValueError(f"section overlap {va:#x}")
        image[pa:pa+len(data)] = data

    def word(addr, value):
        struct.pack_into("<Q", image, addr, value)

    # Loader supplies two three-level trees. The kernel resolves VA 0x7000.
    xn = 3 << 53
    for table, private in ((0x10000, 10), (0x14000, 11)):
        word(table, table + 0x1003)
        word(table + 4096, table + 0x2003)
        def page(va, pa, attr):
            word(table + 8192 + 8*va, (pa << 12) | 0x403 | attr)
        for va, pa in text.items():
            page(va, pa, (0xc0 | (1 << 53)) if va >= 4 else 0x80)
        page(3, 3, xn)
        page(6, private, xn | 0x40)
        page(18, 18, xn)
    word(0xc000, 0xfedcba9876543210)
    return image


def verify(image, ram):
    def expect(addr, value):
        got = struct.unpack_from("<Q", ram, addr)[0]
        if got != value:
            raise ValueError(f"{addr:#06x}: expected {value:#x}, got {got:#x}")

    for i, value in enumerate((2, 0x11234, 7, 0x600d)):
        expect(0x3800 + 8*i, value)
    # Lower EL data aborts, rejected privileged instructions and UXN.
    faults = [(0x92000007, 0x7000, 0x5104), (0x9200004f, 0x3818, 0x5110),
              (0x9200004f, 0x5000, 0x5118), (0x92000021, 0x6001, 0x5120),
              (0x02000000, None, 0x5124), (0x02000000, None, 0x5128),
              (0x8200000f, 0x6000, 0x6000)]
    for i, (syndrome, address, pc) in enumerate(faults, start=1):
        row = 0x3800 + i * 32
        expect(row, syndrome)
        if address is not None:
            expect(row + 8, address)
        expect(row + 16, pc)
    for base, tick, task, nzcv, fp, status, stack in (
            (0xa000, 1, 0x1111, 6, 0x4040000040400000, 16, 0x6ff0),
            (0xb000, 2, 0x2222, 8, 0x4010000000000000, 1, 0x6e00)):
        for offset, val in ((0, tick), (8, task), (16, nzcv << 28), (32, fp), (40, fp),
                            (48, status), (56, task), (64, stack), (80, task)):
            expect(base + offset, val)
        if not struct.unpack_from("<Q", ram, base + 72)[0]:
            raise ValueError("task preempted before reaching its loop")
    expect(0xa058, 0xfedcba9876543210)
    expect(0xa060, 0x1111)
    expect(0x12038, 0x6000000000c443)
    for start, stop in ((0, 0x3000), (0x4000, 0xa000), (0xc000, 0x12038),
                        (0x12040, len(image))):
        if ram[start:stop] != image[start:stop]:
            raise ValueError(f"unexpected write in {start:#x}..{stop-1:#x}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--trace", action="store_true")
    parser.add_argument("--image", type=Path, help="also export the Verilog boot.hex")
    parser.add_argument("--delays", type=int, nargs="+", default=[0, 3, 9])
    args = parser.parse_args()
    image = build()
    payload = "\n".join(lines(image)) + "\n"
    if args.image:
        args.image.write_text(payload, encoding="ascii")
    with tempfile.TemporaryDirectory() as root:
        root = Path(root)
        (root / "boot.hex").write_text(payload, encoding="ascii")
        subprocess.run(["iverilog", "-g2005", "-Wall", "-s", "tb_m4_boot", "-o", "boot.vvp",
                        *(ROOT / file for file in RTL + ["tb_m4_boot.v"])], cwd=root, check=True)
        for delay in args.delays:
            proc = subprocess.run(["vvp", "boot.vvp", f"+delay={delay}", "+max_cycles=40000"] +
                                  (["+trace"] if args.trace else []), text=True, stdout=subprocess.PIPE,
                                  cwd=root, timeout=120)
            if args.trace:
                print(proc.stdout)
            match = re.search(r"BOOT cycles=(\d+) retired=(\d+) cause=1 pc=0*1f00 walks=(\d+)", proc.stdout)
            if proc.returncode or not match or int(match[3]) < 3:
                raise RuntimeError(proc.stdout[-800:])
            dump = (root / "dump.hex").read_text().splitlines()
            ram = b"".join(bytes.fromhex(s)[::-1] for s in dump if not s.startswith("//"))
            verify(image, ram)
            print(f"PASS delay={delay} {match[0]} (2 tasks, 2 IRQs, 5 SVCs, 7 faults)")


if __name__ == "__main__":
    main()
