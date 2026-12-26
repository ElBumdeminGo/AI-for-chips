# CPU memory probe

Use this C11 program to check memory assumptions on a Snapdragon 8 Elite Extreme Gen 6 device. It measures the CPU already in the phone. It cannot install or benchmark a proposed hardware prefetcher.

## Host smoke test

From this directory, run these commands with GCC or Clang on a POSIX host.

```sh
cc -O3 -std=c11 -Wall -Wextra probe.c -o /tmp/probe
/tmp/probe chase 4096 64 100
/tmp/probe stride 4096 64 100
```

On Windows with MinGW GCC, use `gcc -O3 -std=c11 -Wall -Wextra probe.c -o "$env:TEMP\probe.exe"` in PowerShell and run `& "$env:TEMP\probe.exe" chase 4096 64 100`. If the compiler cannot handle non-ASCII paths, use an ASCII-only compiler and temporary directory.

## Android arm64

Use a device authorized for [adb](https://developer.android.com/tools/adb). Set `ANDROID_NDK_HOME` to the installed [NDK](https://developer.android.com/ndk/guides/other_build_systems) directory. The example uses PowerShell on x86-64 Windows.

```powershell
$clang = "$env:ANDROID_NDK_HOME\toolchains\llvm\prebuilt\windows-x86_64\bin\clang.exe"
& $clang --target=aarch64-linux-android26 -O3 -std=c11 -Wall -Wextra probe.c -o "$env:TEMP\probe-arm64"
adb shell getprop ro.soc.model
adb push "$env:TEMP\probe-arm64" /data/local/tmp/ai-chips-probe
adb shell chmod 755 /data/local/tmp/ai-chips-probe
adb shell /data/local/tmp/ai-chips-probe chase 65536 64 250
adb shell /data/local/tmp/ai-chips-probe stride 65536 64 250
```

## Measurement protocol

`probe chase|stride span_KiB spacing_bytes [min_ms]` reads one 64-bit word per slot across a 64-byte-aligned allocation. Choose 1–524288 KiB and a spacing divisible by eight that divides the span into at least two slots. Minimum time is 1–60000 ms, default 250. Each run warms up once and times complete passes with a monotonic clock. Allocation and initialization are outside the timed interval.

1. Record phone model, SoC, OS build, compiler and flags, power mode, and thermal state. Use the same core affinity where permitted. Record when scheduling is uncontrolled.
2. Start with spans of 32, 256, 2048, 16384 and 65536 KiB and spacings of 64 and 128 bytes. Repeat each combination seven times for both modes. Alternate mode order each round and let the device cool between rounds.
3. Save each successful run's single JSON line. Report median and interquartile range of `ns_per_load` within each configuration. Check `loads = passes × span_kib × 1024 / spacing_bytes`. The program checks the sum of loaded word indices modulo 2⁶⁴ and prints it in hexadecimal. The checksum varies with pass count.

**Chase** follows a single pseudorandom cycle (fixed seed 42). Each address depends on the preceding read. Use changes in time across spans to estimate the cost of dependent accesses, including address translation and loop overhead.

**Stride** scans the same slots in increasing order. Independent reads can overlap. Use this curve to check whether a model reproduces the trend for regular accesses. Larger spacings reduce the number of sampled words at fixed span. Neither mode isolates a cache level or measures application performance. The ratio between modes cannot establish progress toward a 30% speedup.
