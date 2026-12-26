`timescale 1ns/1ps
`default_nettype none

// iverilog -g2005 -Wall -s tb_smt_issue -o smt.vvp smt_issue.v tb_smt_issue.v
// vvp smt.vvp +exhaustive
module tb_smt_issue;
    reg clk = 0;
    reg reset;
    reg [7:0] ready, tid, mem;
    wire [7:0] grant;
    wire [1:0] bg_wait;
    integer checks = 0;

    smt_issue dut (
        .clk(clk), .reset(reset), .ready(ready), .tid(tid), .mem(mem),
        .grant(grant), .bg_wait(bg_wait)
    );

    task fail;
        begin
            $display("FAIL check %0d reset=%b ready=%h tid=%h mem=%h grant=%h wait=%d",
                     checks, reset, ready, tid, mem, grant, bg_wait);
`ifdef __ICARUS__
            $finish_and_return(1);
`else
            $finish;
`endif
        end
    endtask

    // Sample grants before the edge, then check registered state after it.
    task step;
        input rst;
        input [7:0] r, t, m, expected;
        input [1:0] next_wait;
        begin
            reset = rst;
            ready = r;
            tid = t;
            mem = m;
            #1;
            checks = checks + 1;
            if (grant !== expected) fail;
            clk = 1;
            #1;
            if (bg_wait !== next_wait) fail;
            clk = 0;
        end
    endtask

    // Independent reference: score each candidate by thread preference
    // and age, pick minimum rank twice while accounting for port capacity.
    function [7:0] reference;
        input [7:0] r, t, m;
        input favor_bg;
        integer lane, slot, rank, best, winner;
        reg [7:0] picked;
        reg mem_busy;
        begin
            picked = 0;
            mem_busy = 0;
            for (lane = 0; lane < 2; lane = lane + 1) begin
                best = 24;
                winner = -1;
                for (slot = 0; slot < 8; slot = slot + 1) begin
                    rank = slot + ((t[slot] == (favor_bg && lane == 0)) ? 8 : 16);
                    if (lane == 1 && !mem_busy && !(|(r & ~t & m)) && m[slot])
                        rank = slot;
                    if (r[slot] && !picked[slot] && !(m[slot] && mem_busy)
                        && rank < best) begin
                        best = rank;
                        winner = slot;
                    end
                end
                if (winner >= 0) begin
                    picked[winner] = 1;
                    if (m[winner]) mem_busy = 1;
                end
            end
            reference = picked;
        end
    endfunction

    // Hold the clock low to test 5^8 queue states at a fixed priority:
    // each slot is unready, FG ALU, FG memory, BG ALU, or BG memory.
    task sweep;
        input favor_bg;
        integer code, q, slot, kind;
        begin
            for (code = 0; code < 390625; code = code + 1) begin
                q = code;
                for (slot = 0; slot < 8; slot = slot + 1) begin
                    kind = q % 5;
                    q = q / 5;
                    ready[slot] = kind != 0;
                    tid[slot] = kind >= 3;
                    mem[slot] = kind == 2 || kind == 4;
                end
                #1;
                checks = checks + 1;
                if (grant !== reference(ready, tid, mem, favor_bg)) fail;
            end
        end
    endtask

    initial begin
        step(1, 'hff, 'hff, 'hff, 'h00, 0);
        step(0, 'h00, 'hff, 'hff, 'h00, 0);
        step(0, 'hff, 'hff, 'h03, 'h05, 0); // Skip duplicate memory.
        step(0, 'ha5, 'h05, 'h00, 'ha0, 1); // Younger FG outranks BG.
        step(0, 'h07, 'h04, 'h03, 'h05, 0); // BG can take spare ALU.
        step(0, 'h07, 'h04, 'h04, 'h05, 0); // Two FG ALUs, one BG load.
        step(0, 'h07, 'h07, 'h04, 'h05, 0); // Same policy with only BG.
        step(0, 'h0f, 'h04, 'h0c, 'h03, 1); // Ready FG load blocks exception.
        step(0, 'h0f, 'h0c, 'h0c, 'h05, 0); // Oldest BG load wins.
        step(0, 'h03, 'h02, 'h03, 'h01, 1);
        step(0, 'h03, 'h02, 'h03, 'h01, 2);
        step(0, 'h03, 'h02, 'h03, 'h01, 3);
        step(0, 'h03, 'h02, 'h03, 'h02, 0); // All memory, rotate access.
        step(0, 'h07, 'h04, 'h00, 'h03, 1);
        step(0, 'h03, 'h00, 'h00, 'h03, 0); // No ready BG breaks streak.
        step(0, 'h07, 'h04, 'h00, 'h03, 1);
        step(1, 'h07, 'h04, 'h00, 'h00, 0); // Mid-streak reset.
        step(0, 'h80, 'h80, 'h80, 'h80, 0);
        if ($test$plusargs("exhaustive")) sweep(0);
        step(0, 'hff, 'h03, 'h00, 'h0c, 1);
        step(0, 'hff, 'h03, 'h00, 'h0c, 2);
        step(0, 'hff, 'h03, 'h00, 'h0c, 3);
        if ($test$plusargs("exhaustive")) sweep(1);
        step(0, 'hff, 'h03, 'h05, 'h09, 0); // BG memory then FG ALU.
        step(0, 'hff, 'h03, 'h05, 'h0c, 1);
        $display("PASS %0d SMT issue checks", checks);
        $finish;
    end
endmodule

`default_nettype wire
