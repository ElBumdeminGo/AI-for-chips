`timescale 1ns/1ps
`default_nettype none
// Integrated tests with actual M-mode setup instructions, returns to U-mode,
// a shared page-table port and a non-contiguous instruction mapping.
module tb_m6_protect;
    reg clk=0, reset=1;
    wire [31:0] pc, ipa, satp, pt_addr, pt_data, reason, bad;
    wire [127:0] dpa, busdata;
    wire [15:0] strobes;
    wire [2:0] retired;
    wire [1:0] privilege;
    wire trap, pt_write, walking, refill, stall, rxack, txvalid, power;
    wire [7:0] tx;
    reg [127:0] code;
    reg [31:0] pt_q;
    m6_soc dut(.clk(clk),.reset(reset),.width(3'd4),.legacy(1'b0),
        .code(code),.ramq(128'b0),.pc(pc),.ipa(ipa),.satp(satp),
        .pt_addr(pt_addr),.pt_data(pt_data),.pt_q(pt_q),.pt_write(pt_write),
        .walking(walking),.refill(refill),.stall(stall),.dpa(dpa),.busdata(busdata),
        .strobes(strobes),.rxvalid(1'b0),.rx(8'd0),.rxack(rxack),.txvalid(txvalid),
        .tx(tx),.retired(retired),.privilege(privilege),.trap(trap),
        .reason(reason),.bad(bad),.power(power));
    integer mode, n, writes;
    reg [31:0] pte0, pte1, pte2;
    // Root 0x80001000, L0 table 0x80002000. VA 0x00400ffe has
    // halfwords on physical pages 0x80100 and 0x80300.
    always @* begin
        case (pt_addr)
            32'h80001004: pt_q = 32'h20000801;
            32'h80002000: pt_q = pte0;
            32'h80002004: pt_q = pte1;
            32'h80002008: pt_q = pte2;
            default: pt_q = 0;
        endcase
    end
    // One nonzero M instruction per fetch window keeps assembly legible.
    // The second user instruction tests a younger lane that must be held.
    always @* begin
        code = 0;
        case (ipa)
            32'h80000000: code[31:0] = 32'h800800b7; // lui x1,0x80080
            32'h80000004: code[31:0] = 32'h00108093; // addi x1,x1,1
            32'h80000008: code[31:0] = 32'h18009073; // csrw satp,x1
            32'h8000000c: code[31:0] = 32'h00401137; // lui x2,0x401
            32'h80000010: code[31:0] = 32'hffe10113; // addi x2,x2,-2
            32'h80000014: code[31:0] = 32'h34111073; // csrw mepc,x2
            32'h80000018: code[31:0] = 32'h004021b7; // lui x3,0x402
            32'h8000001c: code[31:0] = 32'h00000213; // li x4,0
            32'h80000020: code[31:0] = 32'h30200073; // mret
            32'h80100ffe: code[15:0] = 16'h0213;     // li x4,42 (low)
            32'h80300000: code[15:0] = 16'h02a0;     // li x4,42 (high)
            32'h80300002: begin
                code[31:0] = 32'h00120213;           // addi x4,x4,1
                code[63:32] = mode==1 ? 32'h0041a023 : 32'h0001a203;
            end
            32'h80300006: code[31:0] = mode==1 ? 32'h0041a023 : 32'h0001a203;
            default: code=0;
        endcase
    end
    always @(posedge clk) if (pt_write) begin
        if (!walking || !stall || !refill) $fatal(1,"bad PTE handshake");
        writes=writes+1;
        case (pt_addr)
            32'h80002000: pte0 <= pt_data;
            32'h80002004: pte1 <= pt_data;
            default: $fatal(1,"modified a denied data or invalid PTE");
        endcase
    end
    task tick;
        begin #4; clk=1; #1; clk=0; #5; end
    endtask
    initial begin
        for (mode=0; mode<=2; mode=mode+1) begin
            reset=1;
            writes=0;
            pte0=32'h2004001b; // U RX, no A
            pte1=mode==0 ? 0 : 32'h200c001b;
            pte2=mode==1 ? 32'h20100013 : 32'h20100007; // U RO or S RW
            tick;
            reset=0;
            #1;
            for (n=0; n<60 && !trap; n=n+1) begin
                if (strobes !== 0 || txvalid !== 0) $fatal(1,"memory side effect");
                tick;
            end
            if (trap!==1 || privilege!==0 || satp!==32'h80080001 || strobes!==0 ||
                retired!==0 || txvalid!==0) $fatal(1,"missing precise user trap");
            if (mode==0) begin
                if (reason!==12 || pc!==32'h00400ffe || bad!==32'h00401000 ||
                    dut.cpu.x[4]!==0 || writes!=1) $fatal(1,"bad split fault");
            end else if (reason!==(mode==1 ? 15 : 13) || pc!==32'h00401006 ||
                         bad!==32'h00402000 || dut.cpu.x[4]!==43 || writes!=2)
                $fatal(1,"bad data fault or lost older retirement");
            tick;
            if (privilege!==3 || dut.cpu.control.mepc!==
                (mode==0 ? 32'h00400ffe : 32'h00401006)) $fatal(1,"bad M trap entry");
        end
        $display("PASS split instruction fault, noncontiguous fetch, read-only store and supervisor load");
        $finish;
    end
endmodule
`default_nettype wire
