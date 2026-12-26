`timescale 1ns/1ps
`default_nettype none

// iverilog -g2005 -Wall -s tb_delta_table -o table.vvp delta_table.v tb_delta_table.v
// vvp table.vvp
module tb_delta_table;
    reg clk = 0;
    always #5 clk = ~clk;

    reg reset, lookup_valid, train_valid;
    reg [15:0] lookup_pc, train_pc;
    reg signed [6:0] lookup_delta, train_delta, train_disp;
    wire pred_valid;
    wire signed [6:0] pred_disp;
    integer checks = 0;
    integer errors = 0;
    integer i;

    delta_table dut (
        .clk(clk), .reset(reset),
        .lookup_valid(lookup_valid), .lookup_pc(lookup_pc), .lookup_delta(lookup_delta),
        .train_valid(train_valid), .train_pc(train_pc), .train_delta(train_delta),
        .train_disp(train_disp), .pred_valid(pred_valid), .pred_disp(pred_disp)
    );

    // Expected displacement 0 means invalid and a cleared output.
    task step;
        input rst, query, train;
        input [15:0] qpc;
        input signed [6:0] qdelta;
        input [15:0] tpc;
        input signed [6:0] tdelta, disp, expected;
        begin
            @(negedge clk);
            reset = rst;
            lookup_valid = query;
            lookup_pc = qpc;
            lookup_delta = qdelta;
            train_valid = train;
            train_pc = tpc;
            train_delta = tdelta;
            train_disp = disp;
            @(posedge clk);
            #1;
            checks = checks + 1;
            if (pred_valid !== (expected != 0) || pred_disp !== expected) begin
                $display("FAIL step %0d PC %h delta %0d expected %0d got valid %b disp %0d",
                         checks, qpc, qdelta, expected, pred_valid, pred_disp);
                errors = errors + 1;
            end
        end
    endtask

    // A and B collide at index 0x49. Only their upper PC bits differ.
    localparam [15:0] A = 16'h1234, B = 16'h2234;
    initial begin
        reset = 1;
        step(1, 1, 1, A, -3, A, -3, -63, 0);
        step(0, 1, 1, A, -3, A, -3, -63, 0);
        step(0, 1, 1, A, -3, A, -3, -63, 0);
        repeat (6) step(0, 1, 1, A, -3, A, -3, -63, -63);
        if (dut.confidence[8'h49] !== 2'd3) begin
            $display("FAIL confidence saturation");
            errors = errors + 1;
        end
        step(0, 0, 0, A, -3, A, -3, 1, 0);
        step(0, 1, 0, A, -3, A, -3, 1, -63);

        // Label changes and tag replacements restart confidence at one.
        step(0, 1, 1, A, -3, A, -3, 63, -63);
        step(0, 1, 1, A, -3, A, -3, 63, 0);
        step(0, 1, 0, B, -3, A, -3, 0, 0);
        step(0, 1, 1, A, -3, B, -3, 63, 63);
        step(0, 1, 1, B, -3, B, -3, 63, 0);
        step(0, 1, 0, A, -3, B, -3, 0, 0);
        step(0, 1, 0, B, -3, B, -3, 0, 63);

        // Invalid training keys that would otherwise evict B.
        step(0, 1, 1, B, -3, 16'h49, 0, 3, 63);
        step(0, 1, 1, B, -3, 16'h09, 7'b1000000, 3, 63);
        step(0, 1, 1, B, -3, B, -3, 0, 63);
        repeat (3) step(0, 1, 1, B, -3, B, -3, 0, 0);
        repeat (3) step(0, 1, 1, B, -3, B, -3, 7'b1000000, 0);

        // Every index gets a distinct PC. Lookups run concurrently with
        // training at the next index. Then check that reset invalidates all.
        for (i = 0; i < 256; i = i + 1) begin
            step(0, i != 0, 1, (i-1)^1, 1, i^1, 1, 5, i == 0 ? 0 : 5);
            step(0, 1, 1, i^1, 1, i^1, 1, 5, 0);
        end
        for (i = 0; i < 256; i = i + 1)
            step(0, 1, 0, i^1, 1, 0, 0, 0, 5);
        step(1, 1, 1, 1, 1, 1, 1, 5, 0);
        for (i = 0; i < 256; i = i + 1)
            step(0, 1, 0, i^1, 1, 0, 0, 0, 0);

        if (errors != 0) begin
            $display("FAIL %0d errors", errors);
`ifdef __ICARUS__
            $finish_and_return(1);
`endif
        end else begin
            $display("PASS %0d lookup checks and confidence saturation", checks);
        end
        $finish;
    end
endmodule

`default_nettype wire
