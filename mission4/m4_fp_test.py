"""Check floating-point RTL against an exact dyadic integer reference.

Run python m4_fp_test.py with iverilog and vvp on PATH. No third-party
Python packages are required. All transient files go under a temporary path.
"""

import argparse
import itertools
import random
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent
IOC, OFC, UFC, IXC = 1, 4, 8, 16


def reference(e, f, op, a, b):
    """Form the exact signed integer times a power of two, then round once."""
    bias = (1 << (e - 1)) - 1
    unit = 1 << f
    sign = 1 << (e + f)
    inf = ((1 << e) - 1) * unit
    qnan = inf + unit // 2
    if op == 3:
        return qnan, IOC
    if op == 1:
        b ^= sign
    u, v = a % sign, b % sign
    negative = (a ^ b) & sign
    if u > inf or v > inf:
        return qnan, IOC if inf < u < qnan or inf < v < qnan else 0
    if u == inf or v == inf:
        if op == 2:
            return (qnan, IOC) if min(u, v) == 0 else (negative | inf, 0)
        if u == v and negative:
            return qnan, IOC
        return (a if u == inf else b), 0

    def unpack(value):
        exponent, fraction = divmod(value % sign, unit)
        coefficient = fraction + (unit if exponent else 0)
        return (-coefficient if value & sign else coefficient), max(1, exponent) - bias - f

    x, px = unpack(a)
    y, py = unpack(b)
    if op == 2:
        exact, power = x * y, px + py
        zero_sign = negative
    else:
        power = min(px, py)
        exact = (x << (px - power)) + (y << (py - power))
        zero_sign = a & b & sign
    if not exact:
        return zero_sign, 0

    out_sign = sign if exact < 0 else 0
    magnitude = abs(exact)
    exponent = magnitude.bit_length() - 1 + power
    scale = max(1 - bias, exponent)
    # Divide by one unit in the target grid, including the subnormal grid.
    distance = scale - f - power
    denominator = 1 << max(0, distance)
    integer, remainder = divmod(magnitude << max(0, -distance), denominator)
    if 2 * remainder > denominator or (2 * remainder == denominator and integer % 2):
        integer += 1
    # Let an integer carry increment the encoded exponent naturally.
    encoded = (scale + bias - 1) * unit + integer
    if encoded >= inf:
        return out_sign | inf, OFC | IXC
    flags = 0
    if remainder:
        flags = IXC | (UFC if exponent < 1 - bias else 0)
    return out_sign | encoded, flags


def vectors(e, f, count):
    rng = random.Random(2026 + f)
    bias = (1 << (e - 1)) - 1
    unit = 1 << f
    sign = 1 << (e + f)
    one = bias * unit
    inf = sign - unit
    half_ulp = (bias - f - 1) * unit
    # Include both signs of zero, boundary neighbors, signaling/quiet NaNs
    # and the exact halfway addends for even and odd significands near 1.
    edges = [0, 1, 2, 3, unit // 2, unit - 1, unit, unit + 1, half_ulp - 1,
             half_ulp, half_ulp + 1, one - unit, one - 1, one, one + 1,
             one + unit, inf - 1, inf, inf + 1, inf + unit // 2, sign - 1]
    edges += [sign | x for x in edges]
    yield from itertools.product(range(3), edges, edges)
    yield 3, one, one
    for i in range(count):
        op = i % 3
        a = rng.randrange(2 * sign)
        b = rng.randrange(2 * sign)
        if i % 4 == 1:
            # Force near cancellation or a guard/round/sticky boundary.
            gap = rng.choice((0, 1, f, f + 1, f + 2, f + 3))
            b = max(0, (a % sign) // unit - gap) * unit + b % unit
            b |= (a & sign) ^ (sign if op == 0 else 0)
        elif i % 4 == 2:
            # Exercise denormal inputs, including subnormal x large normal.
            a = (a & sign) | (a % unit)
        yield op, a, b


def check(folder, e, f, count):
    cases = list(vectors(e, f, count))
    with (folder / "fp.txt").open("w", encoding="ascii") as output:
        print(len(cases), file=output)
        for op, a, b in cases:
            value, flags = reference(e, f, op, a, b)
            print(f"{op:x} {a:x} {b:x} {value:x} {flags:x}", file=output)
    subprocess.run(
        ["iverilog", "-g2005", "-Wall", "-s", "tb_m4_fp",
         f"-Ptb_m4_fp.E={e}", f"-Ptb_m4_fp.F={f}", "-o", "fp.vvp",
         ROOT / "m4_fp.v", ROOT / "tb_m4_fp.v"], cwd=folder, check=True,
    )
    subprocess.run(["vvp", "fp.vvp"], cwd=folder, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--random", type=int, default=12000,
                        help="additional random vectors per width")
    args = parser.parse_args()
    if args.random < 0:
        parser.error("--random must be nonnegative")
    if not all(shutil.which(tool) for tool in ("iverilog", "vvp")):
        raise SystemExit("Icarus Verilog must be on PATH")
    with tempfile.TemporaryDirectory() as tmp:
        for e, f in ((8, 23), (11, 52)):
            check(Path(tmp), e, f, args.random)


if __name__ == "__main__":
    main()
