"""Deterministic AArch64 kernels and checks. Requires keystone-engine==0.9.2.

Code starts at byte zero. Initial data starts at 0x1000 with zero padding.
The programs are single-thread workloads, with no system calls or OS.
"""

import random
import struct

from keystone import Ks, KS_ARCH_ARM64, KS_MODE_LITTLE_ENDIAN


def _kernels():
    rng = random.Random(301)
    words = rng.randbytes(256)
    yield "prefix-sum", """
        movz x0, #0x1000
        movz x1, #0x1100
        movz w2, #64
        movz w3, #0
    loop:
        ldr w4, [x0]
        add w3, w3, w4
        str w3, [x1]
        add x0, x0, #4
        add x1, x1, #4
        subs w2, w2, #1
        b.ne loop
    """, words

    # Four independent 64-bit reduction chains over unsigned words.
    yield "sum-four", """
        movz x0, #0x1000
        movz w1, #16
    loop:
        ldr w2, [x0]
        ldr w3, [x0, #4]
        ldr w4, [x0, #8]
        ldr w5, [x0, #12]
        add x6, x6, x2
        add x7, x7, x3
        add x8, x8, x4
        add x9, x9, x5
        add x0, x0, #16
        sub w1, w1, #1
        cbnz w1, loop
        add x6, x6, x7
        add x8, x8, x9
        add x6, x6, x8
        str x6, [x0]
    """, words

    # The next node address is unavailable until its predecessor returns.
    order = list(range(64))
    rng.shuffle(order)
    nodes = bytearray(1024)
    for i, node in enumerate(order):
        link = 0x1000 + order[i + 1] * 16 if i + 1 < len(order) else 0
        struct.pack_into("<QQ", nodes, node * 16, link, node + 1)
    yield "list-walk", f"""
        movz x0, #{0x1000 + order[0] * 16}
        movz x1, #0
    loop:
        ldr x2, [x0, #8]
        ldr x0, [x0]
        add x1, x1, x2
        cbnz x0, loop
        movz x0, #0x1400
        str x1, [x0]
    """, bytes(nodes)

    yield "histogram", """
        movz x0, #0x1000
        movz x1, #0x1100
        movz w2, #64
    loop:
        ldrb w3, [x0]
        add x4, x1, x3, lsl #2
        ldr w5, [x4]
        add x0, x0, #1
        add w5, w5, #1
        str w5, [x4]
        subs w2, w2, #1
        b.ne loop
    """, bytes(rng.randrange(8) for _ in range(64))

    # Signed 32-bit samples, clipped to the output byte range.
    yield "clip", """
        movz x0, #0x1000
        movz x1, #0x1100
        movz w2, #48
        movz w3, #255
    loop:
        ldr w4, [x0]
        cmp w4, #0
        csel w5, w4, wzr, ge
        cmp w5, w3
        csel w5, w5, w3, le
        strb w5, [x1]
        add x0, x0, #4
        add x1, x1, #1
        subs w2, w2, #1
        b.ne loop
    """, struct.pack("<48i", *(rng.randrange(-128, 384) for _ in range(48)))

    # In-place insertion sort with data-dependent shifts and early exits.
    yield "insertion-sort", """
        movz x0, #0x1000
        add x1, x0, #4
        add x2, x0, #44
    outer:
        ldr w3, [x1]
        mov x4, x1
    inner:
        cmp x4, x0
        b.eq insert
        ldur w5, [x4, #-4]
        cmp w5, w3
        b.le insert
        str w5, [x4]
        sub x4, x4, #4
        b inner
    insert:
        str w3, [x4]
        add x1, x1, #4
        cmp x1, x2
        b.lo outer
    """, struct.pack("<11i", 20, 7, -4, 9, 3, 7, 8, -8, 4, -1, 0)

    # 1:2:1 smoothing of 16-bit samples, discarding the two boundaries.
    yield "smooth", """
        movz x0, #0x1000
        movz x1, #0x1100
        movz w2, #48
    loop:
        ldrh w3, [x0]
        ldrh w4, [x0, #2]
        ldrh w5, [x0, #4]
        add w3, w3, w5
        add w3, w3, w4, lsl #1
        lsr w3, w3, #2
        strh w3, [x1]
        add x0, x0, #2
        add x1, x1, #2
        subs w2, w2, #1
        b.ne loop
    """, rng.randbytes(100)

    # Serial integer recurrence, with a separate loop on each bitmap word.
    yield "popcount", """
        movz x0, #0x1000
        movz w1, #4
        movz w2, #0
    word:
        ldr x3, [x0]
        add x0, x0, #8
        cbz x3, next
    bit:
        sub x4, x3, #1
        and x3, x3, x4
        add w2, w2, #1
        cbnz x3, bit
    next:
        subs w1, w1, #1
        b.ne word
        str w2, [x0]
    """, rng.randbytes(32)

    # Sum of absolute byte differences between two equal-length rows.
    yield "row-sad", """
        movz x0, #0x1000
        movz x1, #0x1040
        movz w2, #64
    loop:
        ldrb w3, [x0]
        ldrb w4, [x1]
        subs w3, w3, w4
        csneg w3, w3, w3, pl
        add w5, w5, w3
        add x0, x0, #1
        add x1, x1, #1
        sub w2, w2, #1
        cbnz w2, loop
        str w5, [x1]
    """, rng.randbytes(128)

    # Unsigned 16-element dot product. Each multiply-add consumes the
    # previous 64-bit accumulator, so the arithmetic chain is serial.
    yield "dot-product", """
        movz x0, #0x1000
        movz x1, #0x1020
        movz w2, #16
        movz x5, #0
    loop:
        ldrh w3, [x0]
        ldrh w4, [x1]
        madd x5, x3, x4, x5
        add x0, x0, #2
        add x1, x1, #2
        subs w2, w2, #1
        b.ne loop
        str x5, [x1]
    """, rng.randbytes(64)


