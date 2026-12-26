`timescale 1ns/1ps
`default_nettype none

module tb_m4_atomic;
    reg clk = 0, reset = 1, commit = 0, clear = 0;
    reg [31:0] insn = 0;
    reg [63:0] base = 0, pa = 0;
    localparam [63:0] DATA = 64'hfedcba9876543210;
    localparam [63:0] PA = 64'h123456781000;
    wire supported, misaligned, access_mem, writing, ignore_store, we_gpr;
    wire [7:0] mask;
    wire [63:0] write_data, result;
    wire [4:0] rd;
    m4_atomic dut (
        .clk(clk), .reset(reset), .insn(insn), .base(base), .value(DATA),
        .pa(pa), .read_data(DATA), .commit(commit), .clear(clear),
        .supported(supported), .misaligned(misaligned), .access_mem(access_mem),
        .writing(writing), .ignore_store(ignore_store), .mask(mask),
        .write_data(write_data), .we_gpr(we_gpr), .rd(rd), .result(result)
    );

    // Rt = 1, Rn = 2 and store-exclusive status Ws = 3.
    localparam [31:0] LX = 32'hc85f7c41, LA = 32'h885ffc41,
                      SX = 32'hc8037c41, SR = 32'h8803fc41,
                      LDAR = 32'hc8dffc41, STLR = 32'h889ffc41;
    integer n = 0, imm;
    task check;
        input ok;
        begin
            n = n + 1;
            if (ok !== 1'b1) begin
                $display("FAIL check %0d insn=%h VA=%h PA=%h", n, insn, base, pa);
`ifdef __ICARUS__
                $finish_and_return(1);
`endif
                $finish;
            end
        end
    endtask
    task tick;
        begin #2 clk = 1; #2 clk = 0; #1; end
    endtask
    task attempt;
        input [31:0] op;
        input fail, retire;
        begin
            insn = op; commit = retire; #1;
            check(supported && access_mem && writing && !misaligned);
            check(we_gpr && rd == 3 && ignore_store == fail && result == fail);
            check(mask == (op[30] ? 8'hff : base[2] ? 8'hf0 : 8'h0f));
            check(write_data == (op[30] ? DATA : base[2] ?
                  64'h7654321000000000 : 64'h0000000076543210));
            tick;
        end
    endtask

    initial begin
        tick; reset = 0;
        base = 64'h1000; pa = PA;
        attempt(SX, 1, 1);
        insn = LX; commit = 0; tick;
        attempt(SX, 1, 1); // stalled load never reserved
        insn = LX; tick;
        check(supported && access_mem && !writing && we_gpr && rd == 1 && result == DATA);
        base = 64'h9000; // another mapping of the same physical word
        attempt(SX, 0, 0);
        attempt(SX, 0, 1); // stalled store did not consume the reservation
        attempt(SX, 1, 1);
        insn = LX; tick; pa = PA + 64'h1_00000000;
        attempt(SX, 1, 1); // upper physical tag mismatch
        pa = PA;
        attempt(SX, 1, 1); // failed store also consumes the reservation
        insn = LX; tick;
        attempt(SR, 1, 1); // different width

        base = 64'h1004; insn = LA; tick;
        check(result == 64'hfedcba98 && !misaligned && mask == 0);
        attempt(SR, 0, 1);
        insn = LA; tick; base = 64'h1000;
        attempt(SR, 1, 1); // different 32-bit lane
        insn = LA; tick; check(result == 64'h76543210);
        attempt(SR, 0, 1);
        insn = LDAR; tick; check(supported && we_gpr && !writing && result == DATA);
        attempt(SX, 1, 1); // LDAR does not reserve
        insn = LX; tick;
        insn = STLR; tick;
        check(supported && !we_gpr && writing && !ignore_store && mask == 8'h0f);
        attempt(SX, 1, 1);
        insn = LX; tick;
        clear = 1; commit = 0; tick; clear = 0;
        attempt(SX, 1, 1);
        for (imm = 0; imm < 16; imm = imm+1) begin
            insn = LX; tick;
            insn = 32'hd503305f | (imm << 8); tick;
            check(supported && !access_mem && !we_gpr && !ignore_store);
            attempt(SX, 1, 1);
        end
        insn = LX; tick; reset = 1; tick; reset = 0;
        attempt(SX, 1, 1);
        commit = 0;
        base = 4; insn = LX; #1; check(misaligned);
        base = 2; insn = SR; #1; check(misaligned);
        base = 0;
        insn = 32'hc85fffff; #1; check(supported && !we_gpr); // LDAXR XZR,[SP]
        insn = 32'hc81fffe1; #1; check(supported && !we_gpr); // STLXR WZR,X1,[SP]
        insn = 32'hc89fffff; #1; check(supported && write_data == 0); // STLR XZR,[SP]
        insn = 32'hc8017c41; #1; check(!supported); // status aliases data
        insn = 32'hc8027c41; #1; check(!supported); // status aliases base
        insn = 32'h085f7c41; #1; check(!supported); // LDXRB
        insn = 32'hd5033f9f; #1; check(!supported); // DSB
        $display("PASS m4_atomic %0d checks", n);
        $finish;
    end
endmodule

`default_nettype wire
