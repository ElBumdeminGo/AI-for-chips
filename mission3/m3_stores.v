`timescale 1ns/1ps
`default_nettype none

// Four posted write-through stores, in order. The cache holds its request
// through req_ready. Load misses wait until all older writes reach memory.
module m3_stores (
    input  wire         clk,
    input  wire         reset,
    input  wire         req_valid,
    input  wire [63:0]  req_addr,
    input  wire [15:0]  req_mask,
    input  wire [127:0] req_wdata,
    output wire         req_ready,
    output wire [127:0] req_data,

    output wire         dm_valid,
    output wire [63:0]  dm_addr,
    output wire [15:0]  dm_mask,
    output wire [127:0] dm_wdata,
    input  wire         dm_ready,
    input  wire [127:0] dm_data,
    output wire         empty
);
    reg [207:0] slots [0:3];
    reg [1:0] head, tail;
    reg [2:0] count;
    assign empty = count == 3'd0;
    wire full = count == 3'd4;
    wire store = |req_mask;
    wire [207:0] incoming = {req_addr, req_mask, req_wdata};

    // Fall through when empty. If that store stalls, capture its exact bus
    // fields at the edge so the cache can issue another request immediately.
    assign dm_valid = !reset && (!empty || req_valid);
    assign {dm_addr, dm_mask, dm_wdata} = empty ? incoming : slots[head];
    assign req_data = dm_data;
    assign req_ready = !reset && req_valid &&
                       (store ? (!full || dm_ready) : (empty && dm_ready));

    wire pop = !empty && dm_ready;
    wire push = req_ready && store && !(empty && dm_ready);
    always @(posedge clk) begin
        if (reset) begin
            head <= 2'd0;
            tail <= 2'd0;
            count <= 3'd0;
        end else begin
            if (pop) head <= head + 2'd1;
            if (push) begin
                // A full FIFO reads its old head before reusing that slot.
                slots[tail] <= incoming;
                tail <= tail + 2'd1;
            end
            case ({push, pop})
                2'b10: count <= count + 3'd1;
                2'b01: count <= count - 3'd1;
                default: count <= count;
            endcase
        end
    end
endmodule

`default_nettype wire
