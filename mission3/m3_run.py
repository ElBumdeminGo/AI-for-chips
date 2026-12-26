"""Compile and test the RTL, compare against Unicorn, then report cycle counts."""

import argparse
import csv
import io
import shutil
import statistics
import subprocess
import tempfile
from pathlib import Path

from m3_programs import programs
from m3_reference import reference

ROOT = Path(__file__).resolve().parent
RTL = ["m3_execute.v", "m3_fetch.v", "m3_math.v", "m3_core.v", "m3_cache.v",
       "m3_stores.v", "m3_cpu.v"]
# DUAL, PREDICT, BYPASS, POSTED. Identical timing convention and caches.
MODES = {"scalar": (0, 1, 0, 0), "independent": (1, 1, 0, 0),
         "bypass": (1, 1, 1, 0), "no-predict": (1, 0, 1, 1),
         "scalar-fifo": (0, 1, 0, 1), "full": (1, 1, 1, 1)}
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
    ):
        image = b"".join(word.to_bytes(4, "little") for word in instructions)
        yield name, image, cause, ([0], [value] + [0]*31, 0, bytes(4096))


def cases():
    cases_ = []
    for name, measured, code, data in programs():
        expected = reference(code, data)
        for delay in (DELAYS if measured else (2,)):
            cases_.append((name, measured, code, data, delay, 1, expected))
    for name, code, cause, expected in faults():
        cases_.append((name, False, code, b"", 2, cause, expected))
    return cases_


def stage(folder, tests):
    with (folder / "programs.txt").open("w", encoding="ascii") as out:
        print(len(tests), file=out)
        for _, _, code, data, delay, _, _ in tests:
            image, init = lines(code), lines(data)
            print(delay, len(image), len(init), file=out)
            for line in image + init:
                print(line, file=out)


def simulate(folder, mode):
    top = "tb_m3_cpu"
    params = ("DUAL", "PREDICT", "BYPASS", "POSTED")
    config = [f"-P{top}.{p}={v}" for p, v in zip(params, MODES[mode])]
    subprocess.run(["iverilog", "-g2005", "-Wall", "-s", top, *config, "-o", "run.vvp",
                    *(ROOT / name for name in RTL + [top+".v"])], cwd=folder, check=True)
    result = subprocess.run(["vvp", "run.vvp"], cwd=folder, text=True, capture_output=True,
                            timeout=180)
    if result.returncode:
        raise RuntimeError(f"{mode}: {result.stderr} {result.stdout[-500:]}")
    return result.stdout.split("BEGIN ")[1:]


def compare(mode, index, test, output):
    name, measured, code, _, delay, expected_cause, (pcs, regs, flags, memory) = test
    prefix = f"{mode} {name} wait={delay}"
    records = output.splitlines()
    if int(records[0]) != index:
        raise ValueError(f"{prefix}: output order mismatch")
    trace, observed, page = [], [], bytearray(4096)
    end = None
    for line in records[1:]:
        if line.startswith("P "):
            trace.append(int(line[2:], 16))
        elif line.startswith("X "):
            observed.append(int(line[2:], 16))
        elif line.startswith("D "):
            _, slot, value = line.split()
            start = int(slot)*16
            page[start:start+16] = bytes.fromhex(value)[::-1]
        elif line.startswith("END "):
            end = line.split()[1:]
    if end is None:
        raise ValueError(f"{prefix}: missing completion")
    cause, stop, nzcv, *counts = end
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
    if page != memory:
        mismatch = next(i for i in range(len(page)) if page[i] != memory[i])
        raise ValueError(f"{prefix}: bad memory byte at {4096+mismatch:#x}")
    cycles, pairs, branches, redirects, i_reads, d_reads, stores = map(int, counts)
    if expected_cause != 1 and (stores or d_reads):
        raise ValueError(f"{prefix}: faulting memory operation escaped")
    if measured:
        return dict(kernel=name, wait=delay, mode=mode, retired=len(pcs), cycles=cycles,
                    pairs=pairs, branches=branches, redirects=redirects, i_reads=i_reads,
                    d_reads=d_reads, stores=stores)


def summarize(rows):
    cycles = {(r["kernel"], r["wait"], r["mode"]): r["cycles"] for r in rows}
    names = list(dict.fromkeys(r["kernel"] for r in rows))
    for delay in DELAYS:
        print(f"\nExternal wait = {delay} cycles")
        print(f"{'kernel':16}", *(f"{m:>11}" for m in MODES), "     gain")
        for name in names:
            values = [cycles[name, delay, mode] for mode in MODES]
            print(f"{name:16}", *(f"{x:11}" for x in values), f"{values[0]/values[-1]-1:+9.2%}")
        for mode in list(MODES)[1:]:
            speed = statistics.geometric_mean(
                cycles[n, delay, "scalar"]/cycles[n, delay, mode] for n in names)
            print(f"{mode:16} {speed-1:+.2%} vs scalar, equal-weight geometric mean")
        equal = statistics.geometric_mean(
            cycles[n, delay, "scalar-fifo"]/cycles[n, delay, "full"] for n in names)
        print(f"Full vs scalar with the same write buffer: {equal-1:+.2%}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--csv", type=Path, help="write the raw measurements")
    group.add_argument("--check", action="store_true", help="compare with committed m3_cycles.csv")
    args = parser.parse_args()
    if not all(shutil.which(x) for x in ("iverilog", "vvp")):
        raise SystemExit("Icarus Verilog is required on PATH")
    tests = cases()
    rows = []
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        stage(folder, tests)
        subprocess.run(["iverilog", "-g2005", "-Wall", "-s", "tb_m3_cache", "-o", "cache.vvp",
                        ROOT/"m3_cache.v", ROOT/"tb_m3_cache.v"], cwd=folder, check=True)
        subprocess.run(["vvp", "cache.vvp"], cwd=folder, check=True)
        for mode in MODES:
            reports = simulate(folder, mode)
            if len(reports) != len(tests):
                raise ValueError(f"{mode}: expected {len(tests)} results, got {len(reports)}")
            for i, (test, report) in enumerate(zip(tests, reports)):
                row = compare(mode, i, test, report)
                if row:
                    rows.append(row)
            print(f"PASS {mode}: {len(tests)} cases", flush=True)
    summarize(rows)
    output = io.StringIO()
    writer = csv.DictWriter(output, fieldnames=list(rows[0]), lineterminator="\n")
    writer.writeheader()
    writer.writerows(rows)
    if args.csv:
        args.csv.write_text(output.getvalue(), encoding="ascii", newline="\n")
    if args.check:
        if (ROOT/"m3_cycles.csv").read_text(encoding="ascii") != output.getvalue():
            raise SystemExit("Published cycle counts differ")
        print(f"Reproduced all {len(rows)} rows.")


if __name__ == "__main__":
    main()
