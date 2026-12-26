`timescale 1ns/1ps
`default_nettype none

// TTBR0-only stage-1 translation. Low 39-bit VAs, 48-bit PAs, 4 KiB
// pages, no ASIDs. Each access stays pending until hit. A hit with a
// nonzero FSC is a terminal fault and must never issue a memory access.
// Flush on context changes, enable changes, and translation invalidation.
// Only table descriptors at L1/L2 and page descriptors at L3 are supported.
module m4_mmu (
    input  wire        clk, reset, enable, flush, user,
    input  wire [63:0] ttbr,
    input  wire        i_valid,
    input  wire [63:0] i_va,
    input  wire        d_valid,
    input  wire [63:0] d_va,
    input  wire        d_write, pt_ready,
    input  wire [63:0] pt_data,
    output wire        i_hit,
    output wire [63:0] i_pa,
    output wire [5:0]  i_fsc,
    output wire        d_hit,
    output wire [63:0] d_pa,
    output wire [5:0]  d_fsc,
    output reg         pt_valid,
    output reg  [63:0] pt_addr
);
    // A request is captured once. Speculative fetch redirects and changes
    // to the live addresses cannot steer an in-progress walk.
    reg walk_d, discard;
    reg [26:0] vpn;
    reg [1:0] level;
    wire miss_d = d_valid && !d_hit;
    wire miss_i = i_valid && !i_hit;
    wire [26:0] start_vpn = miss_d ? d_va[38:12] : i_va[38:12];
    wire [8:0] next_index = level == 1 ? vpn[17:9] : vpn[8:0];
    wire desc_ok = pt_data[1:0] == 2'b11;
    wire terminal = !desc_ok || level == 3;
    wire [5:0] walk_fault = !desc_ok ? {4'b0001, level} :
                            !pt_data[10] ? 6'h0b : 6'b0;
    wire invalidate = flush || !enable;
    wire fill = pt_valid && pt_ready && terminal && !discard && !invalidate;

    always @(posedge clk) begin
        if (reset) begin
            pt_valid <= 1'b0;
            pt_addr <= 64'b0;
            discard <= 1'b0;
            level <= 2'd1;
            walk_d <= 1'b0;
            vpn <= 27'b0;
        end else if (pt_valid) begin
            // The bus cannot cancel an accepted request. Keep its address
            // stable across a flush, and drop the response on handshake.
            if (pt_ready) begin
                if (discard || invalidate || terminal)
                    pt_valid <= 1'b0;
                else begin
                    level <= level + 2'd1;
                    pt_addr <= {16'b0, pt_data[47:12], next_index, 3'b0};
                end
                discard <= 1'b0;
            end else if (invalidate)
                discard <= 1'b1;
        end else if (!invalidate && (miss_d || miss_i)) begin
            walk_d <= miss_d;
            vpn <= start_vpn;
            level <= 2'd1;
            pt_valid <= 1'b1;
            pt_addr <= {16'b0, ttbr[47:12], start_vpn[26:18], 3'b0};
        end
    end

    m4_tlb #(.FETCH(1)) itlb (
        .clk(clk), .clear(reset || invalidate), .enable(enable), .user(user),
        .va(i_va), .write_access(1'b0), .hit(i_hit), .pa(i_pa), .fsc(i_fsc),
        .fill(fill && !walk_d), .vpn(vpn), .pte(pt_data), .fault(walk_fault)
    );
    m4_tlb #(.FETCH(0)) dtlb (
        .clk(clk), .clear(reset || invalidate), .enable(enable), .user(user),
        .va(d_va), .write_access(d_write), .hit(d_hit), .pa(d_pa), .fsc(d_fsc),
        .fill(fill && walk_d), .vpn(vpn), .pte(pt_data), .fault(walk_fault)
    );
endmodule

// Sixteen direct-mapped entries. Translation/AF faults are cached until
// invalidation. Access permissions are checked anew on every lookup.
module m4_tlb #(parameter FETCH = 0) (
    input  wire        clk, clear, enable, user,
    input  wire [63:0] va,
    input  wire        write_access,
    output wire        hit,
    output wire [63:0] pa,
    output wire [5:0]  fsc,
    input  wire        fill,
    input  wire [26:0] vpn,
    input  wire [63:0] pte,
    input  wire [5:0]  fault
);
    reg [15:0] present;
    reg [68:0] entries [0:15];
    always @(posedge clk) begin
        if (clear)
            present <= 16'b0;
        else if (fill) begin
            present[vpn[3:0]] <= 1'b1;
            entries[vpn[3:0]] <= {vpn[26:4], pte[47:12], pte[7:6], pte[54:53], fault};
        end
    end

    wire [22:0] tag;
    wire [35:0] ppn;
    wire ro, el0, uxn, pxn;
    wire [5:0] saved_fault;
    assign {tag, ppn, ro, el0, uxn, pxn, saved_fault} = entries[va[15:12]];
    wire found = present[va[15:12]] && tag == va[38:16];
    wire too_high = |va[63:39];
    wire denied = (user && !el0) ||
                  (FETCH ? (user ? uxn : pxn) : (write_access && ro));

    // valid requests select walker work only. Combinational lookup results
    // are independent of both request-valid and synchronous invalidation.
    assign hit = !enable || too_high || found;
    assign fsc = !enable ? 6'b0 : too_high ? 6'h01 : !found ? 6'b0 :
                 saved_fault != 0 ? saved_fault : denied ? 6'h0f : 6'b0;
    assign pa = !enable ? va : hit && fsc == 0 ? {16'b0, ppn, va[11:0]} : 64'b0;
endmodule

`default_nettype wire
