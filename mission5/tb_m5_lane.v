`timescale 1ns/1ps
`default_nettype none

// iverilog -g2005 -Wall -s tb_m5_lane -o lane.vvp m5_lane.v tb_m5_lane.v
// vvp lane.vvp
module tb_m5_lane;
    reg [31:0] insn, pc, a, b, rdata;
    wire legal, we, branch, taken, memory, store, misaligned;
    wire [31:0] result, target, addr, wdata, load_data;
    wire [3:0] mask;
    m5_lane dut (
        .insn(insn), .pc(pc), .a(a), .b(b), .legal(legal), .we(we),
        .result(result), .branch(branch), .taken(taken), .target(target),
        .memory(memory), .store(store), .addr(addr), .mask(mask),
        .wdata(wdata), .misaligned(misaligned), .rdata(rdata), .load_data(load_data)
    );
    integer checks = 0;
    task check;
        input ok;
        begin
            checks = checks + 1;
            if (ok !== 1'b1) begin
                $display("FAIL %d insn=%h a=%h b=%h result=%h target=%h addr=%h mask=%h data=%h",
                         checks, insn, a, b, result, target, addr, mask, load_data);
                $finish_and_return(1);
            end
        end
    endtask
    task alu;
        input [31:0] code, expected;
        begin
            insn = code;
            #1;
            check(legal && we && result == expected && !memory && !branch);
        end
    endtask
    task reject;
        input [31:0] code;
        begin
            insn = code;
            #1;
            check({legal,we,branch,taken,memory,store,misaligned,mask} == 0);
        end
    endtask
    task conditional;
        input [2:0] fn;
        input expected;
        begin
            // Branch x1, x2, -8. Negate the condition by toggling bit 12.
            insn = 32'hfe208ce3 | (fn << 12);
            #1;
            check(legal && branch && !we && target == pc - 8 && taken == expected);
            insn[12] = 1;
            #1;
            check(legal && branch && !we && target == pc - 8 && taken != expected);
        end
    endtask
    task read_at;
        input [2:0] fn;
        input [31:0] position, expected;
        input fault;
        begin
            // Load at -4(x1), leaving the low address bits unchanged.
            a = 32'h1004 + position;
            insn = {12'hffc, 5'd1, fn, 5'd3, 7'h03};
            #1;
            check(legal && we && memory && !store && result == 0 && mask == 0 &&
                  addr == 32'h1000 + position && misaligned == fault && load_data == expected);
        end
    endtask
    task write_at;
        input [2:0] fn;
        input [31:0] position;
        input [3:0] expected;
        begin
            // Store at -32(x1) tests the S-immediate split.
            a = 32'h1020 + position;
            insn = {7'h7f, 5'd2, 5'd1, fn, 5'b0, 7'h23};
            #1;
            check(legal && !we && memory && store && addr == 32'h1000 + position &&
                  misaligned == (expected == 0) && mask == expected &&
                  (misaligned || wdata == b << (8 * position)));
        end
    endtask

    integer i;
    initial begin
        pc = 32'h1000;
        a = 32'h80000001;
        b = 33; // The register shift amount wraps to one.
        rdata = 32'h80ff7f81;
        alu(32'h002081b3, 32'h80000022);  // ADD
        alu(32'h402081b3, 32'h7fffffe0);  // SUB
        alu(32'h002091b3, 2);             // SLL
        alu(32'h0020a1b3, 1);             // SLT
        alu(32'h0020b1b3, 0);             // SLTU
        alu(32'h0020c1b3, 32'h80000020);  // XOR
        alu(32'h0020d1b3, 32'h40000000);  // SRL
        alu(32'h4020d1b3, 32'hc0000000);  // SRA
        alu(32'h0020e1b3, 32'h80000021);  // OR
        alu(32'h0020f1b3, 1);             // AND
        alu(32'hfff08193, 32'h80000000);  // ADDI -1
        alu(32'h01f09193, 32'h80000000);  // SLLI 31
        alu(32'hfff0a193, 1);             // SLTI -1
        alu(32'hfff0b193, 1);             // SLTIU -1
        alu(32'hfff0c193, 32'h7ffffffe);  // XORI
        alu(32'h01f0d193, 1);             // SRLI
        alu(32'h41f0d193, 32'hffffffff);  // SRAI
        alu(32'hfff0e193, 32'hffffffff);  // ORI
        alu(32'h0030f193, 1);             // ANDI
        alu(32'hfedcb1b7, 32'hfedcb000);  // LUI
        alu(32'hfffff197, 0);             // AUIPC -1 page
        conditional(0, 0);
        conditional(4, 1);
        conditional(6, 0);
        b = a;
        conditional(0, 1);
        insn = 32'hffdff1ef; #1; // JAL x3, -4
        check(legal && we && branch && taken && target == pc - 4 && result == pc + 4);
        a = 32'h0020;
        insn = 32'hfff081e7; #1; // JALR x3, -1(x1)
        check(legal && we && branch && taken && target == 30 && result == pc + 4);
        insn = 32'h0000006f; #1;
        check(legal && !we && taken && target == pc);
        insn = 32'h00000013; #1;
        check(legal && !we && !branch);

        read_at(0, 0, 32'hffffff81, 0);
        read_at(0, 1, 127, 0);
        read_at(4, 2, 255, 0);
        read_at(4, 3, 128, 0);
        read_at(1, 2, 32'hffff80ff, 0);
        read_at(5, 2, 32'h80ff, 0);
        read_at(1, 1, 0, 1);
        read_at(5, 3, 0, 1);
        read_at(2, 0, rdata, 0);
        read_at(2, 2, 0, 1);
        insn[11:7] = 0; #1;
        check(legal && memory && !we && misaligned); // x0 still accesses memory
        b = 32'h12345678;
        for (i = 0; i < 4; i = i + 1) begin
            write_at(0, i, 1 << i);
            write_at(1, i, i[0] ? 0 : 3 << i);
            write_at(2, i, i == 0 ? 15 : 0);
        end

        reject(32'h022081b3); // M
        reject(32'h0020a1af); // A
        reject(32'h00000073); // SYSTEM
        reject(32'h0000000f); // FENCE
        reject(32'h40109193); // reserved SLLI
        reject(32'h0210d193); // RV64-only shift amount
        reject(32'h4020c1b3); // reserved register operation
        reject(32'h0020a163); // reserved branch
        reject(32'h000091e7); // reserved JALR
        reject(32'h0000b183); // LD
        reject(32'h0020b023); // SD
        $display("PASS m5_lane %0d checks", checks);
        $finish;
    end
endmodule

`default_nettype wire
