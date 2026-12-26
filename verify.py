"""Check the published experiments. Pass --rtl to run Icarus Verilog too."""

import argparse
import csv
import io
import subprocess
import sys
import tempfile
from contextlib import redirect_stdout
from pathlib import Path

import check_prefetch
from experiment import report
from redesign import run
from scheduling import issue_times
from simulator import Config
from workloads import suite

ROOT = Path(__file__).resolve().parent


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def reproducibility():
    result, rows = report(suite(), Config(), True, "synthetic suite, 8,192 loads per trace, seed 42")
    require(result == (ROOT / "RESULTS.md").read_text(encoding="utf8"), "RESULTS.md differs")
    with (ROOT / "results.csv").open(encoding="utf8", newline="") as file:
        expected = list(csv.DictReader(file))
    require(expected == [{k: str(v) for k, v in row.items()} for row in rows], "CSV differs")
    design = io.StringIO()
    with redirect_stdout(design):
        run()
    require(design.getvalue() == (ROOT / "DESIGN_RESULTS.md").read_text(encoding="utf8"),
            "DESIGN_RESULTS.md differs")
    for a, b, expected in [
        ("I", "", (256, 0)), ("I", "I", (293, 512)), ("M", "M", (682, 1024)),
        ("I", "M", (512, 512)), ("MI", "MII", (293, 512)),
    ]:
        require(issue_times(a, b, True) == expected, f"issue simulation differs for {a}/{b}")
    print(f"Reproduced {len(rows)} counter rows, both CPU reports and the issue model.")


def rtl():
    check_prefetch.main()
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp) / "test.vvp"
        for name in ("load_window", "delta_table", "smt_issue", "bank_map"):
            subprocess.run(["iverilog", "-g2005", "-Wall", "-s", f"tb_{name}",
                            "-o", out, f"{name}.v", f"tb_{name}.v"], cwd=ROOT, check=True)
            subprocess.run(["vvp", out], check=True)
        subprocess.run(["iverilog", "-g2005", "-Wall", "-s", "read_frontend", "-o", out,
                        "load_window.v", "prefetch_engine.v", "delta_table.v"], cwd=ROOT, check=True)
        print("Elaborated the integrated read_frontend.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rtl", action="store_true")
    args = parser.parse_args()
    subprocess.run([sys.executable, "-B", "-m", "unittest", "-v", "test_simulator", "banking"],
                   cwd=ROOT, check=True)
    reproducibility()
    if args.rtl:
        rtl()
