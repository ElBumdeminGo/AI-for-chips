"""Synthetic line-access kernels and a strict CSV importer for demand loads.

Each access represents one sampled load, usually the first word of a 64-byte
line. PCs and compute gaps are illustrative. No phone traces are included.
"""

import csv
import random
import re
from pathlib import Path
from typing import NamedTuple


class Access(NamedTuple):
    pc: int                 # Byte address of the load instruction
    address: int            # Byte address of the data
    gap: int = 1            # Minimum issue interval to the next load, in cycles
    dependent: bool = False  # This load needs the previous load's result


def suite(n: int = 8192, seed: int = 42) -> dict[str, list[Access]]:
    """Return equal-length traces in a fixed order, using a private RNG."""
    if not isinstance(n, int) or not 1 <= n <= (1 << 42) // 3:
        raise ValueError("n must be positive and fit a 48-bit stride trace")
    rng = random.Random(seed)
    chain = list(range(n))
    rng.shuffle(chain)  # Follow one randomly ordered cycle through n nodes.

    def tile(i):
        # Pack four rows of eight lines in column order for a transpose.
        block, k = divmod(i, 32)
        return 32 * block + 8 * (k % 4) + k // 4

    def plane(i):
        # Blend two planes. Each row has three useful lines and one padding
        # line. The second load in each pair is followed by vector arithmetic.
        pair, side = divmod(i, 2)
        line = pair + pair // 3
        return Access(0x114 + 4 * side, (side << 47) + 64 * line, 8 if side else 1)

    def sparse(i):
        # Block-sparse gather with four selected vectors per eight-vector block.
        block, slot = divmod(i, 4)
        return 8 * block + (0, 2, 5, 6)[slot]

    def phase(i):
        # One indexed load alternates between sorted and irregular batches.
        # Both phases work within a fresh region of 512 lines.
        batch, j = divmod(i, 512)
        return 512 * batch + (rng.randrange(512) if batch % 2 else j)

    return {
        "stream": [Access(0x100, 64 * i, 4) for i in range(n)],
        "stride": [Access(0x104, 192 * i, 6) for i in range(n)],
        "hot": [Access(0x108, 64 * (i % 256), 2) for i in range(n)],
        "chase": [Access(0x10C, 64 * line, 1, i > 0) for i, line in enumerate(chain)],
        "tile-pack": [Access(0x110, 64 * tile(i), 3) for i in range(n)],
        "planes": [plane(i) for i in range(n)],
        "sparse": [Access(0x11C, 64 * sparse(i), 12) for i in range(n)],
        "phases": [Access(0x120, 64 * phase(i), 6) for i in range(n)],
    }


def _number(value: str, name: str, bits: int) -> int:
    if not re.fullmatch(r"[0-9]+|0[xX][0-9a-fA-F]+", value):
        raise ValueError(f"{name} must be a decimal or 0x-prefixed integer")
    result = int(value, 16 if value.lower().startswith("0x") else 10)
    if result >= 1 << bits:
        raise ValueError(f"{name} exceeds {bits} bits")
    return result


def load_trace(path: str | Path) -> list[Access]:
    """Read UTF-8 CSV. Addresses can be decimal or hexadecimal with a 0x prefix."""
    trace = []
    with Path(path).open(encoding="utf-8-sig", newline="") as stream:
        rows = csv.reader(stream, strict=True)
        try:
            if next(rows, None) != list(Access._fields):
                raise ValueError("expected header pc,address,gap,dependent")
            for row in rows:
                if len(row) != 4:
                    raise ValueError("expected four columns")
                p, a, gap, dep = (field.strip() for field in row)
                pc = _number(p, "pc", 64)
                address = _number(a, "address", 48)
                if pc % 4:
                    raise ValueError("pc must be a multiple of four")
                if not re.fullmatch(r"[0-9]+", gap) or int(gap) < 1:
                    raise ValueError("gap must be a positive decimal integer")
                if dep not in ("0", "1"):
                    raise ValueError("dependent must be 0 or 1")
                trace.append(Access(pc, address, int(gap), dep == "1"))
        except (csv.Error, ValueError) as error:
            raise ValueError(f"{path}, line {max(1, rows.line_num)}: {error}") from error
    if not trace:
        raise ValueError(f"{path}: expected at least one access")
    return trace
