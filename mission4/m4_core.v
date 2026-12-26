// Two in-order issue lanes, one memory port, one control transfer per pair.
// An entire pair is held until its memory operation completes. Faults and
// HLT are always handled alone at the head, after any older retirement.
`timescale 1ns/1ps
`default_nettype none
module m4_core #(
    parameter DUAL = 1, PREDICT = 1, BYPASS = 1, SYSTEM = 1,
    parameter [63:0] RESET_PC = 0
) (
    input wire clk, reset,
    input wire irq, empty,
    input wire [5:0] i_fsc, d_fsc,
    input wire [63:0] d_pa,
    output wire ignore_store,
    output wire mmu_on, user, flush, invalidate_i,
    output wire [63:0] ttbr,
    output wire [127:0] debug_v,
    output wire [4:0] fpsr,
    output wire i_valid,
    output wire [63:0] i_addr,
    input wire i_ready,
    input wire [63:0] i_data,
    output wire d_valid,
    output wire [63:0] d_addr,
    output wire [7:0] d_mask,
    output wire [63:0] d_wdata,
    input wire d_ready,
    input wire [63:0] d_data,
    output reg stopped,
    output reg [2:0] cause,
    output reg [63:0] stop_pc,
    output wire [1:0] retired,
    output wire [63:0] pc0, pc1,
    output wire branch_commit, redirect,
    input wire [4:0] debug_index,
    output wire [63:0] debug_value,
    output reg [3:0] nzcv
);
    reg [63:0] regs [0:31]; // entry 31 holds SP. Each decoder handles ZR.
    assign debug_value = regs[debug_index];
    wire valid0, valid1;
    wire [5:0] fsc0, fsc1;
    wire [63:0] next0, next1, corrected_pc, train_pc, train_target;
    wire train_taken;
    wire [31:0] insn0, insn1;
    m4_fetch #(.PREDICT(PREDICT), .RESET_PC(RESET_PC)) frontend (
        .clk(clk), .reset(reset), .stopped(stopped),
        .i_valid(i_valid), .i_addr(i_addr), .i_data(i_data), .i_ready(i_ready),
        .i_fsc(i_fsc), .fsc0(fsc0), .fsc1(fsc1),
        .valid0(valid0), .valid1(valid1), .pc0(pc0), .pc1(pc1),
        .next0(next0), .next1(next1), .insn0(insn0), .insn1(insn1),
        .consumed(retired), .redirect(redirect), .corrected_pc(corrected_pc),
        .train(branch_commit), .train_pc(train_pc),
        .train_target(train_target), .train_taken(train_taken)
    );

    wire [4:0] ra0, rb0, rc0, rd0, ra1, rb1, rc1, rd1;
    wire we0, fw0, br0, taken0, mem0, store0, bad0, halt0;
    wire we1, fw1, br1, taken1, mem1, store1, bad1, halt1;
    wire ua1, ub1, uc1, fr1;
    wire [63:0] res0, tgt0, addr0, val0, res1, tgt1, addr1, val1;
    wire [3:0] flags0, flags1;
    wire [1:0] size0, size1;
    m4_execute lane0 (
        .insn(insn0), .pc(pc0), .a(regs[ra0]), .b(regs[rb0]), .c(regs[rc0]),
        .nzcv(nzcv), .ra(ra0), .rb(rb0), .rc(rc0), .rd(rd0),
        .we(we0), .flags_write(fw0), .flags_out(flags0), .result(res0),
        .branch(br0), .taken(taken0), .target(tgt0),
        .memory(mem0), .store(store0), .size(size0), .address(addr0),
        .store_value(val0), .illegal(bad0), .halt(halt0)
    );

    // Same-cycle forwarding is deliberately switchable. Loading data via
    // the cache and then using it in lane 1 is never allowed in one cycle.
    wire fwd = BYPASS && we0 && !mem0;
    wire [63:0] a1 = (fwd && rd0 == ra1) ? res0 : regs[ra1];
    wire [63:0] b1 = (fwd && rd0 == rb1) ? res0 : regs[rb1];
    wire [63:0] c1 = (fwd && rd0 == rc1) ? res0 : regs[rc1];
    m4_execute lane1 (
        .insn(insn1), .pc(pc1), .a(a1), .b(b1), .c(c1),
        .nzcv((BYPASS && fw0) ? flags0 : nzcv),
        .ra(ra1), .rb(rb1), .rc(rc1), .rd(rd1),
        .use_a(ua1), .use_b(ub1), .use_c(uc1), .flags_read(fr1),
        .we(we1), .flags_write(fw1), .flags_out(flags1), .result(res1),
        .branch(br1), .taken(taken1), .target(tgt1),
        .memory(mem1), .store(store1), .size(size1), .address(addr1),
        .store_value(val1), .illegal(bad1), .halt(halt1)
    );
    function unaligned;
        input [1:0] width;
        input [2:0] position;
        begin
            case (width)
                0: unaligned = 0;
                1: unaligned = position[0];
                2: unaligned = |position[1:0];
                default: unaligned = |position;
            endcase
        end
    endfunction
    wire align0 = mem0 && unaligned(size0, addr0[2:0]);
    wire align1 = mem1 && unaligned(size1, addr1[2:0]);
    wire fetch_fault0 = (|pc0[1:0]) || (br0 && taken0 && (|tgt0[1:0]));
    wire fetch_fault1 = (|pc1[1:0]) || (br1 && taken1 && (|tgt1[1:0]));
    // Multi-cycle arithmetic enters alone at the queue head. Lane 1's
    // normal decoder rejects it, so a younger math op waits for lane 0.
    wire math0, math_ready;
    wire [63:0] math_result;
    wire [4:0] acc = insn0[14:10];
    wire vec, v_ready, v_we, v_mem, v_align, allow_fp;
    wire [63:0] v_result, v_addr, v_data;
    wire [7:0] v_mask;
    wire sys, svc, sys_ready, irq_pending, sys_we, control, swap_sp, set_flags;
    wire [63:0] sys_result, sys_target, next_sp;
    wire [3:0] next_flags;
    wire fp_access = (vec || (insn0 & 32'hffdfffe0) == 32'hd51b4400) && !allow_fp;
    wire atomic, a_align, a_mem, a_write, a_ignore, a_we;
    wire [7:0] a_mask;
    wire [63:0] a_value, a_result;
    wire [4:0] a_rd;
    wire illegal = (bad0 && !math0 && !vec && !sys && !atomic && !svc) || fp_access;
    wire fault0 = illegal || svc || halt0 || align0 || v_align || a_align || fetch_fault0 || |fsc0;
    wire fault1 = bad1 || halt1 || align1 || fetch_fault1 || |fsc1;
    wire raw = we0 && ((ua1 && rd0 == ra1) || (ub1 && rd0 == rb1) ||
                       (uc1 && rd0 == rc1));
    wire interlock = (raw && !fwd) || (!BYPASS && fw0 && fr1);
    wire pair_ok = DUAL && valid1 && !fault1 && !br0 && !math0 && !vec && !sys && !atomic &&
                   !interlock && !(mmu_on && mem1) &&
                   !(mem0 && mem1) && next0 == pc0 + 64'd4;
    wire active = valid0 && !reset && !stopped;
    // Once an instruction starts, an interrupt must wait through the last
    // memory beat or arithmetic cycle. WFI wakes on a pending interrupt.
    reg busy;
    wire interrupt = active && !busy && irq_pending;
    wire execute = active && !fault0 && !interrupt;
    wire [63:0] rt = insn0[4:0] == 31 ? 64'b0 : regs[insn0[4:0]];
    wire msr_fpsr = (insn0 & 32'hffffffe0) == 32'hd51b4420;
    m4_vector simd (
        .clk(clk), .reset(reset), .valid(execute && vec), .insn(insn0),
        .gpr(msr_fpsr ? rt : regs[ra0]), .debug_index(debug_index),
        .supported(vec), .ready(v_ready), .we_gpr(v_we), .result(v_result),
        .debug_value(debug_v), .fpsr(fpsr), .mem_ready(d_ready),
        .mem_rdata(d_data), .mem_valid(v_mem), .mem_addr(v_addr),
        .mem_mask(v_mask), .mem_wdata(v_data), .misaligned(v_align)
    );
    m4_math math (
        .clk(clk), .reset(reset), .valid(execute && math0), .insn(insn0),
        .a(ra0 == 31 ? 64'b0 : regs[ra0]), .b(rb0 == 31 ? 64'b0 : regs[rb0]),
        .acc(acc == 31 ? 64'b0 : regs[acc]), .supported(math0),
        .ready(math_ready), .result(math_result)
    );

    // The D interface transports aligned 64-bit words. Lane placement is
    // little endian, and an all-zero strobe denotes a read.
    wire [63:0] address = atomic ? regs[ra0] : vec ? v_addr : mem0 ? addr0 : addr1;
    wire [63:0] value = mem0 ? val0 : val1;
    wire [1:0] size = mem0 ? size0 : size1;
    wire store = mem0 ? store0 : store1;
    wire [5:0] shift = {address[2:0], 3'b000};
    wire [7:0] mask = size == 0 ? 8'h01 : size == 1 ? 8'h03 :
                       size == 2 ? 8'h0f : 8'hff;
    assign d_valid = v_mem || (execute && (mem0 || (pair_ok && mem1) ||
                                           (atomic && a_mem && empty)));
    assign d_addr = {address[63:3], 3'b000};
    assign d_mask = !d_valid ? 8'b0 : atomic ? a_mask : vec ? v_mask :
                    store ? mask << address[2:0] : 8'b0;
    assign d_wdata = atomic ? a_value : vec ? v_data : value << shift;
    wire [63:0] read_word = d_data >> shift;
    wire [63:0] load = size == 0 ? {56'b0, read_word[7:0]} :
                       size == 1 ? {48'b0, read_word[15:0]} :
                       size == 2 ? {32'b0, read_word[31:0]} : read_word;

    wire [5:0] dfault = d_valid ? d_fsc : 6'd0;
    wire stop = active && !interrupt && (fault0 || |dfault) &&
                (!SYSTEM || (halt0 && !user && !(|fsc0)));
    wire trap = SYSTEM && active && !stop && (interrupt || fault0 || |dfault);
    wire commit = execute && !(|dfault) && (!d_valid || d_ready) &&
                  (!math0 || math_ready) && (!vec || v_ready) && (!sys || sys_ready) &&
                  (!atomic || !a_mem || empty);
    assign ignore_store = atomic && a_ignore;
    m4_atomic monitor (
        .clk(clk), .reset(reset), .insn(insn0), .base(regs[ra0]), .value(rt),
        .pa({d_pa[63:3],address[2:0]}), .read_data(d_data), .commit(commit),
        .clear(control || (commit && !atomic && |d_mask)),
        .supported(atomic), .misaligned(a_align), .access_mem(a_mem),
        .writing(a_write), .ignore_store(a_ignore), .mask(a_mask),
        .write_data(a_value), .we_gpr(a_we), .rd(a_rd), .result(a_result)
    );
    m4_system #(.SYSTEM(SYSTEM)) privilege (
        .clk(clk), .reset(reset), .irq(irq), .empty(empty),
        .insn(insn0), .pc(pc0), .rt(rt), .sp(regs[31]), .nzcv(nzcv),
        .commit(commit), .trap(trap), .interrupt(interrupt), .fp_access(fp_access),
        .align_data(align0 || a_align || (v_align && !fp_access)), .align_pc(fetch_fault0),
        .ifault(fsc0), .dfault(dfault), .bad_va(fetch_fault0 ? tgt0 : address),
        .writing(atomic ? a_write : vec ? !insn0[22] : store0), .sys(sys), .svc(svc),
        .sys_ready(sys_ready), .irq_pending(irq_pending), .allow_fp(allow_fp),
        .we_gpr(sys_we), .result(sys_result), .control(control), .swap_sp(swap_sp),
        .set_flags(set_flags), .target(sys_target), .next_sp(next_sp), .next_flags(next_flags),
        .user(user), .mmu_on(mmu_on), .flush(flush), .invalidate_i(invalidate_i), .ttbr(ttbr)
    );
    wire commit1 = commit && pair_ok;
    assign retired = commit1 ? 2'd2 : commit ? 2'd1 : 2'd0;
    assign train_pc = pair_ok ? pc1 : pc0;
    assign train_target = pair_ok ? tgt1 : tgt0;
    assign train_taken = pair_ok ? taken1 : taken0;
    assign branch_commit = commit && (pair_ok ? br1 : br0);
    assign corrected_pc = control ? sys_target :
                          (branch_commit && train_taken) ? train_target : train_pc + 64'd4;
    assign redirect = control || (commit && (corrected_pc != (pair_ok ? next1 : next0)));

    always @(posedge clk)
        busy <= !reset && execute && !commit && !trap && !stop;

    integer j;
    always @(posedge clk) begin
        if (reset) begin
            stopped <= 0;
            stop_pc <= 0;
            cause <= 0;
            nzcv <= 0;
            for (j = 0; j < 32; j = j + 1) regs[j] <= 0;
        end else if (stop) begin
            stopped <= 1;
            stop_pc <= pc0;
            cause <= fetch_fault0 ? 3'd4 : illegal ? 3'd2 :
                     (align0 || v_align || a_align) ? 3'd3 : 3'd1;
        end else if (trap) begin
            if (swap_sp) regs[31] <= next_sp;
        end else if (commit) begin
            // For two writes to the same destination, only the younger
            // architectural value survives. RAW is handled above.
            if (swap_sp) regs[31] <= next_sp;
            else if (atomic && a_we && a_rd != 31) regs[a_rd] <= a_result;
            else if (sys && sys_we && rd0 != 31) regs[rd0] <= sys_result;
            else if (vec && v_we) regs[rd0] <= v_result;
            else if (math0 && rd0 != 31)
                regs[rd0] <= math_result;
            else if (we0 && !(commit1 && we1 && rd0 == rd1))
                regs[rd0] <= mem0 ? load : res0;
            if (commit1 && we1) regs[rd1] <= mem1 ? load : res1;
            if (set_flags) nzcv <= next_flags;
            else if (commit1 && fw1) nzcv <= flags1;
            else if (fw0) nzcv <= flags0;
        end
    end
endmodule
`default_nettype wire
