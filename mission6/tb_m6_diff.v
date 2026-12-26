`timescale 1ns/1ps
`default_nettype none
// Bare-mode differential harness. One halfword per code entry, one aligned
// word per data entry. The data array models four independent SRAM ports.
module tb_m6_diff;
    reg clk = 0, reset = 1;
    always #5 clk = !clk;
    reg [2:0] width;
    reg [15:0] text [0:8191];
    reg [31:0] data [0:255];
    wire [31:0] pc, ipa, reason, bad;
    wire [127:0] code, ramq, dpa, busdata;
    wire [15:0] strobes;
    wire [2:0] retired;
    wire trap, stall;
    genvar k;
    generate
        for (k=0; k<8; k=k+1) begin : fetch
            assign code[k*16+:16] = text[ipa[13:1]+k];
        end
        for (k=0; k<4; k=k+1) begin : read
            assign ramq[k*32+:32] = data[dpa[k*32+2+:8]];
        end
    endgenerate

    m6_soc dut(
        .clk(clk), .reset(reset), .legacy(1'b0), .width(width),
        .pc(pc), .ipa(ipa), .code(code), .dpa(dpa), .ramq(ramq),
        .busdata(busdata), .strobes(strobes), .pt_q(32'b0),
        .rxvalid(1'b0), .rx(8'b0), .retired(retired), .stall(stall),
        .trap(trap), .reason(reason), .bad(bad)
    );

    integer cycles = 0, count = 0, n, lane, b;
    reg [31:0] addr;
    reg [7:0] byte_value;
    initial begin
        if (!$value$plusargs("width=%d", width)) width = 1;
        $readmemh("code.hex", text);
        $readmemh("data.hex", data);
        repeat (2) @(negedge clk);
        reset = 0;
    end
    always @(posedge clk) if (!reset) begin
        if (cycles > 15000 || ipa[31:14] !== 18'h20000 || ipa[0] !== 1'b0 ||
            (^retired === 1'bx) || retired > width || (^strobes === 1'bx) ||
            ((trap || stall) && (retired != 0 || strobes != 0)) ||
            (!trap && !stall && retired == 0)) begin
            $display("FAIL invalid cycle pc=%h retired=%d strobes=%h",pc,retired,strobes);
            $finish;
        end
        // The first 32 instructions initialize all integer registers.
        // Sample just before the next group, after all previous writes settle.
        if (count >= 32 && !stall) begin
            $write("X %0d", count);
            for (n=1; n<32; n=n+1) $write(" %08h", dut.cpu.x[n]);
            $display("");
        end
        if (trap) begin
            $display("STOP %h %h %h %0d",pc,reason,bad,cycles);
            for (n=0; n<256; n=n+1) $display("D %08h", data[n]);
            $finish;
        end else begin
            cycles = cycles + 1;
            count = count + retired;
            $display("R %0d %08h %08h %08h %08h",retired,pc,dut.cpu.p1,dut.cpu.p2,dut.cpu.p3);
            for (lane=0; lane<4; lane=lane+1) begin
                addr = dpa[lane*32+:32] & 32'hfffffffc;
                for (b=0; b<4; b=b+1) if (strobes[lane*4+b]) begin
                    if (lane >= retired || addr[31:10] !== (32'h80004000 >> 10)) begin
                        $display("FAIL unexpected write at %h", addr);
                        $finish;
                    end
                    byte_value = busdata[lane*32+b*8+:8];
                    $display("B %0d %08h %02h",count-retired+lane,addr+b,byte_value);
                    data[addr[9:2]][b*8+:8] <= byte_value;
                end
            end
        end
    end
endmodule
`default_nettype wire
