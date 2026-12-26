`timescale 1ns/1ps
`default_nettype none

// Exercise the buffered UART through actual RV32 byte loads and stores.
// iverilog -g2005 -Wall -s tb_m5_queue -o queue.vvp m5_*.v tb_m5_queue.v
// vvp queue.vvp
module tb_m5_queue;
    reg clk = 0, reset = 1, rxvalid = 0;
    reg [7:0] rx = 0;
    reg [31:0] instruction = 32'h13;
    always #5 clk = ~clk;
    wire [31:0] pc, addr, data, reason, bad;
    wire [3:0] strobes;
    wire rxack, txvalid, machine, trap, power;
    wire [7:0] tx;
    wire [1:0] retired;
    m5_soc #(.RX_FIFO(1)) dut (
        .clk(clk), .reset(reset), .wide(1'b0), .code({32'h13,instruction}), .ramq(32'b0),
        .pc(pc), .addr(addr), .data(data), .strobes(strobes),
        .rxvalid(rxvalid), .rx(rx), .rxack(rxack), .txvalid(txvalid), .tx(tx),
        .retired(retired), .machine(machine), .trap(trap), .reason(reason),
        .bad(bad), .power(power)
    );
    localparam [31:0] NOP = 32'h00000013;
    localparam [31:0] RBR = 32'h0000c183; // LBU x3, 0(x1)
    localparam [31:0] IIR = 32'h0020c183;
    localparam [31:0] LSR = 32'h0050c183;
    localparam [31:0] FCR = 32'h00208123; // SB x2, 2(x1)
    integer checks = 0;

    task check;
        input ok;
        input [383:0] message;
        begin
            checks = checks + 1;
            if (ok !== 1'b1) begin
                $display("FAIL %0s check=%0d PC=%h rx=%h ack=%b x3=%h",
                         message, checks, pc, rx, rxack, dut.cpu.x[3]);
                $finish_and_return(1);
            end
        end
    endtask
    task issue;
        input [31:0] code;
        input valid;
        input [7:0] value;
        input accept;
        begin
            instruction = code;
            rxvalid = valid;
            rx = value;
            #1;
            check(rxack == accept, "wrong backpressure");
            check(!trap && !txvalid && !power && !strobes && retired == 1, "unexpected side effect");
            @(posedge clk); #1;
        end
    endtask
    task expect_byte;
        input [7:0] value;
        begin check(dut.cpu.x[3] == {24'b0,value}, "status or data mismatch"); end
    endtask

    integer i;
    initial begin
        @(negedge clk);
        reset = 0;
        issue(32'h100000b7, 0, 0, 0); // x1 = UART base
        issue(32'h00100113, 0, 0, 0); // x2 = 1
        issue(32'h002080a3, 0, 0, 0); // enable RX interrupt indication

        // FCR disabled gives a single holding register. A rejected byte
        // stays on the input until a cycle with space at its start.
        issue(NOP, 1, 8'hfc, 1);
        issue(IIR, 1, 8'hfd, 0); expect_byte(4);
        issue(RBR, 1, 8'hfd, 0); expect_byte(8'hfc);
        issue(NOP, 1, 8'hfd, 1);
        issue(FCR, 1, 0, 0); // enabling FIFO clears prior data

        // Accept exactly 64 bytes. Check status without consuming any data.
        for (i = 0; i < 64; i = i + 1)
            issue(NOP, 1, i, 1);
        repeat (4) issue(NOP, 1, 64, 0);
        issue(IIR, 1, 64, 0); expect_byte(8'hc4);
        issue(LSR, 1, 64, 0); expect_byte(8'h61);
        issue(RBR, 1, 64, 0); expect_byte(0);

        // At 63 occupied slots, every pop can coincide with a push.
        // Wrap both pointers more than twice while checking all bytes.
        for (i = 1; i <= 160; i = i + 1) begin
            issue(RBR, 1, i + 63, 1);
            expect_byte(i);
        end
        issue(NOP, 1, 224, 1);
        issue(NOP, 1, 225, 0);
        for (i = 161; i <= 224; i = i + 1) begin
            issue(RBR, 0, 0, 0);
            expect_byte(i);
        end
        issue(LSR, 0, 0, 0); expect_byte(8'h60);
        issue(IIR, 0, 0, 0); expect_byte(8'hc1);
        issue(RBR, 0, 0, 0); expect_byte(0); // empty read cannot underflow

        // FCR clear takes precedence over a push. Retrying the character
        // delivers it exactly once. Reset must discard queued bytes too.
        issue(NOP, 1, 8'h31, 1);
        issue(32'h00300113, 1, 8'h32, 1);
        issue(FCR, 1, 8'h33, 0);
        issue(NOP, 1, 8'h33, 1);
        issue(RBR, 0, 0, 0); expect_byte(8'h33);
        issue(LSR, 0, 0, 0); expect_byte(8'h60);
        issue(NOP, 1, 8'hff, 1);
        reset = 1;
        #1;
        check(!rxack, "acknowledged during reset");
        @(posedge clk); #1;
        reset = 0;
        issue(32'h100000b7, 0, 0, 0);
        issue(LSR, 0, 0, 0); expect_byte(8'h60);
        $display("PASS m5_queue %0d checks, 225 ordered bytes", checks);
        $finish;
    end
endmodule

`default_nettype wire