CONDITIONS = "eq ne hs lo mi pl vs vc hi ls ge lt gt le al nv".split()


def _directed():
    # Distinguish register 31 as SP, WSP and the hardwired zero register.
    yield "check-reg31", """
        movz x0, #0x10f0
        add sp, x0, #0
        sub wsp, wsp, #16
        mov x1, sp
        movn x2, #0
        str x2, [sp]
        ldr xzr, [sp]
        movk w2, #0x8000, lsl #16
        movk x2, #0x55aa, lsl #48
        movk x2, #0x7711, lsl #32
        str x2, [sp, #8]
        ldr x3, [sp]
        str wzr, [sp, #4]
        ldr x4, [sp]
        add wsp, wsp, #16
        subs xzr, sp, #1, lsl #12
        sub x5, xzr, x3
        orr xzr, x5, x3
        adds wzr, wzr, w2
        csel x6, xzr, x2, mi
        sub sp, sp, #16
    """, b""

    # Overlapping naturally aligned accesses and a load-to-address dependency.
    yield "check-memory", """
        movz x0, #0x1100
        movz x1, #0x3210
        movk x1, #0x7654, lsl #16
        movk x1, #0xba98, lsl #32
        movk x1, #0xfedc, lsl #48
        stur x1, [x0, #-256]
        ldurb w2, [x0, #-249]
        ldurh w3, [x0, #-250]
        ldur w4, [x0, #-252]
        ldur x5, [x0, #-256]
        sturb w4, [x0, #255]
        sturh w2, [x0, #252]
        stur w3, [x0, #248]
        ldur x6, [x0, #248]
        str x5, [x0, #3832]
        ldrh w7, [x0, #3838]
        ldrb w8, [x0, #3839]
        str x0, [x0, #8]
        ldr x9, [x0, #8]
        ldr w10, [x9, #3836]
        str w10, [x9]
        strb w7, [x9, #3]
        strh w8, [x9, #4]
        ldr x11, [x9]
    """, b""

    yield "check-shifts", """
        movn x0, #0x1342, lsl #16
        movz w1, #0x9876, lsl #16
        movk w1, #0x8123
        ubfm x2, x0, #60, #31
        sbfm x3, x0, #44, #12
        ubfm w4, w1, #9, #14
        sbfm w5, w1, #8, #15
        asr x6, x0, #63
        lsl x7, x0, #63
        lsr w8, w1, #31
        bics x9, x0, x1, ror #9
        bic w10, w1, w0, asr #31
        eon x11, x0, x9, lsl #4
        orn w12, w0, w1, ror #16
        eor x13, x6, x11, lsr #15
        orr w14, w1, w10, lsl #3
        tst x13, x7, ror #1
        csinv w15, w4, w5, ne
        csinc x16, xzr, x6, eq
        csneg x17, x11, x2, mi
        sub x18, xzr, x7, asr #63
        adds w19, w1, w1, lsr #1
        subs x20, x7, x18
    """, b""

    # BL saves both a return address and a callable address. Skipped stores
    # are observable if branch recovery fails to squash a younger operation.
    yield "check-control", """
        movz x0, #0x1000
        movz x1, #1
        bl outer
        str x1, [x0]
        b returned
    outer:
        mov x19, x30
        bl capture
    callee:
        add x1, x1, #4
        ret
    capture:
        mov x20, x30
        blr x20
        add x1, x1, #8
        br x19
        str xzr, [x0]
    returned:
        ldr x2, [x0]
        movz x3, #1, lsl #48
        cbz w3, upper
        str xzr, [x0]
    upper:
        tbnz x3, #48, lower
        str xzr, [x0]
    lower:
        tbz w2, #1, test
        str xzr, [x0]
    test:
        cbnz xzr, skipped
        tbnz w2, #1, skipped
        tbz x3, #48, skipped
        add x2, x2, #1
    skipped:
        nop
        ldr x4, [x0]
    """, b""

    # Each observation stores both the select outcome and the branch path.
    flags = [
        "adds w8, w1, #1", "subs w8, w2, #1", "adds w8, w2, w2",
        "subs w8, wzr, w3", "subs x8, x2, x2", "adds x8, x3, #7",
        "subs x8, x4, #1", "adds x8, x4, x4",
    ]
    source = ["movz x0, #0x1000", "movn w1, #0", "movz w2, #0x8000, lsl #16",
              "movz w3, #1", "movz x4, #0x8000, lsl #48"]
    for k, op in enumerate(flags):
        source.append(op)
        for j, cond in enumerate(CONDITIONS):
            offset = 16 * k + j
            source.extend([f"csinc w9, wzr, wzr, {cond}", f"b.{cond} keep{offset}",
                           "add w9, w9, #4", f"keep{offset}: strb w9, [x0, #{offset}]"])
    yield "check-flags", "\n".join(source), b""

    # Preserve NZCV and exercise dependent arithmetic in both widths. All
    # four divide-by-zero destinations start nonzero to catch dropped writes.
    math = """
        movz x0, #0x1000
        movz x1, #7
        movz x2, #3
        movz x3, #2
        movn x4, #6
        movn x5, #2
        movz x6, #0x8000, lsl #48
        movz w7, #0x8000, lsl #16
        movn x8, #0
        cmp x4, x1
        madd x9, x1, x2, x3
        msub x10, x9, x2, x3
        mul x11, x10, x4
        udiv x12, x11, x1
        sdiv x13, x10, x1
        madd w14, w1, w2, w3
        msub w15, w14, w2, w3
        mul w16, w15, w4
        udiv w17, w16, w1
        sdiv w18, w15, w1
        sdiv x19, x1, x5
        sdiv w20, w4, w5
        sdiv x21, x6, x8
        sdiv w22, w7, w8
        udiv x23, x8, x1
        udiv w24, w8, w1
        movn x25, #0
        movn x26, #0
        movn x27, #0
        movn x28, #0
        udiv x25, x1, xzr
        sdiv x26, x4, xzr
        udiv w27, w1, wzr
        sdiv w28, w4, wzr
        madd x29, xzr, x8, x1
        msub w30, w1, wzr, w2
        mul xzr, x8, x1
        madd wzr, w1, w2, w3
        udiv xzr, x11, x4
        sdiv wzr, w7, w1
    """
    # Snapshot full registers so incorrect sign extension after W writes
    # remains visible in the final data page.
    math += "\n".join(f"str x{i}, [x0, #{8*(i-9)}]" for i in range(9, 31))
    yield "check-math", math, b""


