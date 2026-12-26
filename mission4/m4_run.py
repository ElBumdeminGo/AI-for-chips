"""Compile and test the RTL, compare against Unicorn, then report cycle counts."""

import argparse
import csv
import io
import shutil
import statistics
import subprocess
import tempfile
from pathlib import Path

from m4_programs import PAIRS, check_output, programs
from m4_reference import reference

ROOT = Path(__file__).resolve().parent
RTL = ["m4_execute.v", "m4_fetch.v", "m4_math.v", "m4_core.v", "m4_cache.v",
       "m4_stores.v", "m4_fp.v", "m4_vector.v", "m4_system.v", "m4_mmu.v", "m4_cpu.v",
       "m4_atomic.v"]
DELAYS = (0, 2, 8)


def lines(image):
    return [image[p:p+16][::-1].hex() for p in range(0, len(image), 16)]


def faults():
    # Last words are not allowed to retire. The preceding MOVZ must commit.
    for name, instructions, cause, value in (
        ("illegal", [0xd28000e0, 0x00000000], 2, 7),
        ("bad-load", [0xd2820020, 0xf9400001], 3, 0x1001),
        ("bad-store", [0xd2820020, 0xb9000000], 3, 0x1001),
        ("bad-branch", [0xd2800060, 0xd61f0000], 4, 3),
        ("bad-q-load", [0xd2820100, 0x3dc00001], 3, 0x1008),
        ("bad-q-store", [0xd2820100, 0x3d800000], 3, 0x1008),
    ):
        image = b"".join(word.to_bytes(4, "little") for word in instructions)
        yield name, image, cause, ([0], [value] + [0]*31, 0, bytes(4096), [0]*32, 0)


def cases():
    cases_ = []
    paired_inputs = {}
    for name, measured, code, data in programs():
        expected = reference(code, data)
        check_output(name, data, expected[3])
        base = name.rpartition("-")[0]
        if base in PAIRS and paired_inputs.setdefault(base, data) != data:
            raise ValueError(f"{name}: matched inputs differ")
        for delay in DELAYS:
            cases_.append((name, measured, code, data, delay, 1, expected))
    for name, code, cause, expected in faults():
        for delay in DELAYS:
            cases_.append((name, False, code, b"", delay, cause, expected))
    return cases_


def stage(folder, tests):
    with (folder / "programs.txt").open("w", encoding="ascii") as out:
        print(len(tests), file=out)
        for _, _, code, data, delay, _, _ in tests:
            image, init = lines(code), lines(data)
            print(delay, len(image), len(init), file=out)
            for line in image + init:
                print(line, file=out)


def simulate(folder):
    top = "tb_m4_cpu"
    subprocess.run(["iverilog", "-g2005", "-Wall", "-s", top, "-o", "run.vvp",
                    *(ROOT / name for name in RTL + [top+".v"])], cwd=folder, check=True)
    result = subprocess.run(["vvp", "run.vvp"], cwd=folder, text=True, capture_output=True,
                            timeout=300)
    if result.returncode:
        run = result.stdout.rpartition("BEGIN ")[2].splitlines()
        raise RuntimeError(f"test {run[:1]}: {result.stderr} {result.stdout[-500:]}")
    return result.stdout.split("BEGIN ")[1:]


