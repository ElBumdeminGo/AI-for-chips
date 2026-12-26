`timescale 1ns/1ps
`default_nettype none
// RV32IMAC, M/S/U, single hart. Four in-order slots with integer forwarding.
// The board supplies independent SRAM ports. Only slot zero may touch I/O.
module m6_rv32 (
    input wire clk, reset,
    input wire [2:0] width,
    input wire [31:0] dtb,
    output reg [31:0] pc,
    output wire [31:0] ipa,
    input wire [127:0] code,
    output wire [127:0] dpa, wdata,
    output wire [15:0] mask,
    output wire valid,
    input wire [127:0] rdata,
    input wire [3:0] ram,
    input wire io, fetch_ok,
    output wire [31:0] pt_addr, pt_data,
    input wire [31:0] pt_q,
    output wire pt_write, walking, refill,
    input wire [63:0] ticks,
    input wire timer_irq, software_irq,
    output wire [2:0] retired,
    output wire trap, stall,
    output wire [1:0] privilege,
    output wire [31:0] reason, bad, satp
);
    reg [31:0] x [0:31];
    reg split;
    reg [15:0] halfword;
    wire [31:0] iva = split ? pc + 2 : pc;
    wire [127:0] window = split ? {code[111:0],halfword} : code;
    wire [3:0] dp, da, miss;
    wire [127:0] dva;
    wire [3:0] stores;
    wire i_page, i_access, i_wait, hold, flush, mxr, sum;
    wire [1:0] data_priv;
    wire csr, pending, returning, wfi, sfence, machine;
    wire [31:0] interrupt_code, handler, return_pc, csr_value, status;
    wire amo, amo_write;
    wire [31:0] amo_result, amo_data, math_value;
    wire [31:0] p0 = pc;
    wire [4:0] off0 = 0;

    // Slot 0
    wire [31:0] raw0 = window[off0*8+:32];
    wire short0 = raw0[1:0] != 3;
    wire [31:0] expanded0;
    m6_rvc unpack0(raw0[15:0],expanded0);
    wire [31:0] i0 = short0 ? expanded0 : raw0;
    wire [4:0] off1 = off0 + (short0 ? 5'd2 : 5'd4);
    wire [31:0] p1 = pc + {27'd0,off1};
    wire [4:0] rs0 = i0[19:15], rt0 = i0[24:20], rd0 = i0[11:7];
    wire [31:0] a0 = rs0 == 0 ? 0 : x[rs0];
    wire [31:0] b0 = rt0 == 0 ? 0 : x[rt0];
    wire legal0, wr0, br0, take0, mem0, st0, mis0;
    wire [31:0] alu0, target0, addr0, value0, load0;
    wire [3:0] mask0;
    wire [31:0] pa0 = dpa[0+:32];
    m6_lane slot0(short0,i0,p0,a0,b0,legal0,wr0,alu0,br0,take0,target0,
                  mem0,st0,addr0,mask0,value0,mis0,rdata[0+:32],load0);
    assign dva[0+:32] = amo ? a0 : addr0;
    assign stores[0] = amo ? i0[31:27] != 2 : st0;

    // Slot 1
    wire [31:0] raw1 = window[off1*8+:32];
    wire short1 = raw1[1:0] != 3;
    wire [31:0] expanded1;
    m6_rvc unpack1(raw1[15:0],expanded1);
    wire [31:0] i1 = short1 ? expanded1 : raw1;
    wire [4:0] off2 = off1 + (short1 ? 5'd2 : 5'd4);
    wire [31:0] p2 = pc + {27'd0,off2};
    wire [4:0] rs1 = i1[19:15], rt1 = i1[24:20], rd1 = i1[11:7];
    wire [31:0] a1 = rs1 == 0 ? 0 : wr0 && rd0 == rs1 ? alu0 : x[rs1];
    wire [31:0] b1 = rt1 == 0 ? 0 : wr0 && rd0 == rt1 ? alu0 : x[rt1];
    wire legal1, wr1, br1, take1, mem1, st1, mis1;
    wire [31:0] alu1, target1, addr1, value1, load1;
    wire [3:0] mask1;
    wire [31:0] pa1 = dpa[32+:32];
    m6_lane slot1(short1,i1,p1,a1,b1,legal1,wr1,alu1,br1,take1,target1,
                  mem1,st1,addr1,mask1,value1,mis1,rdata[32+:32],load1);
    assign dva[32+:32] = addr1;
    assign stores[1] = st1;

    // Slot 2
    wire [31:0] raw2 = window[off2*8+:32];
    wire short2 = raw2[1:0] != 3;
    wire [31:0] expanded2;
    m6_rvc unpack2(raw2[15:0],expanded2);
    wire [31:0] i2 = short2 ? expanded2 : raw2;
    wire [4:0] off3 = off2 + (short2 ? 5'd2 : 5'd4);
    wire [31:0] p3 = pc + {27'd0,off3};
    wire [4:0] rs2 = i2[19:15], rt2 = i2[24:20], rd2 = i2[11:7];
    wire [31:0] a2 = rs2 == 0 ? 0 : wr1 && rd1 == rs2 ? alu1 : wr0 && rd0 == rs2 ? alu0 : x[rs2];
    wire [31:0] b2 = rt2 == 0 ? 0 : wr1 && rd1 == rt2 ? alu1 : wr0 && rd0 == rt2 ? alu0 : x[rt2];
    wire legal2, wr2, br2, take2, mem2, st2, mis2;
    wire [31:0] alu2, target2, addr2, value2, load2;
    wire [3:0] mask2;
    wire [31:0] pa2 = dpa[64+:32];
    m6_lane slot2(short2,i2,p2,a2,b2,legal2,wr2,alu2,br2,take2,target2,
                  mem2,st2,addr2,mask2,value2,mis2,rdata[64+:32],load2);
    assign dva[64+:32] = addr2;
    assign stores[2] = st2;

    // Slot 3
    wire [31:0] raw3 = window[off3*8+:32];
    wire short3 = raw3[1:0] != 3;
    wire [31:0] expanded3;
    m6_rvc unpack3(raw3[15:0],expanded3);
    wire [31:0] i3 = short3 ? expanded3 : raw3;
    wire [4:0] off4 = off3 + (short3 ? 5'd2 : 5'd4);
    wire [31:0] p4 = pc + {27'd0,off4};
    wire [4:0] rs3 = i3[19:15], rt3 = i3[24:20], rd3 = i3[11:7];
    wire [31:0] a3 = rs3 == 0 ? 0 : wr2 && rd2 == rs3 ? alu2 : wr1 && rd1 == rs3 ? alu1 : wr0 && rd0 == rs3 ? alu0 : x[rs3];
    wire [31:0] b3 = rt3 == 0 ? 0 : wr2 && rd2 == rt3 ? alu2 : wr1 && rd1 == rt3 ? alu1 : wr0 && rd0 == rt3 ? alu0 : x[rt3];
    wire legal3, wr3, br3, take3, mem3, st3, mis3;
    wire [31:0] alu3, target3, addr3, value3, load3;
    wire [3:0] mask3;
    wire [31:0] pa3 = dpa[96+:32];
    m6_lane slot3(short3,i3,p3,a3,b3,legal3,wr3,alu3,br3,take3,target3,
                  mem3,st3,addr3,mask3,value3,mis3,rdata[96+:32],load3);
    assign dva[96+:32] = addr3;
    assign stores[3] = st3;
    wire fetch_fault = i_page || i_access || (!i_wait && !fetch_ok);
    wire boundary = !split && pc[11:0] == 12'hffe && !short0;
    wire math_op = i0[6:0] == 7'h33 && i0[31:25] == 1;
    wire fence = i0[6:0] == 7'h0f && i0[14:13] == 0;
    wire ecall = i0 == 32'h00000073;
    wire ebreak = i0 == 32'h00100073;
    wire unsupported = !(legal0 || math_op || amo || csr || fence || wfi ||
                         returning || sfence || ecall || ebreak);
    wire bad_align = mis0 || (amo && |a0[1:0]);
    wire access = amo || mem0;
    wire need_data = access && !fetch_fault && !boundary && !bad_align;
    wire data_fault = access && (da[0] || (!ram[0] && (!io || amo)));
    m6_mmu mmu(
        .clk(clk), .reset(reset), .flush(flush), .interrupt(pending),
        .satp(satp), .privilege(privilege), .data_priv(data_priv), .sum(sum), .mxr(mxr),
        .iva(iva), .ipa(ipa), .i_page(i_page), .i_access(i_access), .i_wait(i_wait),
        .dva(dva), .store(stores), .need_data(need_data), .dpa(dpa),
        .d_page(dp), .d_access(da), .d_miss(miss), .stall(hold),
        .pt_addr(pt_addr), .pt_data(pt_data), .pt_q(pt_q), .pt_write(pt_write),
        .walking(walking), .refill(refill)
    );
    // Never execute the first half of a split instruction in isolation.
    // A fault in the second half reports its VA with EPC still at the first.
    wire capture = !hold && !pending && !fetch_fault && boundary;
    assign stall = hold || capture;
    assign trap = !reset && !stall && (pending || fetch_fault || unsupported ||
                  ebreak || ecall || bad_align || (access && dp[0]) || data_fault);
    assign reason = pending ? interrupt_code :
        fetch_fault ? (i_page ? 32'd12 : 32'd1) : unsupported ? 32'd2 :
        ebreak ? 32'd3 : ecall ? 32'd8 + {30'd0,privilege} :
        bad_align ? (stores[0] ? 32'd6 : 32'd4) :
        dp[0] ? (stores[0] ? 32'd15 : 32'd13) : stores[0] ? 32'd7 : 32'd5;
    assign bad = pending ? 0 : fetch_fault ? iva :
        unsupported ? (short0 ? {16'd0,raw0[15:0]} : i0) :
        ebreak ? pc : access ? dva[31:0] : 0;

    m6_csr control(
        .clk(clk), .reset(reset), .pc(pc), .insn(i0), .rs1(a0), .stall(stall),
        .ticks(ticks), .timer_irq(timer_irq), .software_irq(software_irq),
        .retired(retired), .trap(trap), .reason(reason), .bad(bad),
        .pending(pending), .interrupt_code(interrupt_code), .handler(handler),
        .csr_valid(csr), .returning(returning), .wait_hint(wfi), .read_value(csr_value),
        .return_pc(return_pc), .machine(machine), .privilege(privilege),
        .data_priv(data_priv), .satp(satp), .status(status), .sfence(sfence),
        .flush(flush), .sum(sum), .mxr(mxr)
    );
    wire go0 = !reset && !stall && !trap;
    wire bundle = legal0 && !split && (!mem0 || ram[0]);
    // Younger slots retire only a contiguous fault-free prefix. A load RAW
    // dependency waits one cycle. All conflicting store addresses are physical.

    wire uses_a1 = !(i1[6:0]==7'h37 || i1[6:0]==7'h17 || i1[6:0]==7'h6f);
    wire uses_b1 = st1 || i1[6:0]==7'h33 || i1[6:0]==7'h63;
    wire go1 = go0 && !take0 && bundle && width > 1 && legal1 && !mis1 &&
        ({1'b0,pc[11:0]} + {8'd0,off2} <= 13'd4096) &&
        !(mem0 && wr0 && ((uses_a1 && rd0 == rs1) || (uses_b1 && rd0 == rt1))) &&
        !(st0 && (pa0[31:12] == ipa[31:12] || (mem1 && pa0[31:2] == pa1[31:2]))) &&
        (!mem1 || (ram[1] && !miss[1] && !dp[1] && !da[1]));
    wire uses_a2 = !(i2[6:0]==7'h37 || i2[6:0]==7'h17 || i2[6:0]==7'h6f);
    wire uses_b2 = st2 || i2[6:0]==7'h33 || i2[6:0]==7'h63;
    wire go2 = go1 && !take1 && bundle && width > 2 && legal2 && !mis2 &&
        ({1'b0,pc[11:0]} + {8'd0,off3} <= 13'd4096) &&
        !(mem0 && wr0 && ((uses_a2 && rd0 == rs2) || (uses_b2 && rd0 == rt2))) &&
        !(st0 && (pa0[31:12] == ipa[31:12] || (mem2 && pa0[31:2] == pa2[31:2]))) &&
        !(mem1 && wr1 && ((uses_a2 && rd1 == rs2) || (uses_b2 && rd1 == rt2))) &&
        !(st1 && (pa1[31:12] == ipa[31:12] || (mem2 && pa1[31:2] == pa2[31:2]))) &&
        (!mem2 || (ram[2] && !miss[2] && !dp[2] && !da[2]));
    wire uses_a3 = !(i3[6:0]==7'h37 || i3[6:0]==7'h17 || i3[6:0]==7'h6f);
    wire uses_b3 = st3 || i3[6:0]==7'h33 || i3[6:0]==7'h63;
    wire go3 = go2 && !take2 && bundle && width > 3 && legal3 && !mis3 &&
        ({1'b0,pc[11:0]} + {8'd0,off4} <= 13'd4096) &&
        !(mem0 && wr0 && ((uses_a3 && rd0 == rs3) || (uses_b3 && rd0 == rt3))) &&
        !(st0 && (pa0[31:12] == ipa[31:12] || (mem3 && pa0[31:2] == pa3[31:2]))) &&
        !(mem1 && wr1 && ((uses_a3 && rd1 == rs3) || (uses_b3 && rd1 == rt3))) &&
        !(st1 && (pa1[31:12] == ipa[31:12] || (mem3 && pa1[31:2] == pa3[31:2]))) &&
        !(mem2 && wr2 && ((uses_a3 && rd2 == rs3) || (uses_b3 && rd2 == rt3))) &&
        !(st2 && (pa2[31:12] == ipa[31:12] || (mem3 && pa2[31:2] == pa3[31:2]))) &&
        (!mem3 || (ram[3] && !miss[3] && !dp[3] && !da[3]));
    assign retired = go3 ? 4 : go2 ? 3 : go1 ? 2 : go0 ? 1 : 0;
    assign valid = go0 && access;
    assign mask = {go3 ? mask3 : 4'd0, go2 ? mask2 : 4'd0, go1 ? mask1 : 4'd0,
                   !valid ? 4'd0 : amo ? {4{amo_write}} : mask0};
    assign wdata = {value3,value2,value1,amo ? amo_data : value0};
    m6_math arithmetic(i0[14:12],a0,b0,math_value);
    m6_amo atomics(
        .clk(clk), .reset(reset), .clear(trap || pt_write || (go0 && (returning || flush ||
            st0 || (go1 && st1) || (go2 && st2) || (go3 && st3)))),
        .commit(go0), .insn(i0), .addr(pa0), .data(b0), .old(rdata[31:0]), .legal(amo),
        .writing(amo_write), .next(amo_data), .result(amo_result)
    );
    wire [31:0] result0 = amo ? amo_result : math_op ? math_value : csr ? csr_value :
                          mem0 ? load0 : alu0;
    always @(posedge clk) begin
        if (reset) begin
            pc <= 32'h80000000;
            x[10] <= 0;
            x[11] <= dtb;
            split <= 0;
            halfword <= 0;
        end else if (trap) begin
            pc <= handler;
            split <= 0;
        end else if (capture) begin
            halfword <= raw0[15:0];
            split <= 1;
        end else if (go0) begin
            split <= 0;
            pc <= returning ? return_pc : go3 ? (take3 ? target3 : p4) :
                  go2 ? (take2 ? target2 : p3) : go1 ? (take1 ? target1 : p2) :
                  take0 ? target0 : p1;
            // Later nonblocking assignments win for same-register writes.
            if (rd0 != 0 && (wr0 || amo || math_op || csr)) x[rd0] <= result0;
            if (go1 && wr1) x[rd1] <= mem1 ? load1 : alu1;
            if (go2 && wr2) x[rd2] <= mem2 ? load2 : alu2;
            if (go3 && wr3) x[rd3] <= mem3 ? load3 : alu3;
        end
    end
endmodule
`default_nettype wire
