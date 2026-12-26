"""Exhaustive RV32 integer C test. Run with Python 3, iverilog and vvp on PATH."""
from pathlib import Path
import subprocess
import tempfile

NOP = 0x13


def scatter(n, positions):
    """Pack immediate bits from least to most significant into the C encoding."""
    return sum(((n >> bit) & 1) << pos for bit, pos in enumerate(positions))


def i_type(rd, rs, imm, f3=0, op=0x13):
    return (imm & 4095) << 20 | rs << 15 | f3 << 12 | rd << 7 | op


def store(rs, src, offset):
    return ((offset >> 5) << 25 | src << 20 | rs << 15 | 0x2023 |
            (offset & 31) << 7)


def jal(rd, offset):
    return (((offset >> 20) & 1) << 31 | (offset & 0x7fe) << 20 |
            (offset & 0x800) << 9 | (offset & 0xff000) | rd << 7 | 0x6f)


def branch(rs, ne, offset):
    return (((offset >> 12) & 1) << 31 | (offset & 0x7e0) << 20 |
            rs << 15 | ne << 12 | (offset & 0x1e) << 7 |
            ((offset >> 11) & 1) << 7 | 0x63)


def reference():
    # Work backwards from all legal operands. Every unassigned halfword
    # (including FP, RV64-only, reserved, custom and full-width) maps to zero.
    table = [0] * 65536

    def put(c, insn):
        if not (0 < insn < 2**32 and c & 3 != 3 and not table[c]):
            raise ValueError(f"bad or duplicate encoding {c:04x} -> {insn:08x}")
        table[c] = insn

    for x in range(8):
        r, field = 8 + x, x << 7
        for offset in range(4, 1024, 4):
            n = scatter(offset // 4, (6, 5, 11, 12, 7, 8, 9, 10))
            put(n | x << 2, i_type(r, 2, offset))  # ADDI4SPN
        for y in range(8):
            pair = field | y << 2
            for offset in range(0, 128, 4):
                n = scatter(offset // 4, (6, 10, 11, 12, 5))
                put(0x4000 | pair | n, i_type(8 + y, r, offset, 2, 3))  # LW
                put(0xc000 | pair | n, store(r, 8 + y, offset))  # SW
            for k, op in enumerate((0x40000033, 0x4033, 0x6033, 0x7033)):
                put(0x8c01 | pair | k << 5, op | (8 + y) << 20 | r << 15 | r << 7)
        for sh in range(32):
            for mode in (0, 1):  # SRLI and SRAI
                put(0x8001 | mode << 10 | field | sh << 2,
                    i_type(r, r, sh + 1024 * mode, 5) if sh else NOP)
        for imm in range(-32, 32):
            n = scatter(imm, (2, 3, 4, 5, 6, 12))
            put(0x8801 | field | n, i_type(r, r, imm, 7))  # ANDI
        for offset in range(-256, 256, 2):
            n = scatter(offset // 2, (3, 4, 10, 11, 2, 5, 6, 12))
            put(0xc001 | field | n, branch(r, 0, offset))  # BEQZ
            put(0xe001 | field | n, branch(r, 1, offset))  # BNEZ

    for offset in range(-2048, 2048, 2):
        n = scatter(offset // 2, (3, 4, 5, 11, 2, 7, 6, 9, 10, 8, 12))
        put(0x2001 | n, jal(1, offset))
        put(0xa001 | n, jal(0, offset))

    for r in range(32):
        field = r << 7
        for imm in range(-32, 32):
            n = scatter(imm, (2, 3, 4, 5, 6, 12))
            put(0x0001 | field | n, i_type(r, r, imm) if r and imm else NOP)
            put(0x4001 | field | n, i_type(r, 0, imm) if r else NOP)
            if imm and r == 2:  # ADDI16SP
                sp = scatter(imm, (6, 2, 5, 3, 4, 12))
                put(0x6101 | sp, i_type(2, 2, 16 * imm))
            elif imm:  # LUI
                put(0x6001 | field | n, (imm & 0xfffff) << 12 | field | 0x37 if r else NOP)
        for sh in range(32):
            put(0x0002 | field | sh << 2, i_type(r, r, sh, 1) if r and sh else NOP)
        for offset in range(0, 256, 4):
            if r:
                n = scatter(offset // 4, (4, 5, 6, 12, 2, 3))
                put(0x4002 | field | n, i_type(r, 2, offset, 2, 3))
            n = scatter(offset // 4, (9, 10, 11, 12, 7, 8))
            put(0xc002 | r << 2 | n, store(2, r, offset))
        if r:
            put(0x8002 | field, i_type(0, r, 0, 0, 0x67))  # JR
            put(0x9002 | field, i_type(1, r, 0, 0, 0x67))  # JALR
        for src in range(1, 32):
            pair = field | src << 2
            mv = src << 20 | field | 0x33
            put(0x8002 | pair, mv if r else NOP)
            put(0x9002 | pair, mv | r << 15 if r else NOP)
    put(0x9002, 0x00100073)  # EBREAK
    return table


TB = """
module tb;
    reg [15:0] c;
    wire [31:0] insn;
    integer n;
    m6_rvc dut(.c(c), .insn(insn));
    initial begin
        for (n = 0; n < 65536; n = n + 1) begin
            c = n[15:0];
            #1;
            $display("%08h", insn);
        end
    end
endmodule
"""


def main():
    expected = reference()
    rtl = Path(__file__).resolve().with_name("m6_rvc.v")
    with tempfile.TemporaryDirectory() as work:
        Path(work, "tb.v").write_text(TB, encoding="ascii")
        subprocess.run(["iverilog", "-g2005", "-Wall", "-s", "tb", "-o",
                        "sim", str(rtl), "tb.v"], cwd=work, check=True)
        got = subprocess.run(["vvp", "sim"], cwd=work, check=True,
                             stdout=subprocess.PIPE, text=True).stdout.splitlines()

    if len(got) != len(expected):
        raise RuntimeError(f"expected {len(expected)} samples, got {len(got)}")
    for c, (want, actual) in enumerate(zip(expected, got)):
        if actual.lower() != f"{want:08x}":
            raise AssertionError(f"{c:04x}: expected {want:08x}, got {actual}")
    counts = [sum(bool(i) for i in expected[q::4]) for q in range(4)]
    hints = expected.count(NOP) - 1  # exclude C.NOP itself
    if counts != [6136, 15584, 7103, 0] or hints != 362:
        raise AssertionError(f"unexpected coverage {counts}, hints {hints}")
    print(f"PASS m6_rvc: {len(got)} halfwords, {sum(counts)} legal including "
          f"{hints} hints, {49152 - sum(counts)} unsupported compressed, "
          "16384 non-compressed sentinels")


if __name__ == "__main__":
    main()
