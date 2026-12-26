"""Exercise one-cycle external IRQs while EL1 is waiting or dividing."""

import re
import struct
import subprocess
import tempfile
from pathlib import Path

from keystone import Ks, KS_ARCH_ARM64, KS_MODE_LITTLE_ENDIAN
from m4_run import ROOT, RTL, lines


# Check that the pulse actually arrives during the intended stall, even if
# changes to the frontend shift the program's timing in a future revision.
MONITOR = """
`timescale 1ns/1ps
module irq_monitor;
    tb_m4_boot boot();
    always @(posedge boot.clk) if (boot.irq)
        $display("PULSE pc=%h busy=%b", boot.pc0, boot.dut.core.busy);
endmodule
"""


def image(operation):
    asm = Ks(KS_ARCH_ARM64, KS_MODE_LITTLE_ENDIAN)
    ram = bytearray(128 * 1024)
    main = f"""
        movz x0, #0x1000
        movz x1, #84
        movz x2, #7
        msr daifclr, #2
        {operation}
        add x3, x3, #5
        str x3, [x0, #32]
        mrs x4, daif
        str x4, [x0, #40]
        hlt #0
    """
    handler = """
        mrs x5, elr_el1
        str x5, [x0]
        mrs x5, spsr_el1
        str x5, [x0, #8]
        mrs x5, daif
        str x5, [x0, #16]
        str x3, [x0, #24]
        eret
    """
    for base, source in ((0, main), (0x280, handler)):
        code, _ = asm.asm(source, addr=base)
        ram[base:base+len(code)] = bytes(code)
    ram[0x1000:0x1030] = b"\xff" * 48  # Detect missing stores of zero.
    return ram


def run(folder, operation, delay):
    ram = image(operation)
    (folder / "boot.hex").write_text("\n".join(lines(ram)) + "\n", encoding="ascii")
    sim = subprocess.run(["vvp", "irq.vvp", "+irq_at=30", f"+delay={delay}",
                          "+max_cycles=500", "+trace"], cwd=folder,
                         capture_output=True, text=True, timeout=30)
    log = sim.stdout
    label = f"{operation} delay={delay}"
    if sim.returncode or log.count("PULSE pc=0000000000000010 busy=1") != 1:
        raise RuntimeError(f"{label}: pulse missed the stall\n{log}{sim.stderr}")
    # The stalled instruction retires once, then the IRQ handler executes
    # before the ADD at 0x14. HLT is a stop event and does not retire.
    trace = [int(pc, 16) for pc in re.findall(r"TRACE pc=([0-9a-f]+)", log)]
    expected = [*range(0, 0x14, 4), *range(0x280, 0x2a0, 4), *range(0x14, 0x24, 4)]
    if trace != expected or f"retired={len(expected)} cause=1 pc=0000000000000024 walks=0" not in log:
        raise ValueError(f"{label}: wrong entry, return or stop\n{log}")
    # ELR, saved EL1h PSTATE, IRQ mask in handler, completed quotient,
    # resumed computation, restored IRQ mask. Check all other RAM too.
    value = 0 if operation == "wfi" else 12
    struct.pack_into("<6Q", ram, 0x1000, 0x14, 5, 0x80, value, value+5, 0)
    raw = (folder / "dump.hex").read_text(encoding="ascii").splitlines()
    actual = b"".join(bytes.fromhex(row)[::-1] for row in raw if not row.startswith("//"))
    if actual != ram:
        raise ValueError(f"{label}: bad memory image, handler output {actual[0x1000:0x1030].hex()}")
    print(f"PASS IRQ during {label}")


def main():
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        (folder / "monitor.v").write_text(MONITOR, encoding="ascii")
        subprocess.run(["iverilog", "-g2005", "-Wall", "-s", "irq_monitor", "-o", "irq.vvp",
                        *(ROOT / name for name in RTL), ROOT / "tb_m4_boot.v", "monitor.v"],
                       cwd=folder, check=True)
        for operation in ("wfi", "udiv x3, x1, x2"):
            for delay in (0, 3, 9):
                run(folder, operation, delay)


if __name__ == "__main__":
    main()
