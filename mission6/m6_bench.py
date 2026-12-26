"""Validate real UART output, cycle accounting, and the Mission 5 control."""
from pathlib import Path
import argparse
import re
import subprocess
import sys

HERE = Path(__file__).resolve().parent
M5 = HERE.parent / "mission5"
sys.path.insert(0, str(M5))
from m5_bench import validate as baseline
from m5_image import prepare as check_m5
from m6_image import prepare as check_m6


def read(path):
    return path.read_bytes().replace(b"\r", b"").decode("utf-8")


def required(condition, reason):
    if not condition:
        raise ValueError(reason)


def validate(folder, name):
    console = read(folder / (name + "_uart.txt"))
    log = read(folder / (name + "_counters.txt"))
    lines = [line for line in log.splitlines() if line.startswith("PASS ")]
    required(len(lines) == 1 and log.rstrip().endswith(lines[0]), "run did not pass")
    r = {k: int(v) for k, v in re.findall(r"\b(\w+)=(\d+)\b", lines[0])}
    required("Kernel panic" not in console and "M6_FAIL" not in console, "guest failure")
    width = 2 if name == "dual" else 4
    required(r["width"] == width and r[f"n{width}"] > 0, "incorrect width")
    if width == 2:
        required(r["n3"] == r["n4"] == 0, "illegal wide retirement")
    n = [r[f"n{i}"] for i in range(1, 5)]
    required(sum(n) + r["traps"] + r["stalls"] == r["cycles"], "cycle accounting")
    required(sum(i * count for i, count in enumerate(n, 1)) == r["retired"], "retire accounting")
    required(min(r[k] for k in ("mtimer", "user", "ecalls")) > 0, "missing events")
    timeline = [r["banner"], r["first_user"]]
    if name != "legacy":
        required(r["vm"] >= r["user_vm"] == r["user"] and r["roots"] >= 2,
                 "untranslated userspace or missing context switches")
        required(r["stalls"] >= r["walks"] >= r["fills"] > 0, "page walker")
        required(min(r[k] for k in ("stimer", "u_exec", "u_load", "u_store")) > 0,
                 "missing delegated interrupts or U-mode faults")
        for cause in ("c", "d", "f"):
            required(re.search(rf"TRAP cycle=\d+ priv=0 pc=\w+ cause={cause} tval=\w+ satp=[89a-f]", log),
                     f"missing U-mode fault {cause}")
        # Demand paging can produce the same fault codes. Correlate the
        # actual addresses, instruction pointer and distinct SATP contexts.
        events = re.findall(r"TRAP cycle=\d+ priv=0 pc=(\w+) cause=([cdf]) "
                            r"tval=(\w+) satp=([89a-f]\w{7})", log)
        contexts = {satp for _, _, _, satp in events}
        required(len(contexts) >= 3, "missing address space changes")
        kernel = {satp for _, c, addr, satp in events if c == "d" and addr == "c0400000"}
        writes = [(int(addr, 16), satp) for _, c, addr, satp in events if c == "f"]
        targets = [(int(addr, 16), satp) for pc, c, addr, satp in events
                   if c == "c" and pc == addr]
        required(any(x == w + 4 and len({kctx, wctx, xctx}) == 3
                     for kctx in kernel for w, wctx in writes for x, xctx in targets),
                 "missing isolated load/store/execute fault sequence")
        required("Linux version 5.15.43" in console and "Run /init as init process" in console,
                 "missing kernel or init")
        # A kernel fault dump may interrupt a guest line in the serial queue.
        console = re.sub(r"\[\s*\d+\.\d+\] [^\n]*\n", "", console)
        markers = ["M6 init online",
                   "PASS child private write isolated from parent", "PASS read-only store SIGSEGV",
                   "PASS kernel-range load SIGSEGV", "PASS non-executable instruction fetch SIGSEGV",
                   "\nM6_ISOLATION_PASS\n"]
    else:
        required(r["vm"] == r["walks"] == r["roots"] == 0, "legacy translation")
        timeline.extend([r["login"], r["shell"]])
        markers = ["Linux version 6.1.14", "Run /init as init process", "Welcome to Buildroot",
                   "login: ", "# ", "uname -s; echo M5_''Linux_PASS", "\nLinux\nM5_Linux_PASS\n"]
    timeline.append(r["cycles"])
    required(timeline[0] > 0 and all(a < b for a, b in zip(timeline, timeline[1:])),
             "out of order milestones")
    pos = 0
    for marker in markers:
        found = console.find(marker, pos)
        required(found >= 0, f"missing UART marker {marker!r}")
        pos = found + len(marker)
    return r


def execute(exe, folder, name, cache):
    args = [exe.resolve(), "2" if name == "dual" else "4", "500000000",
            cache/"Image", cache/"board.dtb"]
    if name != "legacy":
        initrd = cache / "initramfs.cpio"
        check_m6(cache, initrd.stat().st_size, offline=True)
        args.extend([cache/"sbi.bin", initrd])
    else:
        check_m5(cache, offline=True)
    folder.mkdir(exist_ok=True, parents=True)
    out, stats = folder/(name+"_uart.txt"), folder/(name+"_counters.txt")
    with out.open("xb") as a, stats.open("xb") as b:
        subprocess.run(args, stdout=a, stderr=b, check=True)
    for path in (out, stats):
        path.write_bytes(path.read_bytes().replace(b"\r", b""))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--replay", action="store_true", help="check existing logs only")
    parser.add_argument("--sim", type=Path)
    parser.add_argument("--m5", type=Path, help="Mission 5 image cache")
    parser.add_argument("--m6", type=Path, help="Mission 6 boot files")
    parser.add_argument("--out", type=Path, help="directory for new logs")
    args = parser.parse_args()
    folder = args.out or HERE
    if args.replay:
        required(not (args.sim or args.m5 or args.m6), "replay reads logs only")
        print("Validating recorded transcripts. No RTL was executed.")
    else:
        if not all((args.sim, args.m5, args.m6, args.out)):
            parser.error("supply --sim --m5 --m6 --out, or use --replay")
        execute(args.sim, folder, "legacy", args.m5)
        execute(args.sim, folder, "mmu", args.m6)
        execute(args.sim, folder, "dual", args.m6)
    old = baseline(2, (M5/"uart2.txt").read_bytes(), (M5/"counters2.txt").read_bytes())
    new = validate(folder, "legacy")
    mmu = validate(folder, "mmu")
    dual = validate(folder, "dual")
    print("Sv32 isolation passed,", mmu["cycles"], "cycles,", mmu["roots"], "user page-table roots")
    print(f"Within Mission 6, Sv32 dual to four issue: {dual['cycles']:,} -> {mmu['cycles']:,}, "
          f"throughput {dual['cycles']/mmu['cycles']-1:+.2%}")
    print("Identical NOMMU guest, Mission 5 dual issue vs Mission 6 four issue")
    for key in ("banner", "first_user", "login", "shell", "cycles"):
        a, b = old[key], new[key]
        print(f"{key:12s} {a:12,d} -> {b:12,d}  throughput {a/b-1:+.2%}  cycles {b/a-1:+.2%}")
    required(old["cycles"] * 10 >= new["cycles"] * 13, "30% throughput goal missed")


if __name__ == "__main__":
    main()
