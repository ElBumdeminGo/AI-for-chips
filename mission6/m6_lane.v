`timescale 1ns/1ps
`default_nettype none

// RV32I combinational integer lane. The caller supplies zero for x0 and
// handles traps, FENCE, SYSTEM and extension instructions. Misalignment
// refers only to data. A load's result is available on load_data separately.
module m6_lane (
    input  wire        compact,
    input  wire [31:0] insn, pc, a, b,
    output wire        legal, we,
    output wire [31:0] result,
    output wire        branch, taken,
    output wire [31:0] target,
    output wire        memory, store,
    output wire [31:0] addr,
    output wire [3:0]  mask,
    output wire [31:0] wdata,
    output wire        misaligned,
    input  wire [31:0] rdata,
    output reg  [31:0] load_data
);
    wire [6:0] opcode = insn[6:0];
    wire [2:0] fn = insn[14:12];
    wire [6:0] upper = insn[31:25];
    wire [31:0] imm_i = {{20{insn[31]}}, insn[31:20]};
    wire [31:0] imm_s = {{20{insn[31]}}, insn[31:25], insn[11:7]};
    wire [31:0] imm_b = {{19{insn[31]}}, insn[31], insn[7], insn[30:25],
                         insn[11:8], 1'b0};
    wire [31:0] imm_j = {{11{insn[31]}}, insn[31], insn[19:12], insn[20],
                         insn[30:21], 1'b0};
    wire [31:0] imm_u = {insn[31:12], 12'b0};

    wire lui = opcode == 7'h37;
    wire auipc = opcode == 7'h17;
    wire jal = opcode == 7'h6f;
    wire jalr = opcode == 7'h67 && fn == 0;
    wire cond = opcode == 7'h63 && fn[2:1] != 2'b01;
    wire load = opcode == 7'h03 && (fn <= 2 || fn == 4 || fn == 5);
    assign store = opcode == 7'h23 && fn <= 2;
    assign memory = load || store;
    // The alternate encoding is legal only for SUB, SRA and SRAI.
    wire reg_op = opcode == 7'h33 &&
                  (upper == 0 || (upper == 7'h20 && (fn == 0 || fn == 5)));
    wire imm_op = opcode == 7'h13 &&
                  ((fn != 1 && fn != 5) || upper == 0 || (fn == 5 && upper == 7'h20));
    assign branch = jal || jalr || cond;
    assign legal = lui || auipc || reg_op || imm_op || branch || memory;
    assign we = legal && !store && !cond && insn[11:7] != 0;

    wire [31:0] rhs = imm_op ? imm_i : b;
    wire lt_signed = $signed(a) < $signed(rhs);
    wire lt_unsigned = a < rhs;
    reg [31:0] alu;
    always @* begin
        case (fn)
            0: alu = (reg_op && insn[30]) ? a - rhs : a + rhs;
            1: alu = a << rhs[4:0];
            2: alu = {31'b0, lt_signed};
            3: alu = {31'b0, lt_unsigned};
            4: alu = a ^ rhs;
            5: begin
                if (insn[30]) alu = $signed(a) >>> rhs[4:0];
                else alu = a >> rhs[4:0];
            end
            6: alu = a | rhs;
            default: alu = a & rhs;
        endcase
    end
    assign result = (reg_op || imm_op) ? alu : lui ? imm_u :
                    auipc ? pc + imm_u : (jal || jalr) ? pc + (compact ? 32'd2 : 32'd4) : 32'b0;

    // BEQ, BLT and BLTU use the positive predicate. Odd funct3 reverses it.
    wire predicate = !fn[2] ? a == b : fn[1] ? lt_unsigned : lt_signed;
    assign taken = jal || jalr || (cond && (predicate ^ fn[0]));
    wire [31:0] base_offset = a + (store ? imm_s : imm_i);
    assign target = jalr ? {base_offset[31:1], 1'b0} :
                    (jal || cond) ? pc + (jal ? imm_j : imm_b) : 32'b0;

    // Effective byte address, little-endian byte enables and aligned bus word.
    assign addr = memory ? base_offset : 32'b0;
    wire [4:0] shift = {addr[1:0], 3'b000};
    assign misaligned = memory && (fn[1] ? |addr[1:0] : (fn[0] && addr[0]));
    wire [3:0] lanes = fn == 0 ? 4'b0001 : fn == 1 ? 4'b0011 : 4'b1111;
    assign mask = store && !misaligned ? lanes << addr[1:0] : 4'b0;
    assign wdata = store ? b << shift : 32'b0;
    wire [31:0] word = rdata >> shift;
    always @* begin
        load_data = 0;
        if (load && !misaligned) begin
            case (fn)
                0: load_data = {{24{word[7]}}, word[7:0]};
                1: load_data = {{16{word[15]}}, word[15:0]};
                2: load_data = word;
                4: load_data = {24'b0, word[7:0]};
                default: load_data = {16'b0, word[15:0]};
            endcase
        end
    end
endmodule

`default_nettype wire