def compare(index, test, output):
    name, measured, code, _, delay, expected_cause, expected = test
    pcs, regs, flags, memory, vregs, fpsr = expected
    prefix = f"{name} wait={delay}"
    records = output.splitlines()
    if int(records[0]) != index:
        raise ValueError(f"{prefix}: output order mismatch")
    trace, observed, vectors, page = [], [], [], bytearray(4096)
    end = None
    for line in records[1:]:
        if line.startswith("P "):
            trace.append(int(line[2:], 16))
        elif line.startswith("X "):
            observed.append(int(line[2:], 16))
        elif line.startswith("V "):
            vectors.append(int(line[2:], 16))
        elif line.startswith("D "):
            _, slot, value = line.split()
            start = int(slot)*16
            page[start:start+16] = bytes.fromhex(value)[::-1]
        elif line.startswith("END "):
            end = line.split()[1:]
    if end is None:
        raise ValueError(f"{prefix}: missing completion")
    cause, stop, nzcv, fpflags, *counts = end
    if trace != pcs:
        n = next((j for j, (a, b) in enumerate(zip(trace, pcs)) if a != b),
                 min(len(trace), len(pcs)))
        raise ValueError(f"{prefix}: retirement {n}, got {trace[n:n+4]}, "
                         f"expected {pcs[n:n+4]}, stop {stop}, cause {cause}")
    pos = int(stop, 16)
    if int(cause) != expected_cause or pos != len(code)-4:
        raise ValueError(f"{prefix}: unexpected cause {cause} at {pos:#x}")
    if observed != regs or int(nzcv, 16) != flags:
        diff = [(j, hex(a), hex(b)) for j, (a, b) in enumerate(zip(observed, regs)) if a != b]
        raise ValueError(f"{prefix}: bad registers {diff}, flags {nzcv} expected {flags:x}")
    if vectors != vregs or int(fpflags, 16) != fpsr:
        diff = [(j, hex(a), hex(b)) for j, (a, b) in enumerate(zip(vectors, vregs)) if a != b]
        raise ValueError(f"{prefix}: bad V registers {diff}, FPSR {fpflags} expected {fpsr:x}")
    if page != memory:
        mismatch = next(i for i in range(len(page)) if page[i] != memory[i])
        raise ValueError(f"{prefix}: byte at {4096+mismatch:#x} was {page[mismatch]:02x}, "
                         f"expected {memory[mismatch]:02x}")
    cycles, pairs, branches, redirects, i_reads, d_reads, stores = map(int, counts)
    if expected_cause != 1 and (stores or d_reads):
        raise ValueError(f"{prefix}: faulting memory operation escaped")
    if measured:
        return dict(kernel=name, wait=delay, mode="full", retired=len(pcs), cycles=cycles,
                    pairs=pairs, branches=branches, redirects=redirects, i_reads=i_reads,
                    d_reads=d_reads, stores=stores)


def summarize(rows):
    cycles = {(r["kernel"], r["wait"]): r["cycles"] for r in rows}
    print("Same full core in both columns. Gain = scalar cycles / SIMD cycles - 1.")
    for delay in DELAYS:
        print(f"\nExternal wait = {delay} cycles")
        print(f"{'kernel':16} {'scalar':>9} {'SIMD':>9} {'gain':>10}")
        ratios = []
        for name in PAIRS:
            scalar = cycles[name+"-scalar", delay]
            vector = cycles[name+"-simd", delay]
            ratios.append(scalar / vector)
            print(f"{name:16} {scalar:9} {vector:9} {ratios[-1]-1:+10.2%}")
        print(f"Geometric mean throughput gain {statistics.geometric_mean(ratios)-1:+.2%}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--csv", type=Path, help="write the raw measurements")
    group.add_argument("--check", action="store_true", help="compare with committed m4_cycles.csv")
    args = parser.parse_args()
    if not all(shutil.which(x) for x in ("iverilog", "vvp")):
        raise SystemExit("Icarus Verilog is required on PATH")
    tests = cases()
    rows = []
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        stage(folder, tests)
        subprocess.run(["iverilog", "-g2005", "-Wall", "-s", "tb_m4_cache", "-o", "cache.vvp",
                        ROOT/"m4_cache.v", ROOT/"tb_m4_cache.v"], cwd=folder, check=True)
        subprocess.run(["vvp", "cache.vvp"], cwd=folder, check=True)
        reports = simulate(folder)
        if len(reports) != len(tests):
            raise ValueError(f"expected {len(tests)} results, got {len(reports)}")
        for i, (test, report) in enumerate(zip(tests, reports)):
            row = compare(i, test, report)
            if row:
                rows.append(row)
        print(f"PASS full core, SYSTEM=0, {len(tests)} cases", flush=True)
    summarize(rows)
    output = io.StringIO()
    writer = csv.DictWriter(output, fieldnames=list(rows[0]), lineterminator="\n")
    writer.writeheader()
    writer.writerows(rows)
    if args.csv:
        args.csv.write_text(output.getvalue(), encoding="ascii", newline="\n")
    if args.check:
        if (ROOT/"m4_cycles.csv").read_text(encoding="ascii") != output.getvalue():
            raise SystemExit("Published cycle counts differ")
        print(f"Reproduced all {len(rows)} rows.")


if __name__ == "__main__":
    main()
