"""Reproduce the wider load-window experiment, isolating each hardware change."""

from dataclasses import replace
from statistics import geometric_mean

from simulator import Config, simulate
from workloads import suite


def paired(traces, configs):
    return {name: [simulate(trace, policy, cfg).cycles for policy, cfg in configs]
            for name, trace in traces.items()}


def run():
    traces = suite()
    small = Config()
    wide = replace(small, window=8)
    matrix = paired(traces, [("stride", small), ("adaptive", small),
                             ("stride", wide), ("adaptive", wide)])
    print("# Load window redesign\n")
    print("Each cell in the first four columns counts simulated cycles for 8,192 "
          "loads. The last column compares the combined proposal to 4-slot stride.\n")
    print("| Trace | 4 stride | 4 adaptive | 8 stride | 8 adaptive | Change |")
    print("|:------|---------:|-----------:|---------:|-----------:|-------:|")
    for name, (a, b, c, d) in matrix.items():
        print(f"| {name} | {a:,} | {b:,} | {c:,} | {d:,} | {a/d-1:+.2%} |")
    base, learned, deeper, both = map(geometric_mean, zip(*matrix.values()))
    print("\n## Equal weighting across traces\n")
    print("| Change | Throughput change |")
    print("|:-------|------------------:|")
    for label, ratio in [
        ("Predictor only, 4 loads", base/learned),
        ("Window only, PC stride", base/deeper),
        ("Window and predictor", base/both),
        ("Predictor only, 8 loads", deeper/both),
    ]:
        print(f"| {label} | {ratio-1:+.2%} |")
    print("\n## Stress tests\n")
    print("Same eight traces. Each row changes one assumption for both policies. "
          "Compare PC stride against adaptive with a different window.\n")
    print("| Configuration | Throughput change |")
    print("|:--------------|------------------:|")
    for label, old, new in [
        ("8 to 16 loads", wide, replace(small, window=16)),
        ("4 to 8, one transfer per 16 cycles", replace(small, interval=16),
         replace(wide, interval=16)),
        ("4 to 8, six miss slots", replace(small, slots=6), replace(wide, slots=6)),
        ("4 to 8, 40-cycle misses", replace(small, miss=40), replace(wide, miss=40)),
    ]:
        values = paired(traces, [("stride", old), ("adaptive", new)])
        change = geometric_mean(a/b for a, b in values.values()) - 1
        print(f"| {label} | {change:+.2%} |")
    print("\nThe larger window spends more state on independent reads. Neither "
          "size is a measured Oryon parameter. Timing, power and area costs could "
          "outweigh the modeled gain.")


if __name__ == "__main__":
    run()
