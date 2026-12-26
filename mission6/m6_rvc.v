// RV32 integer compressed subset (C without F/D), combinational.
// This input is one halfword. The caller handles full-width instructions,
// PC advance and link addresses (PC + 2 even for C.JAL and C.JALR).
// Zero is the illegal sentinel, including reserved and custom encodings.
module m6_rvc(
    input  wire [15:0] c,
    output reg  [31:0] insn
);
    localparam [31:0] NOP = 32'h00000013;
    localparam [4:0] SP = 5'd2, ZR = 5'd0;
    wire [4:0] rd = c[11:7];
    wire [4:0] rs2 = c[6:2];
    wire [4:0] rp = {2'b01, c[9:7]};
    wire [4:0] rq = {2'b01, c[4:2]};

    // Byte offsets, sign-extended where the format calls for it.
    wire [11:0] ci = {{7{c[12]}}, c[6:2]};
    wire [11:0] spn = {2'b0, c[10:7], c[12:11], c[5], c[6], 2'b0};
    wire [11:0] sp16 = {{3{c[12]}}, c[4:3], c[5], c[2], c[6], 4'b0};
    wire [11:0] word = {5'b0, c[5], c[12:10], c[6], 2'b0};
    wire [11:0] lwsp = {4'b0, c[3:2], c[12], c[6:4], 2'b0};
    wire [11:0] swsp = {4'b0, c[8:7], c[12:9], 2'b0};
    wire [12:0] cb = {{5{c[12]}}, c[6:5], c[2], c[11:10], c[4:3], 1'b0};
    wire [20:0] cj = {{10{c[12]}}, c[8], c[10:9], c[6], c[7], c[2],
                      c[11], c[5:3], 1'b0};

    always @* begin
        insn = 32'b0;
        case ({c[1:0], c[15:13]})
            5'b00_000: // ADDI4SPN
                if (spn != 0) insn = {spn, SP, 3'b000, rq, 7'h13};
            5'b00_010: insn = {word, rp, 3'b010, rq, 7'h03}; // LW
            5'b00_110: insn = {word[11:5], rq, rp, 3'b010, word[4:0], 7'h23}; // SW

            5'b01_000: // ADDI, NOP and hints
                insn = (rd == ZR || ci == 0) ? NOP : {ci, rd, 3'b000, rd, 7'h13};
            5'b01_001, 5'b01_101: // JAL and J
                insn = {cj[20], cj[10:1], cj[11], cj[19:12], 4'b0, ~c[15], 7'h6f};
            5'b01_010: // LI
                insn = rd == ZR ? NOP : {ci, ZR, 3'b000, rd, 7'h13};
            5'b01_011: // ADDI16SP or LUI. A zero immediate is always reserved.
                if (ci != 0) begin
                    if (rd == SP) insn = {sp16, SP, 3'b000, SP, 7'h13};
                    else if (rd == ZR) insn = NOP;
                    else insn = {{15{c[12]}}, c[6:2], rd, 7'h37};
                end
            5'b01_100:
                case (c[11:10])
                    2'b00, 2'b01: // SRLI, SRAI. shamt[5] is custom on RV32.
                        if (!c[12])
                            insn = rs2 == ZR ? NOP :
                                {1'b0, c[10], 5'b0, rs2, rp, 3'b101, rp, 7'h13};
                    2'b10: insn = {ci, rp, 3'b111, rp, 7'h13}; // ANDI
                    2'b11:
                        if (!c[12])
                            case (c[6:5])
                                2'b00: insn = {7'h20, rq, rp, 3'b000, rp, 7'h33}; // SUB
                                2'b01: insn = {7'h00, rq, rp, 3'b100, rp, 7'h33}; // XOR
                                2'b10: insn = {7'h00, rq, rp, 3'b110, rp, 7'h33}; // OR
                                2'b11: insn = {7'h00, rq, rp, 3'b111, rp, 7'h33}; // AND
                            endcase
                endcase
            5'b01_110, 5'b01_111: // BEQZ and BNEZ
                insn = {cb[12], cb[10:5], ZR, rp, 2'b00, c[13], cb[4:1], cb[11], 7'h63};

            5'b10_000: // SLLI
                if (!c[12]) insn = (rd == ZR || rs2 == ZR) ? NOP :
                                         {7'b0, rs2, rd, 3'b001, rd, 7'h13};
            5'b10_010: // LWSP
                if (rd != ZR) insn = {lwsp, SP, 3'b010, rd, 7'h03};
            5'b10_100:
                if (rs2 == ZR) begin
                    if (rd != ZR) // JR or JALR
                        insn = {12'b0, rd, 3'b000, 4'b0, c[12], 7'h67};
                    else if (c[12]) insn = 32'h00100073; // EBREAK
                end else begin // MV or ADD (includes non-temporal hints)
                    insn = rd == ZR ? NOP :
                           {7'b0, rs2, c[12] ? rd : ZR, 3'b000, rd, 7'h33};
                end
            5'b10_110: insn = {swsp[11:5], rs2, SP, 3'b010, swsp[4:0], 7'h23}; // SWSP
            default: insn = 32'b0;
        endcase
    end
endmodule
