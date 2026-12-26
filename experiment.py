"""Run paired simulations. Python 3.10+, no third-party packages."""

import argparse
import csv
from dataclasses import asdict, replace
from pathlib import Path
from statistics import geometric_mean

from simulator import Config, simulate
from workloads import load_trace, suite


def compare(traces, config, case, rows):
    gains, traffic = [], []
    summary = []
    for name, trace in traces.items():
        runs = {}
        for policy in ("off", "stride", "adaptive"):
            stats = simulate(trace, policy, config)
            runs[policy] = stats
            rows.append(dict(case=case, trace=name, policy=policy, **asdict(config),
                             **asdict(stats), transfers=stats.transfers))
        off, base, new = runs["off"], runs["stride"], runs["adaptive"]
        gain = base.cycles / new.cycles
        ratio = new.transfers / base.transfers
        gains.append(gain)
        traffic.append(ratio)
        summary.append(f"| {name} | {off.cycles:,} | {base.cycles:,} | {new.cycles:,} "
                       f"| {gain-1:+.2%} | {ratio-1:+.2%} | {new.timely:,} | {new.late:,} |")
    return summary, geometric_mean(gains), min(gains), max(traffic), sum(g >= 1.30 for g in gains)


def report(traces, cfg, sweep=False, source="custom CSV"):
    rows = []
    data, avg, worst, traffic, wins = compare(traces, cfg, "primary", rows)
    met = avg >= 1.30
    lines = [
        "# CPU memory simulation results", "",
        f"**{avg-1:+.2%}** geometric mean throughput versus PC stride. "
        f"The 30% simulation goal was **{'met' if met else 'missed'}**. "
        f"{wins} of {len(traces)} traces reached 1.30x individually.", "",
        "This is a synthetic timing model. No Snapdragon or Kirin device was measured.", "",
        f"Input is the {source}. All policies start cold and replay identical loads.", "",
        "## Cycles and traffic", "",
        "| Trace | Off | Stride | Adaptive | Throughput change | Transfer change | Timely | Late |",
        "|:------|----:|-------:|---------:|-------------:|------------:|-------:|-----:|",
        *data, "",
        "Throughput change equals stride cycles divided by adaptive cycles, minus one. "
        "Transfers count 64-byte reads accepted into the memory queue by the last "
        "demand retirement, including requests that may start or finish later. "
        "Timely counts first uses of ready speculative lines. Late counts first demands "
        "merging into an outstanding prefetch, which can still hide part of the wait.", "",
        f"Worst throughput change {worst-1:+.2%}. Largest change in transfers {traffic-1:+.2%}.", "",
        "## Primary configuration", "",
        f"{cfg.sets} sets x {cfg.ways} ways, {cfg.hit}-cycle hits, "
        f"{cfg.miss}-cycle uncontended misses, one transfer every {cfg.interval} cycles, "
        f"{cfg.slots} miss slots, a {cfg.window}-load window and lookahead of "
        f"{cfg.distance} same-PC accesses.", "",
    ]
    if sweep:
        lines.extend(["## Sensitivity to one parameter at a time", "",
                      "Each row compares both predictors at the same settings. "
                      "These variations do not replace the primary result.", "",
                      "| Setting | Geometric mean change | Worst trace change | Max transfer change |",
                      "|:--------|-----------------:|--------------:|----------------:|"])
        for key, values in (("window", [1, 8]), ("distance", [2, 8]),
                            ("miss", [60, 160]), ("interval", [8])):
            for value in values:
                if value == getattr(cfg, key) or (key == "miss" and value <= cfg.hit):
                    continue
                alt = replace(cfg, **{key: value})
                label = f"{key}={value}"
                _, mean, low, high, _ = compare(traces, alt, label, rows)
                lines.append(f"| {label} | {mean-1:+.2%} | {low-1:+.2%} | {high-1:+.2%} |")
        lines.append("")
    return "\n".join(lines), rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--loads", type=int, default=8192, help="loads per synthetic trace")
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--trace", type=Path, help="use one external CSV instead of the suite")
    parser.add_argument("--sweep", action="store_true", help="include sensitivity cases")
    parser.add_argument("--csv", type=Path, help="save raw counters")
    parser.add_argument("--markdown", type=Path, help="save the printed report")
    for field, default in asdict(Config()).items():
        parser.add_argument("--" + field, type=int, default=default,
                            help=f"model parameter (default {default})")
    args = parser.parse_args()
    try:
        files = [p.resolve() for p in (args.trace, args.csv, args.markdown) if p]
        if len(set(files)) != len(files):
            parser.error("input and output paths must be distinct")
        cfg = Config(**{key: getattr(args, key) for key in asdict(Config())})
        if args.trace:
            traces = {"external": load_trace(args.trace)}
            source = f"custom CSV, {len(traces['external']):,} loads"
        else:
            traces = suite(args.loads, args.seed)
            source = f"synthetic suite, {args.loads:,} loads per trace, seed {args.seed}"
        result, rows = report(traces, cfg, args.sweep, source)
        if args.markdown:
            args.markdown.write_text(result, encoding="utf-8", newline="\n")
        if args.csv:
            with args.csv.open("w", newline="", encoding="utf-8") as output:
                writer = csv.DictWriter(output, fieldnames=list(rows[0]), lineterminator="\n")
                writer.writeheader()
                writer.writerows(rows)
        print(result)
    except (OSError, ValueError) as exc:
        parser.error(str(exc))


if __name__ == "__main__":
    main()
