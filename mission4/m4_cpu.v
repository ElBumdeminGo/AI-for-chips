// Synthesizable top. The two 16-byte memory ports are independent.
// A line transfer completes at a rising edge with valid and ready high.
// Reset must be asserted for at least one rising edge, including at boot.
// Externally visible stores use dm_mask (one bit per little-endian byte).
`timescale 1ns/1ps
`default_nettype none
module m4_cpu #(
    parameter DUAL = 1, PREDICT = 1, BYPASS = 1, POSTED = 1, SYSTEM = 1,
    parameter [63:0] RESET_PC = 0
) (
    input wire clk, reset,
    input wire irq,
    output wire pt_valid,
    output wire [63:0] pt_addr,
    input wire pt_ready,
    input wire [63:0] pt_data,
    output wire [127:0] debug_v,
    output wire [4:0] fpsr,
    output wire im_valid,
    output wire [63:0] im_addr,
    input wire im_ready,
    input wire [127:0] im_data,
    output wire dm_valid,
    output wire [63:0] dm_addr,
    output wire [15:0] dm_mask,
    output wire [127:0] dm_wdata,
    input wire dm_ready,
    input wire [127:0] dm_data,
    output wire stopped,
    output wire [2:0] cause,
    output wire [63:0] stop_pc,
    output wire [1:0] retired,
    output wire [63:0] pc0, pc1,
    output wire branch_commit, redirect,
    input wire [4:0] debug_index,
    output wire [63:0] debug_value,
    output wire [3:0] nzcv
);
    wire i_valid, i_ready, d_valid, d_ready;
    wire [63:0] i_addr, i_data, d_addr, d_data, d_wdata;
    wire [7:0] d_mask;
    wire req_valid, req_ready, empty, core_stopped;
    wire [63:0] req_addr;
    wire [15:0] req_mask;
    wire [127:0] req_data, req_wdata;
    assign stopped = core_stopped && empty && !im_valid && !pt_valid;
    wire mmu_on, user, flush, invalidate_i, i_hit, d_hit, ci_ready, cd_ready, ignore_store;
    wire [63:0] ttbr, i_pa, d_pa;
    wire [5:0] i_fsc, d_fsc;
    m4_mmu translation (
        .clk(clk), .reset(reset), .enable(mmu_on), .flush(flush), .user(user),
        .ttbr(ttbr), .i_valid(i_valid), .i_va(i_addr), .i_hit(i_hit), .i_pa(i_pa),
        .i_fsc(i_fsc), .d_valid(d_valid), .d_va(d_addr), .d_write(|d_mask),
        .d_hit(d_hit), .d_pa(d_pa), .d_fsc(d_fsc), .pt_valid(pt_valid),
        .pt_addr(pt_addr), .pt_ready(pt_ready), .pt_data(pt_data)
    );
    assign i_ready = i_hit && ((|i_fsc) || ci_ready);
    // A failed exclusive store still checks write permission, but cannot
    // reach the data cache or enqueue a write.
    assign d_ready = d_hit && !(|d_fsc) && (ignore_store || cd_ready);
    m4_core #(.DUAL(DUAL), .PREDICT(PREDICT), .BYPASS(BYPASS),
              .SYSTEM(SYSTEM), .RESET_PC(RESET_PC)) core (
        .clk(clk), .reset(reset),
        .irq(irq), .empty(empty), .debug_v(debug_v), .fpsr(fpsr),
        .i_fsc(i_fsc), .d_fsc(d_fsc), .mmu_on(mmu_on), .ttbr(ttbr),
        .user(user), .flush(flush), .invalidate_i(invalidate_i),
        .d_pa(d_pa), .ignore_store(ignore_store),
        .i_valid(i_valid), .i_ready(i_ready), .i_addr(i_addr), .i_data(i_data),
        .d_valid(d_valid), .d_ready(d_ready), .d_addr(d_addr),
        .d_mask(d_mask), .d_wdata(d_wdata), .d_data(d_data),
        .stopped(core_stopped), .cause(cause), .stop_pc(stop_pc),
        .retired(retired), .pc0(pc0), .pc1(pc1),
        .branch_commit(branch_commit), .redirect(redirect),
        .debug_index(debug_index), .debug_value(debug_value), .nzcv(nzcv)
    );
    m4_cache l1 (
        .clk(clk), .reset(reset), .invalidate_i(invalidate_i),
        .i_valid(i_valid && i_hit && !(|i_fsc)), .i_ready(ci_ready), .i_addr(i_pa), .i_data(i_data),
        .d_valid(d_valid && d_hit && !(|d_fsc) && !ignore_store), .d_ready(cd_ready), .d_addr(d_pa),
        .d_mask(d_mask), .d_wdata(d_wdata), .d_data(d_data),
        .im_valid(im_valid), .im_ready(im_ready), .im_addr(im_addr), .im_data(im_data),
        .dm_valid(req_valid), .dm_ready(req_ready), .dm_addr(req_addr),
        .dm_mask(req_mask), .dm_wdata(req_wdata), .dm_data(req_data)
    );
    generate
        if (POSTED) begin : buffered
            m4_stores buffer (
                .clk(clk), .reset(reset), .empty(empty),
                .req_valid(req_valid), .req_addr(req_addr), .req_mask(req_mask),
                .req_wdata(req_wdata), .req_ready(req_ready), .req_data(req_data),
                .dm_valid(dm_valid), .dm_addr(dm_addr), .dm_mask(dm_mask),
                .dm_wdata(dm_wdata), .dm_ready(dm_ready), .dm_data(dm_data)
            );
        end else begin : blocking
            assign empty = 1'b1;
            assign dm_valid = req_valid;
            assign dm_addr = req_addr;
            assign dm_mask = req_mask;
            assign dm_wdata = req_wdata;
            assign req_ready = dm_ready;
            assign req_data = dm_data;
        end
    endgenerate
endmodule
`default_nettype wire
