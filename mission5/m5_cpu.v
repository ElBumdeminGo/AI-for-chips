`timescale 1ns/1ps
`default_nettype none
// Select the instruction set at elaboration. The two profiles have different
// memory contracts. Tying off the unused ports allows static removal.
// The standalone m5_soc is the exact RISC-V instance used by m5_sim.cpp.
module m5_cpu #(parameter RISCV = 1, RX_FIFO = 1) (
    input wire clk, reset,
    // RV32 board. Read-before-write SRAM and byte-level serial interface.
    input wire wide,
    input wire [63:0] code,
    input wire [31:0] ramq,
    output wire [31:0] pc, addr, data,
    output wire [3:0] strobes,
    input wire rxvalid,
    input wire [7:0] rx,
    output wire rxack, txvalid,
    output wire [7:0] tx,
    output wire machine, trap,
    output wire [31:0] reason, bad,
    output wire power,
    output wire [1:0] retired,
    // Mission 4 system profile. Preserve its original three memory buses.
    input wire irq, pt_ready, im_ready, dm_ready,
    input wire [63:0] pt_data,
    input wire [127:0] im_data, dm_data,
    output wire pt_valid, im_valid, dm_valid,
    output wire [63:0] pt_addr, im_addr, dm_addr,
    output wire [15:0] dm_mask,
    output wire [127:0] dm_wdata,
    input wire [4:0] debug_index,
    output wire [63:0] debug_value, stop_pc, pc0, pc1,
    output wire [127:0] debug_v,
    output wire [4:0] fpsr,
    output wire [3:0] nzcv,
    output wire stopped, branch_commit, redirect,
    output wire [2:0] cause
);
    generate
        if (RISCV) begin : rv
            m5_soc #(.RX_FIFO(RX_FIFO)) board(
                .clk(clk), .reset(reset), .wide(wide), .code(code), .ramq(ramq),
                .pc(pc), .addr(addr), .data(data), .strobes(strobes),
                .rxvalid(rxvalid), .rx(rx), .rxack(rxack), .txvalid(txvalid), .tx(tx),
                .retired(retired), .machine(machine), .trap(trap), .reason(reason),
                .bad(bad), .power(power)
            );
            assign {pt_valid, im_valid, dm_valid} = 0;
            assign {pt_addr, im_addr, dm_addr, dm_mask, dm_wdata} = 0;
            assign {debug_value, debug_v, fpsr, nzcv, stop_pc, pc0, pc1} = 0;
            assign {stopped, branch_commit, redirect, cause} = 0;
        end else begin : a64
            m4_cpu #(.SYSTEM(1)) original (
                .clk(clk), .reset(reset), .irq(irq), .pt_ready(pt_ready),
                .pt_data(pt_data), .pt_valid(pt_valid), .pt_addr(pt_addr),
                .im_ready(im_ready), .im_data(im_data), .im_valid(im_valid), .im_addr(im_addr),
                .dm_ready(dm_ready), .dm_data(dm_data), .dm_valid(dm_valid), .dm_addr(dm_addr),
                .dm_mask(dm_mask), .dm_wdata(dm_wdata), .stopped(stopped),
                .cause(cause), .stop_pc(stop_pc), .retired(retired), .pc0(pc0), .pc1(pc1),
                .branch_commit(branch_commit), .redirect(redirect), .debug_index(debug_index),
                .debug_value(debug_value), .debug_v(debug_v), .fpsr(fpsr), .nzcv(nzcv)
            );
            assign {pc, addr, data, strobes, rxack, txvalid, tx} = 0;
            assign {machine, trap, reason, bad, power} = 0;
        end
    endgenerate
endmodule
`default_nettype wire
