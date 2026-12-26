`timescale 1ns/1ps
`default_nettype none

// Differential harness for m5_test.py. Report retired PCs and every
// committed byte lane, then the complete architectural state on trap.
module tb_m5_rv32;
    reg clk = 0, reset = 1, wide;
    always #5 clk = ~clk;
    reg [31:0] code [0:4095];
    reg [31:0] ram [0:255];
    reg [63:0] ticks;
    wire [31:0] pc, address, wdata, reason, bad;
    wire [3:0] mask;
    wire valid, trap, machine;
    wire [1:0] retired;
    wire [11:0] ip = pc[13:2];
    wire [63:0] pair = {code[ip+12'd1], code[ip]};
    wire [31:0] rdata = ram[address[9:2]];
    wire fault_i = pc[31:14] != (32'h80000000 >> 14);
    wire fault_d = address[31:10] != (32'h80004000 >> 10);
    m5_rv32 dut (
        .clk(clk), .reset(reset), .wide(wide), .dtb(32'b0), .pc(pc), .code(pair),
        .fault_i(fault_i), .fault_next(fault_i || ip == 4095),
        .valid(valid), .address(address), .wdata(wdata), .mask(mask),
        .rdata(rdata), .fault_d(fault_d), .ticks(ticks),
        .timer_irq(1'b0), .software_irq(1'b0), .retired(retired), .trap(trap),
        .machine(machine), .reason(reason), .bad(bad)
    );

    initial begin
        wide = $test$plusargs("dual");
        $readmemh("code.hex", code);
        $readmemh("data.hex", ram);
        repeat (2) @(negedge clk);
        reset = 0;
    end

    integer k;
    always @(posedge clk) begin
        if (reset) ticks <= 0;
        else begin
            if (ticks >= 15000 || (^{pc,valid,trap,retired,mask}) === 1'bx ||
                retired > 2 || (!wide && retired > 1) || (trap && (valid || retired != 0)) ||
                (!valid && |mask) || (valid && fault_d)) begin
                $display("FAIL invalid control or timeout at %h", pc);
                $finish_and_return(1);
            end
            if (trap) begin
                $display("STOP %h %h %h %0d", pc, reason, bad, ticks);
                for (k = 1; k < 32; k = k+1) $display("X %h", dut.x[k]);
                for (k = 0; k < 256; k = k+1) $display("D %h", ram[k]);
                $finish;
            end
            ticks <= ticks + 1;
            if (retired != 0) $display("P %h", pc);
            if (retired == 2) $display("P %h", pc + 32'd4);
            if (valid && |mask) begin
                for (k = 0; k < 4; k = k+1) begin
                    if (mask[k]) begin
                        $display("B %h %h", {address[31:2],2'b0} + k, wdata[k*8 +: 8]);
                        ram[address[9:2]][k*8 +: 8] <= wdata[k*8 +: 8];
                    end
                end
            end
        end
    end
endmodule

`default_nettype wire
