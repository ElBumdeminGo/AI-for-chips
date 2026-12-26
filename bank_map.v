`timescale 1ns/1ps
`default_nettype none

// One lane of a 16-bank scratchpad. Input is a word index, not a byte address.
// Use the same allocation metadata for all readers and writers until free.
module bank_map (
    input  wire [11:0] word_index,
    input  wire        swizzle,
    output wire [7:0]  row,
    output wire [3:0]  bank
);
    assign row = word_index[11:4];
    wire [3:0] fold = row[7:4] ^ row[3:0];
    // Rotate and mix one extra bit to avoid collapsing the main diagonal.
    wire [3:0] mask = {fold[2:1], fold[0] ^ fold[3], fold[3]};
    assign bank = word_index[3:0] ^ (mask & {4{swizzle}});
endmodule

`default_nettype wire
