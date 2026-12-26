`timescale 1ns/1ps
`default_nettype none

// Two-wide issue from an age-ordered queue, slot 0 oldest. ready includes
// operand and execution-unit availability. tid=0 is foreground, tid=1 is
// background. mem=1 consumes the sole memory port. Both lanes accept ALU ops.
// The caller consumes all grants at the next edge and maintains queue order.
module smt_issue (
    input  wire       clk,
    input  wire       reset,
    input  wire [7:0] ready,
    input  wire [7:0] tid,
    input  wire [7:0] mem,
    output wire [7:0] grant,
    output reg  [1:0] bg_wait
);
    // Isolate the least significant set bit, or return zero for no candidates.
    function [7:0] oldest;
        input [7:0] mask;
        oldest = mask & (~mask + 8'd1);
    endfunction

    wire [7:0] fg = ready & ~tid;
    wire [7:0] bg = ready & tid;
    wire bg_first = (|bg) && ((bg_wait == 2'd3) || !(|fg));
    wire [7:0] first = oldest(bg_first ? bg : fg);

    // After an integer pick, let a background load use the memory port when
    // the foreground has no ready memory op. Otherwise retain FG priority.
    wire mem_taken = |(first & mem);
    wire [7:0] remaining = ready & ~first & ~(mem & {8{mem_taken}});
    wire [7:0] fg_remaining = remaining & ~tid;
    wire [7:0] bg_mem = remaining & tid & mem;
    wire share_port = (|bg_mem) && !(|(fg_remaining & mem));
    wire [7:0] normal = (|fg_remaining) ? fg_remaining : remaining;
    wire [7:0] second = oldest(share_port ? bg_mem : normal);
    assign grant = reset ? 8'b0 : (first | second);

    // Count consecutive cycles with a ready but unserved background thread.
    // At three denials, the next continuously ready cycle grants it first.
    always @(posedge clk) begin
        if (reset || !(|bg) || (|(grant & bg)))
            bg_wait <= 2'd0;
        else if (bg_wait != 2'd3)
            bg_wait <= bg_wait + 2'd1;
    end
endmodule

`default_nettype wire
