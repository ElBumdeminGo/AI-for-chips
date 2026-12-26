// Four slots of decoded fetch boundaries. One prediction accompanies each PC.
// An I-cache response can be discarded on redirect. Only retired control
// transfers train the table. There is no speculative architectural state.
`timescale 1ns/1ps
`default_nettype none
module m3_fetch #(parameter PREDICT = 1, parameter [63:0] RESET_PC = 0) (
    input wire clk, reset, stopped,
    output wire i_valid,
    output wire [63:0] i_addr,
    input wire i_ready,
    input wire [63:0] i_data,
    output wire valid0, valid1,
    output wire [63:0] pc0, pc1, next0, next1,
    output wire [31:0] insn0, insn1,
    input wire [1:0] consumed,
    input wire redirect,
    input wire [63:0] corrected_pc,
    input wire train,
    input wire [63:0] train_pc, train_target,
    input wire train_taken
);
    reg [63:0] cursor;
    wire [63:0] second = cursor + 64'd4;
    wire [5:0] idx0 = cursor[7:2], idx1 = second[7:2], update = train_pc[7:2];
    reg [63:0] btb_valid;
    reg [55:0] tag [0:63];
    reg [63:0] dest [0:63];
    reg [1:0] confidence [0:63];
    wire jump0 = PREDICT && btb_valid[idx0] && tag[idx0] == cursor[63:8] && confidence[idx0][1];
    wire jump1 = PREDICT && btb_valid[idx1] && tag[idx1] == second[63:8] && confidence[idx1][1];
    wire [63:0] pred0 = jump0 ? dest[idx0] : second;
    wire [63:0] pred1 = jump1 ? dest[idx1] : second + 64'd4;

    always @(posedge clk) begin
        if (reset) btb_valid <= 0;
        else if (PREDICT && train) begin
            btb_valid[update] <= 1;
            tag[update] <= train_pc[63:8];
            dest[update] <= train_target;
            if (!btb_valid[update] || tag[update] != train_pc[63:8])
                confidence[update] <= train_taken ? 2'd2 : 2'd1;
            else if (train_taken && confidence[update] != 3)
                confidence[update] <= confidence[update] + 2'd1;
            else if (!train_taken && confidence[update] != 0)
                confidence[update] <= confidence[update] - 2'd1;
        end
    end

    reg [159:0] queue [0:3];
    reg [1:0] head, tail;
    reg [2:0] count;
    wire [1:0] head1 = head + 2'd1, tail1 = tail + 2'd1;
    assign valid0 = count != 0;
    assign valid1 = count >= 2;
    assign {pc0, next0, insn0} = valid0 ? queue[head] : 160'd0;
    assign {pc1, next1, insn1} = valid1 ? queue[head1] : 160'd0;
    // count - consumed signals spare capacity even when the queue is full.
    wire [2:0] remaining = count - {1'b0, consumed};
    assign i_valid = !reset && !stopped && !redirect && remaining <= 2;
    assign i_addr = cursor;
    wire accept = i_valid && i_ready;
    wire [1:0] added = !accept ? 2'd0 : (jump0 ? 2'd1 : 2'd2);
    always @(posedge clk) begin
        if (reset || redirect) begin
            cursor <= reset ? RESET_PC : corrected_pc;
            count <= 0;
            head <= 0;
            tail <= 0;
        end else if (!stopped) begin
            count <= remaining + {1'b0, added};
            head <= head + consumed;
            tail <= tail + added;
            if (accept) begin
                queue[tail] <= {cursor, pred0, i_data[31:0]};
                if (!jump0) queue[tail1] <= {second, pred1, i_data[63:32]};
                cursor <= jump0 ? pred0 : pred1;
            end
        end
    end
endmodule
`default_nettype wire
