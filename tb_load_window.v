// Test the token protocol at full throughput, across stalls and wraparound.
`timescale 1ns/1ps
`default_nettype none
module tb_load_window;
    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1, demand = 0, ready = 0;
    reg [7:0] complete = 0;
    wire issue, retire;
    wire [2:0] allocated, released;
    integer h = 0, count = 0, cycles = 0;
    integer seed = 1071;
    reg [7:0] finished = 0, outstanding = 0;
    reg pop, push;
    integer full_stalls = 0, reuses = 0, retires = 0;

    load_window dut(clk, reset, demand, ready, complete, issue, allocated, retire, released);
    initial begin
        repeat (12000) begin
            @(negedge clk);
            reset = cycles % 997 == 0;
            demand = cycles < 20 || ($random(seed) & 3) != 0;
            ready = cycles < 20 || ($random(seed) & 7) != 0;
            complete = $random(seed) & $random(seed) & outstanding & ~finished;
            if (cycles < 12) complete = 0;
            if (cycles == 12) complete = 8'hfe; // oldest still missing
            if (cycles == 13) complete = 8'h01;
            #1;
            if (reset) begin
                h = 0;
                count = 0;
                finished = 0;
                outstanding = 0;
            end
            finished = finished | (outstanding & complete);
            pop = count > 0 && finished[h];
            push = !reset && demand && ready && (count < 8 || pop);
            if ((issue !== push) || (retire !== pop) ||
                (push && allocated !== ((h+count)%8)) || (pop && released !== h)) begin
                $display("FAIL cycle %0d count %0d head %0d", cycles, count, h);
                $finish_and_return(1);
            end
            if (count == 8 && !pop && ready && demand) full_stalls = full_stalls + 1;
            if (count == 8 && push) reuses = reuses + 1;
            if (pop) begin
                retires = retires + 1;
                finished[h] = 0;
                outstanding[h] = 0;
                h = (h + 1) % 8;
                count = count - 1;
            end
            if (push) begin
                outstanding[(h+count)%8] = 1;
                count = count + 1;
            end
            cycles = cycles + 1;
        end
        if (!full_stalls || !reuses || !retires) $finish_and_return(1);
        $display("PASS %0d cycles, %0d stalls, %0d full-window reuses, %0d retires",
                  cycles, full_stalls, reuses, retires);
        $finish;
    end
endmodule
`default_nettype wire
