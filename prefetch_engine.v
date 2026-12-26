`timescale 1ns/1ps
`default_nettype none

// Fixed distance 4. One demand per clock, no stalls. Sample at edge N,
// read/train the table at N+1, emit a candidate at N+2. A synchronous reset
// discards pending requests. Filtering cache hits and allocating miss slots
// are downstream responsibilities. Lines are 64 bytes, pages are 4 KiB.
module prefetch_engine (
    input  wire        clk,
    input  wire        reset,
    input  wire        demand_valid,
    input  wire [63:0] demand_pc,
    input  wire [41:0] demand_line,
    output reg         candidate_valid,
    output reg  [41:0] candidate_line
);
    // Extend before subtracting so a wrap of the 42-bit line address
    // cannot masquerade as a short stride. Zero means no usable offset.
    function signed [6:0] short_offset;
        input [41:0] current, previous;
        reg signed [42:0] diff;
        begin
            diff = $signed({1'b0, current}) - $signed({1'b0, previous});
            short_offset = (diff >= -43'sd63 && diff <= 43'sd63) ? diff[6:0] : 7'd0;
        end
    endfunction

    // Each of 64 slots stores one PC tag and the four latest (line, delta)
    // pairs, newest at the low end. Empty positions have delta zero and
    // therefore cannot generate training examples. The index supplies
    // the low six PC signature bits, leaving ten tag bits to store.
    reg [63:0] occupied;
    reg [205:0] streams [0:63];
    wire [15:0] pc = demand_pc[17:2];
    wire [5:0] slot = pc[5:0];
    wire [205:0] row = streams[slot];
    wire matched = occupied[slot] && row[205:196] == pc[15:6];
    wire [195:0] history = matched ? row[195:0] : 196'b0;
    wire [41:0] last_line = history[48:7];
    wire [6:0] last_delta = history[6:0];
    wire [41:0] old_line = history[195:154];
    wire [6:0] old_delta = history[153:147];
    wire signed [6:0] delta = matched ? short_offset(demand_line, last_line) : 7'sd0;

    // N. Capture the current key and the training example whose target
    // just became known. A bubble advances the pipeline only.
    reg s1_valid;
    reg [15:0] s1_pc;
    reg [41:0] s1_line;
    reg signed [6:0] s1_delta, s1_old_delta, s1_disp;
    reg signed [8:0] s1_stride;
    always @(posedge clk) begin
        if (reset) begin
            occupied <= 64'b0;
            s1_valid <= 1'b0;
        end else begin
            s1_valid <= demand_valid;
            if (demand_valid) begin
                occupied[slot] <= 1'b1;
                streams[slot] <= {pc[15:6], history[146:0], demand_line, delta};
                s1_pc <= pc;
                s1_line <= demand_line;
                s1_delta <= delta;
                s1_old_delta <= old_delta;
                s1_disp <= short_offset(demand_line, old_line);
                // Preserve all nine bits of 4 * delta for page rejection.
                s1_stride <= (delta == last_delta) ? {delta, 2'b00} : 9'd0;
            end
        end
    end

    // N+1. The table reads its previous state before concurrent training.
    wire learned_valid;
    wire signed [6:0] learned_disp;
    delta_table correlations (
        .clk(clk), .reset(reset),
        .lookup_valid(s1_valid && s1_delta != 0),
        .lookup_pc(s1_pc), .lookup_delta(s1_delta),
        .train_valid(s1_valid && s1_old_delta != 0),
        .train_pc(s1_pc), .train_delta(s1_old_delta), .train_disp(s1_disp),
        .pred_valid(learned_valid), .pred_disp(learned_disp)
    );

    reg s2_valid;
    reg [41:0] s2_line;
    reg signed [8:0] s2_stride;
    always @(posedge clk) begin
        s2_valid <= !reset && s1_valid;
        s2_line <= s1_line;
        s2_stride <= s1_stride;
    end

    // N+2. Select the learned offset first. A crossing is discarded even
    // when the fallback could have produced a same-page address.
    wire signed [8:0] offset = learned_valid ? {{2{learned_disp[6]}}, learned_disp}
                                             : s2_stride;
    wire signed [9:0] within_page = $signed({4'b0, s2_line[5:0]}) + $signed(offset);
    wire emit_candidate = s2_valid && offset != 0 && within_page[9:6] == 4'b0;
    always @(posedge clk) begin
        if (reset || !emit_candidate) begin
            candidate_valid <= 1'b0;
            candidate_line <= 42'b0;
        end else begin
            candidate_valid <= 1'b1;
            candidate_line <= {s2_line[41:6], within_page[5:0]};
        end
    end
endmodule

`default_nettype wire
