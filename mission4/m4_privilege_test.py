"""Boot EL1/EL0 privilege and instruction-cache tests on the full CPU RTL."""

import re
import struct
import subprocess
import tempfile
from pathlib import Path

from keystone import Ks, KS_ARCH_ARM64, KS_MODE_LITTLE_ENDIAN

from m4_run import ROOT, RTL, lines


# Observe requests as well as final RAM. A forbidden read, a partial store
# or a cache hit must not get as far as the data interface.
MONITOR = """
`timescale 1ns/1ps
module privilege_monitor;
    tb_m4_boot boot();
    always @(posedge boot.clk) if (!boot.reset) begin
        if (boot.dut.core.fp_access && boot.dut.core.d_valid) begin
            $display("ERROR FP trap leaked a data request");
            $finish_and_return(1);
        end
        if (boot.im_valid && boot.im_ready && boot.im_addr == 64'h180)
            $display("FUNCTION_FILL %h", boot.im_data[31:0]);
    end
endmodule
"""


def assemble(blocks):
    assembler = Ks(KS_ARCH_ARM64, KS_MODE_LITTLE_ENDIAN)
    image = bytearray(128 * 1024)
    for base, source in blocks:
        code, _ = assembler.asm(source, addr=base)
        image[base:base + len(code)] = bytes(code)
    return image


def privilege():
    # FPEN=01 grants EL1 alone access. Seed both vector registers and FAR
    # before returning to EL0, where the first four instructions must trap.
    ram = assemble([
        (0, """
            mov x0, #0x100000
            msr cpacr_el1, x0
            isb
            mov w1, #0x3fc00000
            dup v0.4s, w1
            mov w1, #0x40000000
            dup v1.4s, w1
            mov x1, #0x5678
            msr far_el1, x1
            mov x2, #0x3008
            mov x4, #0x3020
            mov x5, #0x2000
            mov x6, #0x800
            msr elr_el1, x6
            msr spsr_el1, xzr
            eret
        """),
        (0x200, "hlt #0"),
        (0x400, """
            mrs x9, esr_el1
            lsr x10, x9, #26
            cmp x10, #0x15
            b.eq #0x700
            cmp x10, #7
            b.ne #0x200
            str x9, [x5]
            mrs x10, far_el1
            str x10, [x5, #8]
            mrs x11, elr_el1
            str x11, [x5, #16]
            mrs x12, spsr_el1
            str x12, [x5, #24]
            str q0, [x5, #32]
            str q1, [x5, #48]
            add x5, x5, #64
            cmp x11, #0x80c
            b.eq retry
            add x11, x11, #4
            msr elr_el1, x11
            eret
        retry:
            mov x0, #0x300000
            msr cpacr_el1, x0
            isb
            eret
        """),
        (0x700, "hlt #0"),
        (0x800, """
            str q0, [x2]
            ldr q1, [x4]
            str q0, [x4, #16]
            fadd v1.4s, v0.4s, v0.4s
            str q1, [x4, #32]
            mrs x8, fpsr
            str x8, [x4, #48]
            svc #0x123
        """),
    ])
    ram[0x2000:0x2100] = b"\xff" * 256
    ram[0x3000:0x3060] = bytes(range(96))
    expected = ram.copy()
    for index in range(4):
        # EC=7, IL=1, ISS=0. The misaligned store must not update FAR.
        struct.pack_into("<4Q8I", expected, 0x2000 + 64 * index,
                         (7 << 26) | (1 << 25), 0x5678, 0x800 + 4 * index, 0,
                         *([0x3FC00000] * 4), *([0x40000000] * 4))
    # Only the retried FADD and its consumers may retire at EL0.
    struct.pack_into("<4IQ", expected, 0x3040, *([0x40400000] * 4), 0)
    return ram, expected, 0x700


def patch_code():
    # Cache the original MOVZ, patch its backing word, wait for posted
    # stores, invalidate the instruction cache, then call the same PC.
    assembler = Ks(KS_ARCH_ARM64, KS_MODE_LITTLE_ENDIAN)
    replacement = bytes(assembler.asm("movz x3, #99")[0])
    lo, hi = struct.unpack("<HH", replacement)
    ram = assemble([
        (0, f"""
            mov x0, #0x2000
            mov x1, #0x180
            bl #0x180
            str x3, [x0]
            movz w2, #{lo}
            movk w2, #{hi}, lsl #16
            str w2, [x1]
            dsb sy
            ic iallu
            dsb sy
            isb
            bl #0x180
            str x3, [x0, #8]
            hlt #0
        """),
        (0x180, "movz x3, #7; ret"),
        (0x200, "hlt #0"),
    ])
    expected = ram.copy()
    expected[0x180:0x184] = replacement
    struct.pack_into("<2Q", expected, 0x2000, 7, 99)
    return ram, expected, 0x34


def run(folder, build, delay):
    ram, expected, stop = build()
    label = f"{build.__name__} delay={delay}"
    (folder / "boot.hex").write_text("\n".join(lines(ram)) + "\n", encoding="ascii")
    sim = subprocess.run(["vvp", "privilege.vvp", f"+delay={delay}", "+trace",
                          "+max_cycles=3000"], cwd=folder, capture_output=True,
                         text=True, timeout=45)
    log = sim.stdout
    if sim.returncode or f"cause=1 pc={stop:016x} walks=0" not in log:
        raise RuntimeError(f"{label} failed to halt as expected\n{log[-1600:]}{sim.stderr}")
    trace = [int(pc, 16) for pc in re.findall(r"TRACE pc=([0-9a-f]+)", log)]
    if build is privilege:
        if [pc for pc in trace if pc >= 0x800] != [0x80C, 0x810, 0x814, 0x818]:
            raise ValueError(f"{label} incorrect EL0 retirement trace\n{log}")
    else:
        fills = re.findall(r"FUNCTION_FILL ([0-9a-f]+)", log)
        words = [page[0x180:0x184][::-1].hex() for page in (ram, expected)]
        if fills != words or trace.count(0x180) != 2:
            raise ValueError(f"{label} expected original and patched fills {words}, got {fills}")
    dump = (folder / "dump.hex").read_text(encoding="ascii").splitlines()
    actual = b"".join(bytes.fromhex(row)[::-1] for row in dump if not row.startswith("//"))
    if actual != expected:
        offset = next((i for i, (a, b) in enumerate(zip(actual, expected)) if a != b),
                      min(len(actual), len(expected)))
        raise ValueError(f"{label} memory mismatch at {offset:#x}, "
                         f"got {actual[offset:offset+8].hex()}, "
                         f"expected {expected[offset:offset+8].hex()}")
    print(f"PASS {label}")


def main():
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        (folder / "monitor.v").write_text(MONITOR, encoding="ascii")
        subprocess.run(["iverilog", "-g2005", "-Wall", "-s", "privilege_monitor",
                        "-o", "privilege.vvp", *(ROOT / name for name in RTL),
                        ROOT / "tb_m4_boot.v", "monitor.v"], cwd=folder, check=True)
        for build in (privilege, patch_code):
            for delay in (0, 3, 9):
                run(folder, build, delay)


if __name__ == "__main__":
    main()
