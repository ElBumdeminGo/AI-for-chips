"""Compare the two-cycle RTL engine against Predictor("adaptive", 4).

Run with Python 3.10+ and Icarus Verilog (iverilog and vvp) on PATH.
The testbench handles latency and discards in-flight outputs at reset.
"""

import random
import shutil
import subprocess
import tempfile
from pathlib import Path

from predictor import Predictor


ROOT = Path(__file__).resolve().parent
LIMIT = 1 << 42


def requests():
    """Yield reset, demand_valid, byte PC and line for each sampled cycle."""
    yield True, False, 0, 0
    # Repeated nonuniform strides, negative labels, and wide strides whose
    # four-step extrapolation must not wrap into a same-page displacement.
    for pc, base, pattern in (
        (0x100, 0, (1, 7)),
        (0x104, LIMIT - 1, (-1, -7)),
        (0x108, 30000, (33,)),
        (0x10C, 50000, (-17,)),
        (0x110, 150, (1, 1, -1, 2, 0, 64, -64, -63, 63)),
    ):
        line = base
        for i in range(256):
            yield False, True, pc, line
            line += pattern[i % len(pattern)]

    # Low PC index alias, high bits outside the 16-bit signature, full
    # address wrap, and a reset while a prediction is still pending.
    for line in (LIMIT - 2, LIMIT - 1, 0, 1, 2, 3, 4):
        yield False, True, 0x180 | ((line & 1) << 62), line
    yield False, True, 0x280, 5
    yield False, True, 0x180, 6
    yield True, True, 0x180, 7

    rng = random.Random(42)
    positions = [rng.randrange(LIMIT) for _ in range(16)]
    patterns = [(1,), (-1,), (1, 7), (3, -1, 2), (-2, -6), (0, 1, 2), (4,), (-3,)]
    counts = [0] * len(positions)
    for i in range(20000):
        stream = rng.randrange(len(positions))
        pc = 0x1000 + 4 * stream
        if rng.randrange(16) == 0:
            pc += 0x100  # same history slot with a different tag
        pattern = patterns[stream % len(patterns)]
        delta = pattern[counts[stream] % len(pattern)]
        if rng.randrange(20) == 0:
            delta = rng.choice((-64, 0, 64, 1 << 37, rng.randrange(-127, 128)))
        positions[stream] = (positions[stream] + delta) % LIMIT
        counts[stream] += 1
        yield i % 1297 == 0, rng.randrange(10) != 0, pc, positions[stream]


def vectors():
    model = Predictor("adaptive", 4)
    for reset, valid, pc, line in requests():
        if reset:
            model = Predictor("adaptive", 4)
        target = model.observe(pc, line) if valid and not reset else None
        yield f"{int(reset)} {int(valid)} {pc:x} {line:x} {int(target is not None)} {target or 0:x}"


def main():
    if not all(shutil.which(name) for name in ("iverilog", "vvp")):
        raise SystemExit("Install Icarus Verilog and put iverilog and vvp on PATH.")
    sources = ["delta_table.v", "prefetch_engine.v", "tb_prefetch_engine.v"]
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        lines = list(vectors())
        (folder / "vectors.txt").write_text(
            f"{len(lines)}\n" + "\n".join(lines) + "\n", encoding="ascii"
        )
        subprocess.run(
            ["iverilog", "-g2005", "-Wall", "-s", "tb_prefetch_engine", "-o",
             "engine.vvp", *(ROOT / name for name in sources)],
            cwd=folder, check=True,
        )
        subprocess.run(["vvp", "engine.vvp", "+vectors"], cwd=folder, check=True)
        print(f"Compared {len(lines):,} input cycles with the Python predictor.")


if __name__ == "__main__":
    main()
