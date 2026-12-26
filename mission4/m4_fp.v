`timescale 1ns/1ps
`default_nettype none

// Fixed-policy binary floating point. E,F = 8,23 or 11,52. Pure combinational
// logic with a full-width product and a shared normalization/rounding path.
// Round to nearest, ties to even. Preserve subnormals. Detect tininess before
// rounding. Return the default positive quiet NaN for all NaN results.
module m4_fp #(parameter E = 8, F = 23) (
    input  wire [E+F:0] a, b,
    input  wire [1:0]   op,             // 0 add, 1 subtract, 2 multiply
    output reg  [E+F:0] result,
    output reg  [4:0]   exceptions      // IXC, UFC, OFC, DZC, IOC
);
    localparam [E-1:0] INF = {E{1'b1}};
    localparam [E+F:0] QNAN = {1'b0, INF, 1'b1, {(F-1){1'b0}}};
    localparam signed [E+2:0] BIAS = (1 << (E-1)) - 1;
    localparam H = 2*F + 3; // hidden-bit position before normalization
    localparam W = H + 2;   // extra high bit for carry

    wire mul = op == 2;
    wire sa = a[E+F], sb = b[E+F] ^ (op == 1);
    wire [E-1:0] ea = a[E+F-1:F], eb = b[E+F-1:F];
    wire [F:0] ma = {|ea, a[F-1:0]}, mb = {|eb, b[F-1:0]};
    wire nan_a = ea == INF && |a[F-1:0];
    wire nan_b = eb == INF && |b[F-1:0];
    wire snan = (nan_a && !a[F-1]) || (nan_b && !b[F-1]);
    wire inf_a = ea == INF && !nan_a, inf_b = eb == INF && !nan_b;
    wire invalid = mul ? ((inf_a && mb == 0) || (inf_b && ma == 0))
                       : (inf_a && inf_b && (sa != sb));
    // Subnormal inputs have the same scale as exponent field one.
    wire signed [E+2:0] ax = (ea == 0) ? 1 : {3'b0, ea};
    wire signed [E+2:0] bx = (eb == 0) ? 1 : {3'b0, eb};

    // Right shift with jam. Even a shift larger than the entire word keeps
    // track of lost nonzero bits, including very small addends and products.
    function [W-1:0] jam;
        input [W-1:0] bits;
        input [E+2:0] distance;
        reg [W-1:0] shifted;
        reg lost;
        begin
            shifted = bits >> distance;
            lost = |(bits & ~({W{1'b1}} << distance));
            jam = {shifted[W-1:1], shifted[0] | lost};
        end
    endfunction

    // Binary search for the leading one. The largest supported W is 109.
    function [6:0] leading;
        input [W-1:0] bits;
        reg [127:0] scan;
        integer i;
        begin
            scan = {{(128-W){1'b0}}, bits};
            leading = 7'b0;
            for (i = 6; i >= 0; i = i-1) begin
                if (|(scan >> (1 << i))) begin
                    scan = scan >> (1 << i);
                    leading[i] = 1'b1;
                end
            end
        end
    endfunction

    // Order magnitudes first, so subtraction always gives a nonnegative
    // magnitude. Three low rounding bits survive one-bit cancellation.
    // When cancellation is deeper, exponent differences are at most one
    // and alignment has already preserved the entire smaller operand.
    wire swap = a[E+F-1:0] < b[E+F-1:0];
    wire signed [E+2:0] big_exp = swap ? bx : ax;
    wire [E+2:0] gap = swap ? bx - ax : ax - bx;
    wire [F+4:0] large_m = {1'b0, (swap ? mb : ma), 3'b0};
    wire [W-1:0] small_m = {{(F+1){1'b0}}, (swap ? ma : mb), 3'b0};
    wire [W-1:0] aligned = jam(small_m, gap);
    wire [F+4:0] added = sa == sb ? large_m + aligned[F+4:0]
                                  : large_m - aligned[F+4:0];
    wire [2*F+1:0] product = ma * mb;
    wire [W-1:0] mag = mul ? {product, 3'b0} : {added, {F{1'b0}}};
    wire sign = mul ? sa ^ sb : (swap ? sb : sa);
    wire signed [E+2:0] scale = mul ? ax + bx - BIAS : big_exp;

    // The exact value is mag * 2^(scale - bias - H), apart from the jam
    // bit. Pick the final quantum before rounding to avoid double rounding
    // when a product crosses the normal/subnormal boundary.
    wire signed [E+2:0] pos = $signed({1'b0, leading(mag)});
    wire signed [E+2:0] norm_exp = scale + pos - H;
    wire tiny = norm_exp < 1;
    wire signed [E+2:0] out_exp = tiny ? 1 : norm_exp;
    // Keep two extra bits. For a nonzero sum, the smallest representable
    // difference between adjacent bins leaves this shift at least zero.
    wire [E+2:0] shift = out_exp - scale + (H - F - 2);
    wire [W-1:0] reduced = jam(mag, shift);
    wire inexact = |reduced[1:0];
    wire increment = reduced[1] && (reduced[0] || reduced[2]);
    wire [F+1:0] rounded = {1'b0, reduced[F+2:2]} + {{(F+1){1'b0}}, increment};
    wire [E+2:0] final_exp = out_exp + rounded[F+1];
    // A carry from a normal significand yields exactly 1.0 at the next
    // exponent. Rounding the largest subnormal up sets the hidden bit.
    wire [E-1:0] encoded = |rounded[F+1:F] ? final_exp[E-1:0] : {E{1'b0}};
    always @* begin
        exceptions = 5'b0;
        if (op == 3 || nan_a || nan_b || invalid) begin
            result = QNAN;
            exceptions[0] = (op == 3) || snan || invalid;
        end else if (inf_a || inf_b) begin
            result = {sign, INF, {F{1'b0}}};
        end else if (mag == 0) begin
            // Exact cancellation gives +0, except for adding two -0s.
            result = {(mul ? sign : (sa && sb)), {(E+F){1'b0}}};
        end else if (final_exp >= INF) begin
            result = {sign, INF, {F{1'b0}}};
            exceptions = 5'b10100;
        end else begin
            result = {sign, encoded, rounded[F-1:0]};
            exceptions = {inexact, tiny && inexact, 3'b0};
        end
    end
endmodule

`default_nettype wire
