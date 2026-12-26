`timescale 1ns/1ps
`default_nettype none

// Local exclusive monitor for one in-order CPU with no other memory writers.
// The core serializes these instructions and gates writeback by commit.
// Trap entry, exception return, translation changes and other stores clear
// the reservation through clear. External bus completion alone never sets it.
module m4_atomic (
    input  wire        clk, reset,
    input  wire [31:0] insn,
    input  wire [63:0] base, value, pa, read_data,
    input  wire        commit, clear,
    output wire        supported, misaligned, access_mem, writing, ignore_store,
    output wire [7:0]  mask,
    output wire [63:0] write_data,
    output wire        we_gpr,
    output wire [4:0]  rd,
    output wire [63:0] result
);
    wire [4:0] rs = insn[20:16], rn = insn[9:5], rt = insn[4:0];
    wire wide = insn[30];
    // Bit 15 selects acquire/release on exclusive operations. Decode only
    // single-register W and X forms. Treat constrained overlaps as undefined.
    wire ldxr = (insn & 32'hbfff7c00) == 32'h885f7c00;
    wire stxr = (insn & 32'hbfe07c00) == 32'h88007c00 &&
                rs != rt && (rs != rn || rn == 31);
    wire ldar = (insn & 32'hbffffc00) == 32'h88dffc00;
    wire stlr = (insn & 32'hbffffc00) == 32'h889ffc00;
    wire clrex = (insn & 32'hfffff0ff) == 32'hd503305f;
    assign writing = stxr || stlr;
    assign access_mem = writing || ldxr || ldar;
    assign supported = access_mem || clrex;
    assign misaligned = access_mem && (wide ? |base[2:0] : |base[1:0]);

    // Preserve the write request through translation and permission checks,
    // even on failure. Only the downstream cache must suppress a failed store.
    assign mask = !writing ? 8'h00 : wide ? 8'hff : base[2] ? 8'hf0 : 8'h0f;
    wire [63:0] data = rt == 31 ? 64'b0 : value;
    assign write_data = wide ? data : base[2] ? {data[31:0],32'd0} : {32'd0,data[31:0]};
    wire [31:0] word = base[2] ? read_data[63:32] : read_data[31:0];
    assign rd = stxr ? rs : rt;
    assign we_gpr = (stxr || ldxr || ldar) && rd != 31;
    assign result = stxr ? {63'b0,ignore_store} : wide ? read_data : {32'b0,word};

    // The translated D address is 8-byte aligned. Restore the word lane
    // from the untranslated page offset, so physical aliases match exactly.
    wire [61:0] physical_word = {pa[63:3],base[2]};
    reg reserved, saved_wide;
    reg [61:0] saved_word;
    assign ignore_store = stxr && !(reserved && saved_word == physical_word && saved_wide == wide);
    always @(posedge clk) begin
        if (reset || clear || (commit && (writing || clrex))) begin
            reserved <= 1'b0;
        end else if (commit && ldxr && !misaligned) begin
            reserved <= 1'b1;
            saved_word <= physical_word;
            saved_wide <= wide;
        end
    end
endmodule

`default_nettype wire
