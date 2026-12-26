"""Reproduce the Mission 4 simulation suite from any working directory."""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent


def run(*command, cwd=ROOT):
    print("+", *command, flush=True)
    subprocess.run(command, cwd=cwd, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stress", action="store_true", help="100,000 random FP cases per width")
    parser.add_argument("--synth", action="store_true", help="also run generic Yosys synthesis")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        for name in ("m4_atomic", "m4_mmu"):
            run("iverilog", "-g2005", "-Wall", "-s", "tb_"+name, "-o", name+".vvp",
                ROOT / (name+".v"), ROOT / ("tb_"+name+".v"), cwd=tmp)
            run("vvp", name+".vvp", cwd=tmp)
    for test in (("m4_fp_test.py", "--random", "100000" if args.stress else "12000"),
                 ("m4_run.py", "--check"), ("m4_irq_test.py",), ("m4_privilege_test.py",),
                 ("m4_lock_test.py",), ("m4_boot.py", "--delays", "0", "1", "3", "6", "9", "15"),
                 ("m4_user_bench.py",)):
        run(sys.executable, "-B", *test)
    if args.synth:
        run("yosys", "-s", "m4_synth.ys")
    print("All requested checks passed.")


if __name__ == "__main__":
    main()