def _random(seed):
    """Keep addresses fixed to safe regions and checkpoint the working set."""
    rng = random.Random(seed)
    source = ["movz x26, #0x1100", "movz x27, #0x1000", "movz x28, #0x1800"]
    source += [f"ldr x{i}, [x27, #{8*i}]" for i in range(16)]
    last = 0
    for block in range(8):
        for i in range(16):
            bits = rng.choice((32, 64))
            p = "x" if bits == 64 else "w"
            dest = rng.randrange(16)
            d = f"{p}{dest}"
            a = f"{p}{last if rng.randrange(2) else rng.randrange(16)}"
            b = f"{p}{rng.randrange(16)}"
            shift = rng.randrange(bits)
            op = rng.randrange(8)
            if op == 0:
                ins = rng.choice(("add", "adds", "sub", "subs"))
                line = f"{ins} {d}, {a}, #{rng.randrange(4096)}"
            elif op in (1, 2):
                arith = ("add", "adds", "sub", "subs")
                logic = ("and", "ands", "bic", "bics", "orr", "orn", "eor", "eon")
                ins = rng.choice(arith if op == 1 else logic)
                kind = rng.choice(("lsl", "lsr", "asr", "ror")[:op + 2])
                line = f"{ins} {d}, {a}, {b}, {kind} #{shift}"
            elif op == 3:
                ins = rng.choice(("sbfm", "ubfm"))
                line = f"{ins} {d}, {a}, #{shift}, #{rng.randrange(bits)}"
            elif op == 4:
                ins = rng.choice(("movn", "movz", "movk"))
                line = f"{ins} {d}, #{rng.randrange(65536)}, lsl #{shift // 16 * 16}"
            elif op == 5:
                ins = rng.choice(("csel", "csinc", "csinv", "csneg"))
                line = f"{ins} {d}, {a}, {b}, {rng.choice(CONDITIONS)}"
            elif op == 6:
                size = rng.choice((1, 2, 4, 8))
                suffix = {1: "b", 2: "h", 4: "", 8: ""}[size]
                ins = rng.choice(("ldur", "stur")) + suffix
                reg = ("x" if size == 8 else "w") + str(dest)
                offset = rng.randrange(-256 // size, 256 // size) * size
                line = f"{ins} {reg}, [x26, #{offset}]"
            else:
                label = f"skip{block}_{i}"
                line = f"tbz {a}, #{shift}, {label}\nadd {d}, {a}, {b}\n{label}:"
            source.append(line)
            last = dest
        source += [f"str x{j}, [x28, #{128*block + 8*j}]" for j in range(16)]
    return f"check-random-{seed}", "\n".join(source), rng.randbytes(512)


PAIRS = ("f32-add", "f32-axpy", "f64-mul", "i32-xor-add")


def _paired():
    """Both versions process sixteen 16-byte blocks with equal loop overhead."""
    rng = random.Random(401)
    for name in PAIRS:
        doubles = name == "f64-mul"
        integer = name == "i32-xor-add"
        fmt, count = ("d", 64) if doubles else ("f", 128)
        if integer:
            data = rng.randbytes(512) + struct.pack("<4I", *([0x73FE1223] * 4))
        else:
            data = struct.pack(f"<{count}{fmt}", *(rng.uniform(-8, 8) for _ in range(count)))
            if name == "f32-axpy":
                data += struct.pack("<4f", *([1.1] * 4))

        for vector in (False, True):
            width = 16 if vector else 8 if doubles else 4
            prefix = "q" if vector else "w" if integer else "d" if doubles else "s"
            lanes = range(16 // width)
            source = ["movz x0, #0x1000", "movz x1, #0x1100", "movz x2, #0x1300",
                      "movz w3, #16"]
            if len(data) > 512:
                source.append(f"ldr {prefix}20, [x0, #512]")
            source.append("loop:")
            for i in lanes:
                source.extend([f"ldr {prefix}{8+i}, [x0, #{i*width}]",
                               f"ldr {prefix}{12+i}, [x1, #{i*width}]"])
            for i in lanes:
                if vector:
                    a, b = ("v8.2d", "v12.2d") if doubles else ("v8.4s", "v12.4s")
                else:
                    a, b = f"{prefix}{8+i}", f"{prefix}{12+i}"
                if integer:
                    source.append("eor v8.16b, v8.16b, v20.16b" if vector
                                  else f"eor {a}, {a}, w20")
                    source.append(f"add {a}, {a}, {b}")
                elif doubles:
                    source.append(f"fmul {a}, {a}, {b}")
                else:
                    if name == "f32-axpy":
                        scale = "v20.4s" if vector else "s20"
                        source.append(f"fmul {a}, {a}, {scale}")
                    source.append(f"fadd {a}, {a}, {b}")
            source.extend(f"str {prefix}{8+i}, [x2, #{i*width}]" for i in lanes)
            source += ["add x0, x0, #16", "add x1, x1, #16", "add x2, x2, #16",
                       "subs w3, w3, #1", "b.ne loop"]
            yield name + ("-simd" if vector else "-scalar"), "\n".join(source), data


def check_output(name, data, memory):
    """Check paired kernels against Python arithmetic, including untouched bytes."""
    base, _, mode = name.rpartition("-")
    if mode not in ("scalar", "simd") or base not in PAIRS:
        return
    fmt = {"f32-add": "f", "f32-axpy": "f", "f64-mul": "d", "i32-xor-add": "I"}[base]
    n = 256 // struct.calcsize("<" + fmt)
    x = struct.unpack_from(f"<{n}{fmt}", data)
    y = struct.unpack_from(f"<{n}{fmt}", data, 256)
    if base == "f32-add":
        out = [a + b for a, b in zip(x, y)]
    elif base == "f32-axpy":
        scale, = struct.unpack_from("<f", data, 512)
        # Round the product first, as FMUL followed by FADD is non-fused.
        out = [struct.unpack("<f", struct.pack("<f", a * scale))[0] + b for a, b in zip(x, y)]
    elif base == "f64-mul":
        out = [a * b for a, b in zip(x, y)]
    else:
        mask, = struct.unpack_from("<I", data, 512)
        out = [((a ^ mask) + b) & 0xFFFFFFFF for a, b in zip(x, y)]
    expected = bytearray(data.ljust(4096, b"\0"))
    struct.pack_into(f"<{n}{fmt}", expected, 768, *out)
    if memory != expected:
        raise AssertionError(f"{name} data page differs from the arithmetic reference")


def _vector_directed():
    # S/D writes must clear the upper bits. Inserting D[1] must retain D[0].
    # The last aligned Q on the page overlaps the two smaller accesses.
    yield "check-simd-io", """
        movz x0, #0x1000
        add sp, x0, #32
        ldr q31, [x0]
        str q31, [x0, #4080]
        ldr d1, [x0, #4088]
        ldr s2, [x0, #4092]
        fmov x3, d1
        fmov w4, s2
        fmov v31.d[1], x4
        fmov x5, v31.d[1]
        str q31, [sp]
        ldr q6, [sp]
        fmov s6, w3
        fmov d7, x3
        fmov s8, s6
        fmov d9, d7
        fmov xzr, d9
        fmov s10, wzr
        str s6, [x0, #4092]
        str d7, [x0, #4080]
        ldr q11, [x0, #4080]
        ldr q12, [sp]
        ldr s12, [x0]
        ldr q13, [sp]
        ldr d13, [x0]
    """, bytes.fromhex("0123456789abcdeffedcba9876543210")

    # Widening carries must not cross lane boundaries. Masked bit operations
    # also depend on the previous contents of the destination.
    yield "check-simd-int", """
        movz x0, #0x1000
        ldr q0, [x0]
        ldr q1, [x0, #16]
        ldr x2, [x0, #8]
        dup v2.16b, w2
        dup v3.8h, w2
        dup v4.4s, w2
        dup v5.2d, x2
        add v6.16b, v0.16b, v1.16b
        add v7.8h, v0.8h, v1.8h
        add v8.4s, v0.4s, v1.4s
        add v9.2d, v0.2d, v1.2d
        sub v10.16b, v1.16b, v0.16b
        sub v11.8h, v1.8h, v0.8h
        sub v12.4s, v1.4s, v0.4s
        sub v13.2d, v1.2d, v0.2d
        umov w3, v10.b[15]
        umov w4, v11.h[7]
        umov w5, v12.s[3]
        umov x6, v13.d[1]
        umov w7, v13.b[0]
        and v14.16b, v0.16b, v4.16b
        orr v15.16b, v1.16b, v2.16b
        eor v16.16b, v15.16b, v5.16b
        bic v17.16b, v0.16b, v3.16b
        orn v18.16b, v1.16b, v3.16b
        bsl v14.16b, v1.16b, v16.16b
        bit v15.16b, v17.16b, v14.16b
        bif v16.16b, v18.16b, v15.16b
        dup v31.16b, wzr
        umov xzr, v15.d[0]
    """, struct.pack("<4Q", 0xffffffffffffffff, 0x81feca777fffc800,
                      0x0102030405060708, 0x1f40ff999a22ee11)


def _fp_edges(bits):
    """Exact IEEE bit patterns, with no host conversion of signaling NaNs."""
    frac = 23 if bits == 32 else 52
    bias = 127 if bits == 32 else 1023
    sign = 1 << (bits - 1)
    tiny = 1 << frac
    one = bias << frac
    half = one - tiny
    half_ulp = (bias - frac - 1) << frac
    inf = (2 * bias + 1) << frac
    largest = inf - 1
    qnan = inf | (1 << (frac - 1)) | 29
    snan = inf | 7
    cases = [
        (0, sign), (sign, sign), (one, sign | one), (one, one),
        (one, half_ulp), (one + 1, half_ulp), (one - 1, one), (one, 1),
        (1, half), (tiny, half), (tiny, one - 1), (sign | 1, half),
        (inf, 0), (inf, sign | inf), (qnan, one), (one, snan),
        (largest, largest), (largest, sign | largest), (1, 1), (tiny, tiny - 1),
        (snan, one), (sign | qnan, sign), (inf, inf), (sign, one),
    ]
    lanes = 128 // bits
    kind = "s" if bits == 32 else "d"
    source = ["movz x0, #0x1000", "movz x1, #0x1400", "movz x2, #0x1c00",
              "movz x3, #2", "msr fpsr, x3", "mrs x4, fpsr"]
    data = bytearray()
    index = 0
    for start in range(0, len(cases), lanes):
        for j, values in enumerate(zip(*cases[start:start + lanes])):
            source.append(f"ldr q{j}, [x0, #{len(data)}]")
            data.extend(b"".join(v.to_bytes(bits // 8, "little") for v in values))
        for form in (kind + "{}", "v{}." + str(lanes) + kind):
            operands = ", ".join(form.format(i) for i in (2, 0, 1))
            for op in ("fadd", "fsub", "fmul"):
                # Preserve both the full output and the exceptions per operation.
                source += ["msr fpsr, xzr", f"{op} {operands}", "mrs x5, fpsr",
                           f"str q2, [x1, #{16*index}]", f"str w5, [x2, #{4*index}]"]
                index += 1
    return f"check-fp{bits}", "\n".join(source), bytes(data)


def _vector_random(seed):
    """Mix fresh operands and dependencies, saving every result to memory."""
    rng = random.Random(410 + seed)
    source = ["movz x0, #0x1000", "movz x1, #0x1800"]
    source += [f"ldr q{i}, [x0, #{16*i}]" for i in range(32)]
    last = 0
    for i in range(128):
        dest = rng.randrange(32)
        a = last if rng.randrange(2) else rng.randrange(32)
        b = rng.randrange(32)
        family = rng.randrange(4)
        if family == 0:
            op = rng.choice(("add", "sub"))
            form = rng.choice(("v{}.16b", "v{}.8h", "v{}.4s", "v{}.2d"))
        elif family == 1:
            op = rng.choice(("and", "orr", "eor", "bic", "orn", "bsl", "bit", "bif"))
            form = "v{}.16b"
        else:
            op = rng.choice(("fadd", "fsub", "fmul"))
            form = rng.choice(("s{}", "d{}", "v{}.4s", "v{}.2d"))
        args = ", ".join(form.format(reg) for reg in (dest, a, b))
        source.extend([f"{op} {args}", f"str q{dest}, [x1, #{16*i}]"])
        last = dest
    return f"check-simd-random-{seed}", "\n".join(source), rng.randbytes(512)


def programs():
    """Yield (name, is_benchmark, little-endian code, little-endian data)."""
    assembler = Ks(KS_ARCH_ARM64, KS_MODE_LITTLE_ENDIAN)
    for benchmark, cases in ((True, _kernels()), (True, _paired()), (False, _directed()),
                             (False, (_random(i) for i in range(8))),
                             (False, _vector_directed()),
                             (False, (_fp_edges(bits) for bits in (32, 64))),
                             (False, (_vector_random(i) for i in range(8)))):
        for name, source, data in cases:
            code, _ = assembler.asm(source + "\nhlt #0", addr=0, as_bytes=True)
            if not 0 < len(code) <= 4096 or len(data) > 4096:
                raise ValueError(f"{name} exceeds memory limits")
            yield name, benchmark, code, data
