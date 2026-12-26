`timescale 1ns/1ps
`default_nettype none

// Execute a byte-at-a-time 8250 polling sequence on the actual SoC.
// iverilog -g2005 -Wall -s tb_m5_uart -o uart.vvp m5_*.v tb_m5_uart.v
// vvp uart.vvp
module tb_m5_uart;
    reg clk = 0, reset = 1, wide = 0, rxvalid = 0;
    always #5 clk = ~clk;
    reg [31:0] rom [0:31];
    wire [31:0] pc, addr, data, reason, bad;
    wire [4:0] index = pc[6:2];
    wire [63:0] code = {rom[index+5'd1],rom[index]};
    wire [3:0] strobes;
    wire [7:0] tx;
    wire [1:0] retired;
    wire rxack, txvalid, machine, trap, power;
    m5_soc #(.RX_FIFO(0)) dut (
        .clk(clk), .reset(reset), .wide(wide), .code(code), .ramq(32'b0),
        .pc(pc), .addr(addr), .data(data), .strobes(strobes),
        .rxvalid(rxvalid), .rx(8'ha5), .rxack(rxack), .txvalid(txvalid), .tx(tx),
        .retired(retired), .machine(machine), .trap(trap),
        .reason(reason), .bad(bad), .power(power)
    );

    function [31:0] lbu;
        input [4:0] rd, offset;
        begin lbu = {7'b0,offset,5'd1,3'd4,rd,7'h03}; end
    endfunction
    function [31:0] sb;
        input [4:0] rs, offset;
        begin sb = {7'b0,rs,5'd1,3'd0,offset,7'h23}; end
    endfunction
    function [31:0] put_x2;
        input [11:0] value;
        begin put_x2 = {value,5'd0,3'd0,5'd2,7'h13}; end
    endfunction
    task check;
        input condition;
        input [383:0] message;
        begin
            if (condition !== 1'b1) begin
                $display("FAIL %0s wide=%b pc=%h addr=%h", message, wide, pc, addr);
                $finish_and_return(1);
            end
        end
    endtask

    integer sent, received, cycles;
    always @(posedge clk) begin
        if (reset) begin
            rxvalid <= 0;
            sent <= 0;
            received <= 0;
            cycles <= 0;
        end else begin
            cycles <= cycles + 1;
            check(cycles < 40 && strobes == 0 && !power, "timeout or non-UART store");
            check((^{txvalid,rxack}) !== 1'bx, "unknown UART handshake");
            if (txvalid) begin
                if (sent == 0) begin
                    check(tx == 8'h21, "initial TX marker");
                    rxvalid <= 1; // Input arrives immediately after the first TX.
                end else
                    check(sent == 1 && received == 1 && tx == 8'ha5, "unexpected TX or bad echo");
                sent <= sent + 1;
            end
            if (rxack) begin
                check(rxvalid && received == 0 && index == 23, "RX acknowledged outside RBR read");
                rxvalid <= 0;
                received <= received + 1;
            end
        end
    end

    task run;
        input dual;
        begin
            wide = dual;
            reset = 1;
            @(negedge clk);
            reset = 0;
            while (trap !== 1'b1) @(negedge clk);
            check(reason == 3 && pc == 32'h80000074, "expected final EBREAK");
            check(sent == 2 && received == 1 && !rxvalid, "wrong number of transfers");
            check(dut.cpu.x[3] == 1 && dut.cpu.x[4] == 8'h60, "reset IIR and LSR");
            check(dut.cpu.x[5] == 1 && dut.cpu.x[6] == 8'h61, "arrival with IER masked");
            check(dut.cpu.x[7] == 4 && dut.cpu.x[8] == 8'hc4, "RX priority and FIFO flags");
            check(dut.cpu.x[9] == 8'h55 && dut.cpu.x[10] == 8'h55, "divisor latch readback");
            check(dut.cpu.x[11] == 3 && dut.cpu.x[12] == 8'hc4, "DLAB changed IER or consumed RX");
            check(dut.cpu.x[13] == 8'ha5, "unsigned RX byte");
            check(dut.cpu.x[14] == 8'hc2 && dut.cpu.x[15] == 8'h60, "TX ready after draining RX");
            check(dut.cpu.x[16] == 8'hc1, "idle IIR after disabling interrupts");
            $display("PASS m5_uart wide=%b cycles=%0d TX=%0d RX=%0d", wide, cycles, sent, received);
        end
    endtask

    initial begin
        rom[0] = 32'h100000b7; // LUI x1, 0x10000
        rom[1] = lbu(3, 2);    // IIR
        rom[2] = lbu(4, 5);    // LSR
        rom[3] = put_x2(8'h21);
        rom[4] = sb(2, 0);     // TX marker triggers the input byte
        rom[5] = lbu(5, 2);
        rom[6] = lbu(6, 5);
        rom[7] = put_x2(3);
        rom[8] = sb(2, 1);     // IER enables RX and TX
        rom[9] = lbu(7, 2);
        rom[10] = sb(2, 2);    // FCR enables FIFO indication
        rom[11] = lbu(8, 2);
        rom[12] = put_x2(8'h83);
        rom[13] = sb(2, 3);    // LCR.DLAB = 1
        rom[14] = put_x2(8'h55);
        rom[15] = sb(2, 0);    // DLL, no TX
        rom[16] = sb(2, 1);    // DLM, no IER change
        rom[17] = lbu(9, 0);   // DLL, no RX acknowledgement
        rom[18] = lbu(10, 1);
        rom[19] = put_x2(3);
        rom[20] = sb(2, 3);    // LCR.DLAB = 0
        rom[21] = lbu(11, 1);
        rom[22] = lbu(12, 2);
        rom[23] = lbu(13, 0);  // RBR consumes the byte once
        rom[24] = sb(13, 0);   // echo
        rom[25] = lbu(14, 2);
        rom[26] = lbu(15, 5);
        rom[27] = sb(0, 1);
        rom[28] = lbu(16, 2);
        rom[29] = 32'h00100073;
        rom[30] = 32'h00000013;
        run(0);
        run(1);
        $finish;
    end
endmodule

`default_nettype wire
