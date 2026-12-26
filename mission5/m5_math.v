`timescale 1ns/1ps
`default_nettype none
// RV32M. The reference microarchitecture uses combinational division.
// These operators require a timing and area review on a physical target.
module m5_math(
    input wire [2:0] fn,
    input wire [31:0] a,b,
    output reg [31:0] result
);
    wire signed [32:0] left = {a[31] && fn != 3,a};
    wire signed [32:0] right = {b[31] && fn == 1,b};
    wire signed [65:0] product = left * right;
    wire na = !fn[0] && a[31], nb = !fn[0] && b[31];
    wire [31:0] x = na ? -a : a;
    wire [31:0] y = nb ? -b : b;
    wire [31:0] quotient = x / (y == 0 ? 32'd1 : y);
    wire [31:0] remainder = x % (y == 0 ? 32'd1 : y);
    always @* begin
        case (fn)
            0: result = product[31:0];
            1,2,3: result = product[63:32];
            4,5: result = b == 0 ? 32'hffffffff : (na != nb ? -quotient : quotient);
            default: result = b == 0 ? a : (na ? -remainder : remainder);
        endcase
    end
endmodule

module m5_amo(
    input wire clk, reset, clear, commit,
    input wire [31:0] insn, addr, data, old,
    output wire legal, writing,
    output reg [31:0] next,
    output wire [31:0] result
);
    reg reserved;
    reg [29:0] word;
    wire [4:0] op = insn[31:27];
    wire lr = op == 2, sc = op == 3;
    wire reserved_word = reserved && word == addr[31:2];
    reg known;
    always @* begin
        known = 1;
        case (op)
            5'h00: next = old + data;
            5'h01, 5'h03: next = data;
            5'h02: begin next = old; known = insn[24:20] == 0; end
            5'h04: next = old ^ data;
            5'h08: next = old | data;
            5'h0c: next = old & data;
            5'h10: next = $signed(old) < $signed(data) ? old : data;
            5'h14: next = $signed(old) > $signed(data) ? old : data;
            5'h18: next = old < data ? old : data;
            5'h1c: next = old > data ? old : data;
            default: begin next = 0; known = 0; end
        endcase
    end
    assign legal = insn[6:0] == 7'h2f && insn[14:12] == 2 && known;
    assign writing = !lr && (!sc || reserved_word);
    assign result = sc ? {31'b0,!reserved_word} : old;
    always @(posedge clk) begin
        if (reset || clear) reserved <= 0;
        else if (commit && legal) begin
            reserved <= lr;
            word <= addr[31:2];
        end
    end
endmodule
`default_nettype wire
