"""Replay the same Linux image through both issue widths and verify user output."""
import argparse
import csv
import io
from pathlib import Path
import re
import subprocess
import tempfile

from m5_image import prepare

ROOT = Path(__file__).resolve().parent
COUNTERS = ("width", "cycles", "retired", "pairs", "user", "ecalls", "timer_irqs",
            "exceptions", "banner", "first_user", "login", "shell")


def measure(exe, cache, width, out):
    uart = out / f"uart{width}.txt"
    stats = out / f"counters{width}.txt"
    cmd = [exe, cache / "Image", cache / "board.dtb", str(width)]
    print(f"Running width {width} with logs in {out}", flush=True)
    with uart.open("wb") as serial, stats.open("wb") as counters:
        run = subprocess.run(cmd, stdout=serial, stderr=counters)
    if run.returncode:
        raise RuntimeError(f"width {width} failed with exit {run.returncode}\n"
                           + stats.read_text(errors="replace")[-900:] + "\n"
                           + uart.read_text(errors="replace")[-600:])
    return validate(width, uart.read_bytes(), stats.read_bytes())


def validate(width, uart, stats):
    console = uart.replace(b"\r", b"").decode("utf-8", errors="replace")
    messages = stats.replace(b"\r", b"").decode("utf-8", errors="replace")
    passes = [line for line in messages.splitlines() if line.startswith("PASS ")]
    if len(passes) != 1 or "Kernel panic" in console:
        raise ValueError("expected one complete, non-panicking boot")
    fields = dict(re.findall(r"(\w+)=(\d+)", passes[0]))
    row = {key: int(fields[key]) for key in COUNTERS}
    if row["width"] != width or (width == 1 and row["pairs"] != 0):
        raise ValueError("wrong issue width")
    timeline = [row[key] for key in ("banner", "first_user", "login", "shell", "cycles")]
    if timeline[0] <= 0 or any(a >= b for a, b in zip(timeline, timeline[1:])):
        raise ValueError(f"invalid milestone ordering {timeline}")
    if min(row["timer_irqs"], row["ecalls"], row["user"]) <= 0:
        raise ValueError("missing Linux events")
    if row["retired"] != row["cycles"] + row["pairs"] - sum(
            row[key] for key in ("timer_irqs", "ecalls", "exceptions")):
        raise ValueError("retirement accounting mismatch")
    pos = 0
    for marker in ("Linux version 6.1.14", "Run /init as init process", "Welcome to Buildroot",
                   "login: ", "# ", "\nLinux\nM5_Linux_PASS\n"):
        index = console.find(marker, pos)
        if index < 0:
            raise ValueError(f"missing UART milestone {marker!r}")
        pos = index + len(marker)
    return row


def compare(rows, save=None, direct=False):
    report = io.StringIO()
    writer = csv.DictWriter(report, fieldnames=COUNTERS, lineterminator="\n")
    writer.writeheader()
    writer.writerows(rows)
    print(report.getvalue(), end="")
    for key in ("first_user", "login", "shell", "cycles"):
        base, dual = (row[key] for row in rows)
        print(f"{key:12} throughput {base/dual-1:+.2%}, cycles saved {1-dual/base:.2%}")
    if save:
        save.write_bytes(report.getvalue().encode("ascii"))
    elif (ROOT / ("m5_direct.csv" if direct else "m5_cycles.csv")).read_text(encoding="ascii") != report.getvalue():
        raise ValueError("measured counters differ from published results")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path, nargs="?", help="Verilated m5_soc simulator")
    parser.add_argument("cache", type=Path, nargs="?", help="directory containing Image and board.dtb")
    parser.add_argument("--replay", action="store_true", help="verify saved evidence without simulation")
    parser.add_argument("--direct", action="store_true", help="check RX_FIFO=0 control measurements")
    parser.add_argument("--logs", type=Path, help="new directory in which to retain console and counters")
    parser.add_argument("--csv", type=Path, help="write new measurements instead of checking published CSV")
    args = parser.parse_args()
    if args.replay:
        if args.executable or args.cache or args.logs or args.csv:
            parser.error("--replay takes no other arguments")
        print("Checking saved UART and counter files only. No simulator was run.")
        prefix = "direct_" if args.direct else ""
        compare([validate(w, (ROOT / f"{prefix}uart{w}.txt").read_bytes(),
                          (ROOT / f"{prefix}counters{w}.txt").read_bytes()) for w in (1, 2)],
                direct=args.direct)
        return
    if not args.executable or not args.cache:
        parser.error("provide an executable and image cache, or use --replay")
    prepare(args.cache, offline=True)
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp)
        if args.logs:
            out = args.logs
            out.mkdir(parents=True, exist_ok=False)
        compare([measure(args.executable.resolve(), args.cache, w, out) for w in (1, 2)],
                args.csv, direct=args.direct)


if __name__ == "__main__":
    main()
