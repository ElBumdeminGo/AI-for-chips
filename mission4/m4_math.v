`timescale 1ns/1ps
`default_nettype none

// Single outstanding A64 integer math request. Supply zero for XZR/WZR.
// Hold valid through the edge that consumes ready. For a request sampled
// at edge N, ready rises after N+32 (W) or N+64 (X). The following edge
// retires that request. A synchronous reset or withdrawn valid cancels it.
module m4_math (
    input  wire        clk, reset, valid,
    input  wire [31:0] insn,
    input  wire [63:0] a, b, acc,
    output wire        supported, ready,
    output wire [63:0] result
);
    // Bit 15 chooses MADD/MSUB. Bit 10 chooses UDIV/SDIV. Exclude
    // widening multiplies, multiply-high, and the variable shift family.
    wire multiply = (insn & 32'h7fe00000) == 32'h1b000000;
    wire division = (insn & 32'h7fe0f800) == 32'h1ac00800;
    assign supported = multiply || division;

    wire [63:0] mask = insn[31] ? 64'hffffffffffffffff : 64'hffffffff;
    wire signed_div = division && insn[10];
    wire neg_a = signed_div && (insn[31] ? a[63] : a[31]);
    wire neg_b = signed_div && (insn[31] ? b[63] : b[31]);
    wire [63:0] dividend = (neg_a ? -a : a) & mask;
    wire [63:0] divisor = (neg_b ? -b : b) & mask;

    reg [6:0] remaining;
    reg done, divide, wide, negate, div_zero;
    reg [63:0] factor, stream, partial;
    assign ready = valid && done;

    // One adder serves both the shift-add product and a restoring divide.
    // In division, partial contains a dividend prefix remainder. Before
    // the final step at most 63 bits have been processed, so the next
    // shifted remainder fits in 64 bits. Carry out means no borrow.
    wire [63:0] shifted = {partial[62:0], stream[63]};
    wire [63:0] lhs = divide ? shifted : partial;
    wire [63:0] rhs = divide ? ~factor : factor;
    wire [64:0] step = {1'b0, lhs} + {1'b0, rhs} + {64'b0, divide};

    // Truncating the signed quotient implements MIN / -1 as MIN. A64
    // division by zero returns zero. All W writes clear bits 63 through 32.
    wire [63:0] quotient = div_zero ? 64'b0 : (negate ? -stream : stream);
    wire [63:0] value = divide ? quotient : partial;
    assign result = ready ? (wide ? value : {32'b0, value[31:0]}) : 64'b0;

    always @(posedge clk) begin
        if (reset || !valid || done) begin
            remaining <= 7'b0;
            done <= 1'b0;
        end else if (remaining != 0) begin
            remaining <= remaining - 7'd1;
            done <= remaining == 1;
            if (divide) begin
                partial <= step[64] ? step[63:0] : shifted;
                stream <= {stream[62:0], step[64]};
            end else begin
                if (stream[0])
                    partial <= step[63:0];
                factor <= factor << 1;
                stream <= stream >> 1;
            end
        end else if (supported) begin
            remaining <= insn[31] ? 7'd64 : 7'd32;
            wide <= insn[31];
            divide <= division;
            negate <= neg_a ^ neg_b;
            div_zero <= divisor == 0;
            if (division) begin
                // Left-justify the dividend. Quotient bits replace the
                // consumed bits from the right, one per iteration.
                factor <= divisor;
                stream <= insn[31] ? dividend : {dividend[31:0], 32'b0};
                partial <= 64'b0;
            end else begin
                // Low products are identical for signed and unsigned
                // inputs. Negating the multiplicand implements MSUB.
                factor <= insn[15] ? -a : a;
                stream <= b;
                partial <= acc;
            end
        end
    end
endmodule

`default_nettype wire
