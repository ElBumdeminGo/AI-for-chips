"""Single-core EL1 exclusive monitor checks with translation disabled.

The test uses the project's exact-address, exact-width reservation rule.
It does not model a second bus master or verify multicore memory ordering.
"""

import re
import struct
import subprocess
import tempfile
from pathlib import Path

from keystone import Ks, KS_ARCH_ARM64, KS_MODE_LITTLE_ENDIAN
from m4_run import ROOT, RTL, lines


# Observe the external port, including overwritten values, to catch a failed
# STXR leaking a store, a duplicate write under backpressure, or a wrong lane.
MONITOR = """
`timescale 1ns/1ps
module lock_monitor;
    tb_m4_boot boot();
    always @(posedge boot.clk) begin
        if (!boot.reset && boot.dm_valid && boot.dm_addr == 64'h1000) begin
            if (!boot.dm_ready)
                $display("WAIT mask=%h", boot.dm_mask);
            else if (|boot.dm_mask)
                $display("WRITE mask=%h data=%h", boot.dm_mask, boot.dm_wdata);
        end
    end
endmodule
"""


def image():
    asm = Ks(KS_ARCH_ARM64, KS_MODE_LITTLE_ENDIAN)
    main = """
        movz x0, #0x1000
        add x1, x0, #4
        add x2, x0, #8
        add x3, x0, #256
        ldr x4, [x0, #16]
        movn x7, #0
        movn x11, #0
        movn x13, #0
        movn x15, #0

        ldxr x5, [x0]
        add x6, x5, #1
        stxr w7, x6, [x0]
        stxr w8, x4, [x0]
        ldaxr x9, [x0]
        add x10, x9, #2
        stlxr w11, x10, [x0]

        ldxr w12, [x1]
        add w12, w12, #1
        stxr w13, w12, [x1]
        ldaxr w14, [x1]
        add w14, w14, #2
        stlxr w15, w14, [x1]
        ldar x16, [x0]

        ldxr x6, [x0]
        clrex
        stxr w17, x4, [x0]
        ldaxr w18, [x1]
        str w4, [x1]
        stlxr w19, wzr, [x1]

        ldxr x20, [x0]
        stxr w21, w4, [x0]
        ldxr w22, [x0]
        stxr w23, w4, [x1]

        ldxr x24, [x0]
        svc #17
        stlxr w25, x4, [x0]
        ldar x26, [x0]
        stlr x4, [x2]
        ldar x27, [x2]
        stlr w10, [x1]
        ldar w28, [x1]
    """
    # No ordinary checkpoint store can accidentally clear a live reservation.
    main += "\n".join(f"str x{i}, [x3, #{8*(i-5)}]" for i in range(5, 31))
    main += "\nhlt #0"
    handler = "mrs x29, esr_el1\nmrs x30, elr_el1\neret"
    ram = bytearray(128 * 1024)
    code, _ = asm.asm(main, addr=0, as_bytes=True)
    stub, _ = asm.asm(handler, addr=0x200, as_bytes=True)
    ram[:len(code)] = code
    ram[0x200:0x200+len(stub)] = stub
    original, other = 0x8BCDEF0187654321, 0xF00DFACEA5A51357
    struct.pack_into("<3Q", ram, 0x1000, original, 0xDEADBEEF, other)
    ram[0x1100:0x11d0] = b"\xcc" * 208

    # SVC enters the EL1 synchronous vector. It resumes at the following
    # instruction. Neither the trapping SVC nor the stopping HLT retires.
    svc = code.index((0xD4000221).to_bytes(4, "little"))
    halt = len(code) - 4
    trace = [*range(0, svc, 4), 0x200, 0x204, 0x208, *range(svc+4, halt, 4)]
    high = original >> 32
    low = (original + 3) & 0xffffffff
    updated = ((high + 3) << 32) | low
    local = ((other & 0xffffffff) << 32) | low
    # x5..x30. Failure statuses are x8 (consumed), x17 (CLREX), x19
    # (local STR), x21 (width), x23 (address), and x25 (exception).
    expected = [
        original, updated, 0, 1, original+1, original+3, 0, high+1, 0,
        high+3, 0, updated, 1, high+3, 1, local, 1, low, 1, local, 1,
        local, other, low, 0x56000011, svc+4,
    ]
    final = ram.copy()
    struct.pack_into("<2Q", final, 0x1000, (low << 32) | low, other)
    struct.pack_into("<26Q", final, 0x1100, *expected)
    writes = [(0xff, original+1), (0xff, original+3), (0xf0, (high+1) << 32),
              (0xf0, (high+3) << 32), (0xf0, (other & 0xffffffff) << 32),
              (0xff00, other << 64), (0xf0, low << 32)]
    return ram, final, trace, halt, writes


def run(folder, delay, final, trace, halt, writes):
    proc = subprocess.run(["vvp", "lock.vvp", f"+delay={delay}", "+trace",
                           "+max_cycles=3000"], cwd=folder, text=True,
                          capture_output=True, timeout=30)
    log = proc.stdout
    label = f"lock test delay={delay}"
    if proc.returncode or f"retired={len(trace)} cause=1 pc={halt:016x} walks=0" not in log:
        raise RuntimeError(f"{label}: unexpected stop\n{log[-800:]}{proc.stderr}")
    pcs = [int(s, 16) for s in re.findall(r"TRACE pc=([0-9a-f]+)", log)]
    if pcs != trace:
        raise ValueError(f"{label}: bad retirement sequence or exception return")
    if delay and ("WAIT mask=0000" not in log or "WAIT mask=00f0" not in log):
        raise ValueError(f"{label}: load and upper-word store stalls were not both observed")
    observed = []
    for mask, value in re.findall(r"WRITE mask=(\w+) data=(\w+)", log):
        mask = int(mask, 16)
        data_bits = sum(0xff << (8*i) for i in range(16) if mask & (1 << i))
        observed.append((mask, int(value, 16) & data_bits))
    if observed != writes:
        raise ValueError(f"{label}: unexpected writes {observed}, expected {writes}")
    raw = (folder / "dump.hex").read_text(encoding="ascii").splitlines()
    actual = b"".join(bytes.fromhex(row)[::-1] for row in raw if not row.startswith("//"))
    if actual != final:
        offset = next((i for i, (a, b) in enumerate(zip(actual, final)) if a != b),
                      min(len(actual), len(final)))
        raise ValueError(f"{label}: memory mismatch at {offset:#x}")
    print(f"PASS {label}, 4 successful and 6 rejected exclusive stores")


def main():
    ram, final, trace, halt, writes = image()
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        (folder / "monitor.v").write_text(MONITOR, encoding="ascii")
        (folder / "boot.hex").write_text("\n".join(lines(ram)) + "\n", encoding="ascii")
        subprocess.run(["iverilog", "-g2005", "-Wall", "-s", "lock_monitor", "-o", "lock.vvp",
                        *(ROOT / name for name in RTL), ROOT / "tb_m4_boot.v", "monitor.v"],
                       cwd=folder, check=True)
        for delay in (0, 3, 9):
            run(folder, delay, final, trace, halt, writes)


if __name__ == "__main__":
    main()
