`timescale 1ns/1ps
`default_nettype none

// iverilog -g2005 -Wall -s tb_prefetch_engine -o engine.vvp delta_table.v prefetch_engine.v tb_prefetch_engine.v
// vvp engine.vvp
// python check_prefetch.py also supplies randomized reference vectors.
module tb_prefetch_engine;
    reg clk = 0;
    always #5 clk = ~clk;

    reg reset = 1;
    reg demand_valid;
    reg [63:0] demand_pc;
    reg [41:0] demand_line;
    wire candidate_valid;
    wire [41:0] candidate_line;
    prefetch_engine dut (
        .clk(clk), .reset(reset),
        .demand_valid(demand_valid), .demand_pc(demand_pc), .demand_line(demand_line),
        .candidate_valid(candidate_valid), .candidate_line(candidate_line)
    );

    integer checks = 0;
    integer hits = 0;
    integer errors = 0;
    reg [42:0] due, pending;
    // Supply the expected result for the CURRENT input. Compare against
    // the result scheduled two clocks ago, including bubbles and flushes.
    task step;
        input rst, valid;
        input [63:0] pc;
        input [41:0] line;
        input want_valid;
        input [41:0] want_line;
        begin
            @(negedge clk);
            reset = rst;
            demand_valid = valid;
            demand_pc = pc;
            demand_line = line;
            @(posedge clk);
            #1;
            if (rst) begin
                due = 0;
                pending = 0;
            end
            checks = checks + 1;
            if ({candidate_valid, candidate_line} !== due) begin
                if (errors < 8)
                    $display("FAIL cycle %0d expected valid=%b line=%h got valid=%b line=%h",
                             checks, due[42], due[41:0], candidate_valid, candidate_line);
                errors = errors + 1;
            end
            if (candidate_valid) hits = hits + 1;
            due = pending;
            pending = (rst || !valid) ? 43'b0 : {want_valid, want_line};
        end
    endtask

    integer fd, fields, n, i;
    reg rst, valid, want_valid;
    reg [63:0] pc;
    reg [41:0] line, want_line;
    initial begin
        // Two independent streams, including a backward prediction of
        // line zero. A disabled request must leave history untouched.
        step(1, 0, 0, 0, 0, 0);
        step(0, 1, 4, 61, 0, 0);
        step(0, 1, 8,  6, 0, 0);
        step(0, 1, 4, 62, 0, 0);
        step(0, 1, 8,  5, 0, 0);
        step(0, 0, 8, 96, 0, 0);
        step(0, 1, 4, 63, 0, 0);
        step(0, 1, 8,  4, 1, 0);
        step(0, 1, 4, 64, 1, 68);
        step(0, 1, 8,  3, 0, 0);
        step(0, 1, 4, 65, 1, 69);
        // PC 260 replaces PC 4 in slot 1. Reset drops the pending hit.
        step(0, 1, 260, 66, 0, 0);
        step(1, 1,   4, 67, 0, 0);
        // Alternating +1, +7 gives no constant stride. The trained table
        // first predicts +16 at line 33, then suppresses page crossings.
        for (i = 0; i < 18; i = i + 1) begin
            line = (i / 2) * 8 + i % 2;
            want_valid = (i >= 9 && i < 12) || i >= 16;
            step(0, 1, 64, line, want_valid, want_valid ? line + 16 : 0);
        end
        repeat (2) step(0, 0, 0, 0, 0, 0);

        if ($test$plusargs("vectors")) begin
            fd = $fopen("vectors.txt", "r");
            if (fd == 0) begin
                $display("FAIL cannot open vectors.txt");
                errors = errors + 1;
            end else begin
                fields = $fscanf(fd, "%d", n);
                if (fields != 1 || n < 1) errors = errors + 1;
                for (i = 0; i < n; i = i + 1) begin
                    fields = $fscanf(fd, "%d %d %h %h %d %h", rst, valid, pc,
                                     line, want_valid, want_line);
                    if (fields != 6) begin
                        $display("FAIL unreadable vector %0d", i);
                        errors = errors + 1;
                        i = n;
                    end else
                        step(rst, valid, pc, line, want_valid, want_line);
                end
                $fclose(fd);
                repeat (2) step(0, 0, 0, 0, 0, 0);
            end
        end
        if (errors != 0) begin
            $display("FAIL %0d errors", errors);
`ifdef __ICARUS__
            $finish_and_return(1);
`endif
        end else
            $display("PASS %0d cycles, %0d candidates", checks, hits);
        $finish;
    end
endmodule

`default_nettype wire
