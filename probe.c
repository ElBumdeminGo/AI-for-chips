/* Scalar, single-thread memory access probe. */
#ifndef _WIN32
#define _POSIX_C_SOURCE 200809L
#endif
#include <errno.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
#else
#include <time.h>
#endif

static uint64_t now_ns(void) {
#ifdef _WIN32
    LARGE_INTEGER ticks, frequency;
    if (!QueryPerformanceFrequency(&frequency) || !QueryPerformanceCounter(&ticks)) {
        fputs("Performance counter unavailable\n", stderr);
        exit(1);
    }
    uint64_t t = (uint64_t)ticks.QuadPart, f = (uint64_t)frequency.QuadPart;
    return (t / f) * 1000000000 + (t % f) * 1000000000 / f;
#else
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t) != 0) {
        perror("clock_gettime");
        exit(1);
    }
    return (uint64_t)t.tv_sec * 1000000000 + (uint64_t)t.tv_nsec;
#endif
}

static uint64_t positive(const char *s, uint64_t limit) {
    if (!*s || s[strspn(s, "0123456789")]) return 0;
    errno = 0;
    uintmax_t value = strtoumax(s, NULL, 10);
    return errno || value > limit ? 0 : (uint64_t)value;
}

/* Insert each new node after a pseudorandom existing node. This preserves
   one closed cycle that visits every sampled slot exactly once per lap. */
static void prepare(uint64_t *a, uint64_t count, uint64_t step, int chase) {
    uint32_t state = 42;
    a[0] = 0;
    for (uint64_t i = 1; i < count; ++i) {
        uint64_t slot = i * step;
        if (chase) {
            state ^= state << 13;
            state ^= state >> 17;
            state ^= state << 5;
            uint64_t prev = (state % i) * step;
            a[slot] = a[prev];
            a[prev] = slot;
        } else {
            a[slot] = slot;
        }
    }
}

/* Volatile reads keep every pass observable. The checksum wraps modulo 2^64. */
static uint64_t read_passes(const volatile uint64_t *a, uint64_t count,
                            uint64_t step, int chase, uint64_t passes) {
    uint64_t sum = 0, index = 0;
    for (uint64_t p = 0; p < passes; ++p) {
        if (chase) {
            for (uint64_t i = 0; i < count; ++i) {
                index = a[index];
                sum += index;
            }
        } else {
            for (uint64_t i = 0; i < count; ++i) sum += a[i * step];
        }
    }
    if (index != 0) {
        fputs("Pointer cycle did not close\n", stderr);
        exit(1);
    }
    return sum;
}

int main(int argc, char **argv) {
    int chase = argc > 1 && strcmp(argv[1], "chase") == 0;
    uint64_t kib = argc > 2 ? positive(argv[2], 524288) : 0;
    uint64_t bytes = kib * 1024;
    uint64_t spacing = argc > 3 ? positive(argv[3], bytes / 2) : 0;
    uint64_t ms = argc > 4 ? positive(argv[4], 60000) : 250;
    if (argc < 4 || argc > 5 || (!chase && strcmp(argv[1], "stride") != 0) ||
        !kib || !spacing || spacing % 8 || bytes % spacing || !ms) {
        fputs("Usage: probe chase|stride span_KiB spacing_bytes [min_ms]\n"
              "span 1..524288 KiB, spacing multiple of 8 dividing span into "
              "at least two slots, min_ms 1..60000 (default 250)\n", stderr);
        return 2;
    }

    unsigned char *raw = malloc((size_t)bytes + 63);
    if (!raw) {
        fputs("Allocation failed\n", stderr);
        return 1;
    }
    uint64_t *a = (uint64_t *)(raw + (64 - (uintptr_t)raw % 64) % 64);
    uint64_t count = bytes / spacing, step = spacing / 8;
    prepare(a, count, step, chase);
    uint64_t expected = count * (count - 1) / 2 * step;
    uint64_t warmup = read_passes(a, count, step, chase, 1);

    /* Amortize timer overhead across at least 65,536 loads per sample. */
    uint64_t batch = 1 + 65535 / count;
    uint64_t passes = 0, checksum = 0, elapsed, start = now_ns();
    do {
        checksum += read_passes(a, count, step, chase, batch);
        passes += batch;
        elapsed = now_ns() - start;
    } while (elapsed < ms * 1000000);
    free(raw);
    if (warmup != expected || checksum != expected * passes) {
        fputs("Checksum mismatch\n", stderr);
        return 1;
    }
    uint64_t loads = count * passes;
    printf("{\"mode\":\"%s\",\"span_kib\":%" PRIu64 ",\"spacing_bytes\":%" PRIu64
           ",\"passes\":%" PRIu64 ",\"loads\":%" PRIu64 ",\"elapsed_ns\":%" PRIu64
           ",\"ns_per_load\":%.6f,\"checksum\":\"%016" PRIx64 "\"}\n",
           argv[1], kib, spacing, passes, loads, elapsed,
           (double)elapsed / (double)loads, checksum);
    return 0;
}
