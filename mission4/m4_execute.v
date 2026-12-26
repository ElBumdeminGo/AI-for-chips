`timescale 1ns/1ps
`default_nettype none

// Combinational A64 integer lane. Only insn determines register indices and
// dependency signals. A register file may bypass a, b, c and nzcv without
// feeding data back into the issue decision. Physical register 31 holds SP.
// Reference for instruction semantics: Arm DDI 0602, A64 Base Instructions.
module m4_execute (
    input  wire [31:0] insn,
    input  wire [63:0] pc, a, b, c,
    input  wire [3:0]  nzcv,
    output wire [4:0]  ra, rb, rc, rd,
    output wire        use_a, use_b, use_c, we, flags_read, flags_write,
    output wire [63:0] result,
    output wire [3:0]  flags_out,
    output wire        branch, taken,
    output reg  [63:0] target,
    output wire        memory, store,
    output wire [1:0]  size,
    output wire [63:0] address, store_value,
    output wire        illegal, halt
);
    wire wide = insn[31];
    wire [1:0] op = insn[30:29];
    wire [1:0] sh = insn[23:22];
    wire [5:0] amount = insn[15:10];
    wire [5:0] immr = insn[21:16];
    wire [5:0] imms = insn[15:10];
    wire shift_ok = wide || !amount[5];

    // Include reserved-field checks in the decode, so an unsupported
    // encoding cannot cause an ALU write, a redirect or a memory access.
    wire add_imm = insn[28:23] == 6'b100010;
    wire add_reg = insn[28:24] == 5'b01011 && !insn[21] && sh != 3 && shift_ok;
    wire arithmetic = add_imm || add_reg;
    wire logical = insn[28:24] == 5'b01010 && shift_ok;
    wire move = insn[28:23] == 6'b100101 && op != 1 && (wide || !insn[22]);
    wire field_op = insn[28:23] == 6'b100110 && !insn[29] &&
                    insn[22] == wide && (wide || (!immr[5] && !imms[5]));
    wire select_op = (insn & 32'h3fe00800) == 32'h1a800000;

    wire direct = insn[30:26] == 5'b00101;
    wire bcond = (insn & 32'hff000010) == 32'h54000000;
    wire compare_jump = insn[30:25] == 6'b011010;
    wire bit_jump = insn[30:25] == 6'b011011;
    wire [31:0] reg_jump_op = insn & 32'hfffffc1f;
    wire blr = reg_jump_op == 32'hd63f0000;
    wire indirect = blr || reg_jump_op == 32'hd61f0000 || reg_jump_op == 32'hd65f0000;
    wire link = (direct && insn[31]) || blr;
    assign branch = direct || bcond || compare_jump || bit_jump || indirect;

    // Integer loads and stores only. Bit 23 excludes sign-extending loads
    // and PRFM. The unscaled form excludes pre-index, post-index and LDTR.
    wire scaled = insn[29:23] == 7'b1110010;
    wire unscaled = insn[29:23] == 7'b1110000 && !insn[21] && insn[11:10] == 0;
    assign memory = scaled || unscaled;
    assign store = memory && !insn[22];
    assign size = memory ? insn[31:30] : 2'b0;
    wire nop = insn == 32'hd503201f;
    assign halt = insn == 32'hd4400000;
    wire alu = arithmetic || logical || move || field_op || select_op;
    assign illegal = !(alu || branch || memory || nop || halt);

    assign ra = insn[9:5];
    assign rb = insn[20:16];
    assign rc = insn[4:0];
    assign rd = link ? 5'd30 : rc;
    wire sp_read = add_imm || memory;
    wire sp_write = add_imm && !insn[29];
    assign use_a = sp_read || ((add_reg || logical || field_op || select_op || indirect)
                              && ra != 31);
    assign use_b = (add_reg || logical || select_op) && rb != 31;
    assign use_c = ((move && op == 3) || compare_jump || bit_jump || store) && rc != 31;
    assign we = (alu || link || (memory && !store)) && (rd != 31 || sp_write);
    assign flags_write = (arithmetic && insn[29]) || (logical && op == 3);
    wire [3:0] cond = bcond ? insn[3:0] : insn[15:12];
    assign flags_read = (bcond || select_op) && cond[3:1] != 3'b111;

    // Zero-register reads ignore physical SP. Truncate W operands before
    // shifts and comparisons, and clear the upper half at writeback.
    wire [63:0] xmask = wide ? 64'hffffffffffffffff : 64'h00000000ffffffff;
    wire [63:0] x = use_a ? a & xmask : 64'b0;
    wire [63:0] y = use_b ? b & xmask : 64'b0;
    wire [63:0] rt = use_c ? c : 64'b0;
    wire [63:0] signed_y = wide ? y : {{32{y[31]}}, y[31:0]};
    wire [63:0] rotated = (y >> amount) | (y << ((wide ? 7'd64 : 7'd32) - amount));
    reg [63:0] shifted;
    always @* begin
        case (sh)
            0: shifted = y << amount;
            1: shifted = y >> amount;
            2: shifted = $signed(signed_y) >>> amount;
            default: shifted = rotated;
        endcase
    end

    // Share one extended adder between ADD and SUB. Complementing just
    // the active width preserves bit 32 as the W carry / no-borrow flag.
    wire [63:0] imm12 = {52'b0, insn[21:10]};
    wire [63:0] add_rhs = add_imm ? (insn[22] ? imm12 << 12 : imm12) : shifted;
    wire [63:0] rhs = (add_rhs ^ {64{insn[30]}}) & xmask;
    wire [64:0] sum = {1'b0, x} + {1'b0, rhs} + {64'b0, insn[30]};
    wire carry = wide ? sum[64] : sum[32];
    wire [63:0] overflow_bits = ~(x ^ rhs) & (x ^ sum[63:0]);
    wire overflow = wide ? overflow_bits[63] : overflow_bits[31];

    wire [63:0] logic_rhs = insn[21] ? ~shifted : shifted;
    wire [63:0] logic_val = op == 1 ? (x | logic_rhs) :
                            op == 2 ? (x ^ logic_rhs) : (x & logic_rhs);
    wire [5:0] halfword = {insn[22:21], 4'b0};
    wire [63:0] literal = {48'b0, insn[20:5]} << halfword;
    wire [63:0] kept = rt & ~(64'hffff << halfword);
    wire [63:0] move_val = op == 0 ? ~literal : op == 3 ? kept | literal : literal;

    // SBFM / UBFM. First extend bit S, then extract from R. For S < R
    // the field starts at bit (width - R) and the low gap is zero-filled.
    wire [63:0] low_mask = 64'hffffffffffffffff >> (6'd63 - imms);
    wire sign_fill = !insn[30] && x[imms];
    wire signed [63:0] field = (x & low_mask) | ({64{sign_fill}} & ~low_mask);
    wire [5:0] left = (wide ? 6'd0 : 6'd32) - immr;
    wire [63:0] extract = field >>> immr;
    wire [63:0] field_val = imms < immr ? field << left : extract;

    // NZCV is ordered from bit 3 (negative) to bit 0 (overflow).
    reg test;
    always @* begin
        case (cond[3:1])
            0: test = nzcv[2];                             // EQ / NE
            1: test = nzcv[1];                             // CS / CC
            2: test = nzcv[3];                             // MI / PL
            3: test = nzcv[0];                             // VS / VC
            4: test = nzcv[1] && !nzcv[2];                 // HI / LS
            5: test = nzcv[3] == nzcv[0];                  // GE / LT
            6: test = !nzcv[2] && (nzcv[3] == nzcv[0]);    // GT / LE
            default: test = 1'b1;
        endcase
    end
    wire pass = test ^ (cond[0] && cond != 4'hf);
    wire [63:0] alternative = (insn[30] ? ~y : y) + {63'b0, insn[10]};
    wire [63:0] selected = pass ? x : alternative;
    wire [63:0] alu_val = arithmetic ? sum[63:0] : logical ? logic_val :
                          move ? move_val : field_op ? field_val : selected;
    assign result = link ? pc + 64'd4 : alu ? (alu_val & xmask) : 64'b0;
    assign flags_out = flags_write ? {wide ? result[63] : result[31], result == 0,
                                      arithmetic && carry, arithmetic && overflow} : 4'b0;

    wire nonzero = |(rt & xmask);
    wire bit_set = rt[{insn[31], insn[23:19]}];
    assign taken = direct || indirect || (bcond && pass) ||
                   (compare_jump && nonzero == insn[24]) ||
                   (bit_jump && bit_set == insn[24]);
    always @* begin
        if (direct)
            target = pc + {{36{insn[25]}}, insn[25:0], 2'b0};
        else if (bcond || compare_jump)
            target = pc + {{43{insn[23]}}, insn[23:5], 2'b0};
        else if (bit_jump)
            target = pc + {{48{insn[18]}}, insn[18:5], 2'b0};
        else if (indirect)
            target = use_a ? a : 64'b0;
        else
            target = 64'b0;
    end

    // The core is responsible for alignment, bounds, latency, and the
    // zero-extended load value that replaces result on memory writeback.
    wire [63:0] displacement = scaled ? imm12 << size : {{55{insn[20]}}, insn[20:12]};
    assign address = memory ? a + displacement : 64'b0;
    wire [63:0] data_mask = size == 0 ? 64'hff : size == 1 ? 64'hffff :
                            size == 2 ? 64'hffffffff : 64'hffffffffffffffff;
    assign store_value = store ? rt & data_mask : 64'b0;
endmodule

`default_nettype wire
