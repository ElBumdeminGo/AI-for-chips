// Bookkeeping for a read-only load stream. Use LOG_DEPTH=2 or 3 for 4 or 8
// slots. An upstream dependency checker must release only issue-ready loads.
// Each accepted load receives a token. The cache returns a completion bitmap
// for live tokens only. No delayed duplicate or zero-cycle responses allowed.
`timescale 1ns/1ps
`default_nettype none
module load_window #(parameter LOG_DEPTH = 3) (
    input wire clk, reset,
    input wire demand_valid, cache_ready,
    input wire [(1<<LOG_DEPTH)-1:0] complete,
    output wire issue,
    output wire [LOG_DEPTH-1:0] issue_token,
    output wire retire,
    output wire [LOG_DEPTH-1:0] retire_token
);
    localparam DEPTH = 1 << LOG_DEPTH;
    reg [LOG_DEPTH-1:0] head, tail;
    reg [DEPTH-1:0] live, done;
    wire [DEPTH-1:0] completions = (complete | done) & live;
    assign retire = !reset && completions[head];
    assign issue = !reset && demand_valid && cache_ready && (!live[tail] || retire);
    assign issue_token = tail;
    assign retire_token = head;

    // A full queue can retire and reuse its head in the same cycle.
    wire [DEPTH-1:0] pop = {{(DEPTH-1){1'b0}}, retire} << head;
    wire [DEPTH-1:0] push = {{(DEPTH-1){1'b0}}, issue} << tail;
    always @(posedge clk) begin
        if (reset) begin
            head <= 0;
            tail <= 0;
            live <= 0;
            done <= 0;
        end else begin
            live <= (live & ~pop) | push;
            done <= completions & ~pop;
            if (retire) head <= head + 1'b1;
            if (issue) tail <= tail + 1'b1;
        end
    end
endmodule

// The load pipeline drives demand_pc/demand_line. Only accepted requests train
// the prefetcher. The cache may drop candidates when busy, duplicated or full.
module read_frontend (
    input wire clk, reset, demand_valid, cache_ready,
    input wire [63:0] demand_pc,
    input wire [41:0] demand_line,
    input wire [7:0] complete,
    output wire issue, retire,
    output wire [2:0] issue_token, retire_token,
    output wire candidate_valid,
    output wire [41:0] candidate_line
);
    load_window window (
        .clk(clk), .reset(reset), .demand_valid(demand_valid),
        .cache_ready(cache_ready), .complete(complete), .issue(issue),
        .issue_token(issue_token), .retire(retire), .retire_token(retire_token)
    );
    prefetch_engine predictor (
        .clk(clk), .reset(reset), .demand_valid(issue), .demand_pc(demand_pc),
        .demand_line(demand_line), .candidate_valid(candidate_valid),
        .candidate_line(candidate_line)
    );
endmodule
`default_nettype wire
