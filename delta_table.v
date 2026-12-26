`timescale 1ns/1ps
`default_nettype none

// One query and one independent training example per rising edge. Both PCs
// are low 16 bits of word addresses. Deltas and displacements count lines.
// The caller pairs a past (PC, delta) with its now-observed displacement.
// A lookup samples the old entry even on a simultaneous write to its index.
// Check with: yosys -p "read_verilog delta_table.v; synth -top delta_table; check"
module delta_table (
    input  wire              clk,
    input  wire              reset,
    input  wire              lookup_valid,
    input  wire [15:0]       lookup_pc,
    input  wire signed [6:0] lookup_delta,
    input  wire              train_valid,
    input  wire [15:0]       train_pc,
    input  wire signed [6:0] train_delta,
    input  wire signed [6:0] train_disp,
    output reg               pred_valid,
    output reg signed [6:0]  pred_disp
);
    // 256 x (valid + 23-bit tag + 7-bit displacement + 2-bit confidence).
    // Keep valid bits separate so reset need not clear the data arrays.
    reg [255:0] valid;
    reg [22:0] tags [0:255];
    reg signed [6:0] disps [0:255];
    reg [1:0] confidence [0:255];

    wire [7:0] rd = lookup_pc[7:0] ^ {1'b0, lookup_delta};
    wire [7:0] wr = train_pc[7:0] ^ {1'b0, train_delta};
    wire [22:0] rd_tag = {lookup_pc, lookup_delta};
    wire [22:0] wr_tag = {train_pc, train_delta};

    // The lower six bits are all zero for the two excluded deltas (0, -64).
    // A displacement of zero denotes an unusable target. Map -64 to it too.
    wire signed [6:0] label_disp = (train_disp == 7'b1000000) ? 7'sd0 : train_disp;
    wire hit = lookup_valid && (|lookup_delta[5:0]) && valid[rd] &&
               tags[rd] == rd_tag && confidence[rd] >= 2'd2 && disps[rd] != 0;
    wire same = valid[wr] && tags[wr] == wr_tag && disps[wr] == label_disp;

    always @(posedge clk) begin
        if (reset) begin
            valid <= 256'b0;
            pred_valid <= 1'b0;
            pred_disp <= 7'sd0;
        end else begin
            pred_valid <= hit;
            pred_disp <= hit ? disps[rd] : 7'sd0;
            if (train_valid && (|train_delta[5:0])) begin
                valid[wr] <= 1'b1;
                tags[wr] <= wr_tag;
                disps[wr] <= label_disp;
                if (!same)
                    confidence[wr] <= 2'd1;
                else if (confidence[wr] != 2'd3)
                    confidence[wr] <= confidence[wr] + 2'd1;
            end
        end
    end
endmodule

`default_nettype wire
