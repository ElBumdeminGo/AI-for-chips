"""Run matched applications in EL0, including page walks and kernel overhead."""
import argparse
import csv
import io
from pathlib import Path
import re
import statistics
import struct
import subprocess
import tempfile

from keystone import Ks, KS_ARCH_ARM64, KS_MODE_LITTLE_ENDIAN
from m4_boot import build
from m4_programs import PAIRS, _paired, check_output
from m4_run import ROOT, RTL, lines


def measure(folder, name, source, data, delay):
    ram = build()
    # Keep the loader, page tables and scheduler. Replace Task A after its
    # page-crossing entry with one app. Move its data to its private page.
    body = source.replace("#0x1000", "#0x6000").replace("#0x1100", "#0x6100")
    body = body.replace("#0x1300", "#0x6300")
    body = "mrs x25, cntpct_el0\n" + body + "\ndsb sy\nmrs x26, cntpct_el0\nsvc #4"
    code = bytes(Ks(KS_ARCH_ARM64, KS_MODE_LITTLE_ENDIAN).asm(body, addr=0x5000)[0])
    if len(code) > 0x400:
        raise ValueError("application exceeds code slot")
    ram[0xd000:0xd400] = code.ljust(0x400, b"\0")
    ram[0xa000:0xb000] = data.ljust(4096, b"\0")
    (folder / "boot.hex").write_text("\n".join(lines(ram)) + "\n", encoding="ascii")
    result = subprocess.run(["vvp", "user.vvp", f"+delay={delay}", "+max_cycles=30000"],
                            cwd=folder, stdout=subprocess.PIPE, text=True, timeout=90)
    match = re.search(r"BOOT cycles=(\d+) retired=(\d+) cause=1 pc=0*1f00 walks=(\d+)", result.stdout)
    if result.returncode or not match:
        raise RuntimeError(result.stdout[-1000:])
    raw = (folder / "dump.hex").read_text(encoding="ascii").splitlines()
    memory = b"".join(bytes.fromhex(s)[::-1] for s in raw if not s.startswith("//"))
    check_output(name, data, memory[0xa000:0xb000])
    if struct.unpack_from("<4Q", memory, 0x3800) != (0, 4, 0, 0x600d):
        raise ValueError(f"{name} unexpected kernel event")
    # SVC handler saves the two physical counter samples to the task frame.
    start, end = struct.unpack_from("<QQ", memory, 0x3000+8*25)
    if not 0 < start < end < int(match[1]):
        raise ValueError("invalid counter interval")
    return dict(kernel=name, max_stall=delay, task_cycles=end-start,
                total_cycles=int(match[1]), retired=int(match[2]), descriptor_reads=int(match[3]))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--csv", type=Path, help="write measurements instead of checking committed CSV")
    args = parser.parse_args()
    rows = []
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        subprocess.run(["iverilog", "-g2005", "-Wall", "-s", "tb_m4_boot", "-o", "user.vvp",
                        *(ROOT / f for f in RTL + ["tb_m4_boot.v"])], cwd=folder, check=True)
        for delay in (0, 3, 9):
            tests = {name: measure(folder, name, source, data, delay)
                     for name, source, data in _paired()}
            rows.extend(tests.values())
            for metric in ("task_cycles", "total_cycles"):
                ratios = [tests[k+"-scalar"][metric] / tests[k+"-simd"][metric] for k in PAIRS]
                print(f"max stall {delay}  {metric:14}  {statistics.geometric_mean(ratios)-1:+.2%}")
    output = io.StringIO()
    writer = csv.DictWriter(output, fieldnames=list(rows[0]), lineterminator="\n")
    writer.writeheader()
    writer.writerows(rows)
    if args.csv:
        args.csv.write_text(output.getvalue(), encoding="ascii", newline="\n")
    elif output.getvalue() != (ROOT / "m4_user_cycles.csv").read_text(encoding="ascii"):
        raise ValueError("EL0 measurements differ from published CSV")
    print(f"PASS {len(rows)} EL0 runs")


if __name__ == "__main__":
    main()
