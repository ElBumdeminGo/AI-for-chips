`timescale 1ns/1ps
`default_nettype none

// Split 1 KiB direct-mapped caches. Byte addresses, little endian, 16 B lines.
// A transfer completes on the rising edge of valid && ready. No coherence
// between the Harvard ports. Reset invalidates both caches and aborts I fills.
module m4_cache (
    input  wire         clk,
    input  wire         reset,
    input  wire         invalidate_i,

    input  wire         i_valid,
    input  wire [63:0]  i_addr,
    output wire         i_ready,
    output wire [63:0]  i_data,

    input  wire         d_valid,
    input  wire [63:0]  d_addr,
    input  wire [7:0]   d_mask,
    input  wire [63:0]  d_wdata,
    output wire         d_ready,
    output wire [63:0]  d_data,

    output wire         im_valid,
    output wire [63:0]  im_addr,
    input  wire         im_ready,
    input  wire [127:0] im_data,

    output wire         dm_valid,
    output wire [63:0]  dm_addr,
    output wire [15:0]  dm_mask,
    output wire [127:0] dm_wdata,
    input  wire         dm_ready,
    input  wire [127:0] dm_data
);
    // Each entry contains {54-bit tag, 128-bit data}. Only valid bits reset.
    reg [181:0] i_lines [0:63];
    reg [63:0] i_present;
    reg i_busy;
    reg [59:0] refill;

    // Look up the current PC, never a saved PC from a canceled request.
    wire [59:0] line0 = i_addr[63:4];
    wire [59:0] line1 = line0 + 60'd1;
    wire [181:0] first  = i_lines[line0[5:0]];
    wire [181:0] second = i_lines[line1[5:0]];
    wire hit0 = i_present[line0[5:0]] && first[181:128] == line0[59:6];
    wire hit1 = i_present[line1[5:0]] && second[181:128] == line1[59:6];
    wire crosses = i_addr[3:2] == 2'd3 && i_addr[11:0] != 12'hffc;
    wire pair_hit = hit0 && (!crosses || hit1);
    assign i_ready = !reset && i_valid && !i_busy && pair_hit;
    assign i_data = i_addr[3:2] == 2'd0 ? first[63:0] :
                    i_addr[3:2] == 2'd1 ? first[95:32] :
                    i_addr[3:2] == 2'd2 ? first[127:64] :
                                           {second[31:0], first[127:96]};

    // Hold the external request even if the core redirects or cancels.
    // A crossing fetch is re-evaluated after each accepted line.
    assign im_valid = !reset && i_busy;
    assign im_addr = {refill, 4'b0};
    reg discard;
    always @(posedge clk) begin
        if (reset) begin
            discard <= 1'b0;
            i_present <= 64'b0;
            i_busy <= 1'b0;
            refill <= 60'b0;
        end else if (invalidate_i) begin
            i_present <= 0;
            discard <= i_busy && !im_ready;
            i_busy <= i_busy && !im_ready;
        end else if (i_busy) begin
            if (im_ready) begin
                discard <= 0;
                i_lines[refill[5:0]] <= {refill[59:6], im_data};
                i_present[refill[5:0]] <= !discard;
                i_busy <= 1'b0;
            end
        end else if (i_valid && !pair_hit) begin
            refill <= hit0 ? line1 : line0;
            i_busy <= 1'b1;
        end
    end

    // The core holds all D fields through d_ready. Loads retry as hits after
    // refill. A store always goes to memory, and allocates nothing on a miss.
    reg [181:0] d_lines [0:63];
    reg [63:0] d_present;
    wire [5:0] d_idx = d_addr[9:4];
    wire [181:0] entry = d_lines[d_idx];
    wire d_hit = d_present[d_idx] && entry[181:128] == d_addr[63:10];
    wire store = |d_mask;
    assign d_ready = !reset && d_valid && (store ? dm_ready : d_hit);
    assign d_data = d_addr[3] ? entry[127:64] : entry[63:0];
    assign dm_valid = !reset && d_valid && (store || !d_hit);
    assign dm_addr = {d_addr[63:4], 4'b0};
    assign dm_mask = d_addr[3] ? {d_mask, 8'b0} : {8'b0, d_mask};
    assign dm_wdata = d_addr[3] ? {d_wdata, 64'b0} : {64'b0, d_wdata};

    wire [127:0] merged;
    genvar b;
    generate
        for (b = 0; b < 16; b = b + 1) begin : byte_merge
            assign merged[b*8 +: 8] = dm_mask[b] ? dm_wdata[b*8 +: 8] : entry[b*8 +: 8];
        end
    endgenerate

    always @(posedge clk) begin
        if (reset) begin
            d_present <= 64'b0;
        end else if (dm_valid && dm_ready && (!store || d_hit)) begin
            d_lines[d_idx] <= {d_addr[63:10], store ? merged : dm_data};
            d_present[d_idx] <= 1'b1;
        end
    end
endmodule

`default_nettype wire
