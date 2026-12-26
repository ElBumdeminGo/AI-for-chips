`timescale 1ns/1ps
`default_nettype none

module tb_bank_map;
    reg [11:0] word_index;
    reg swizzle;
    wire [7:0] row;
    wire [3:0] bank;
    wire [11:0] physical = {row, bank};
    wire [11:0] recovered;
    reg [4095:0] seen;
    reg [3:0] folded, expected;
    integer mode, i;

    bank_map dut(word_index, swizzle, row, bank);
    bank_map inverse(physical, swizzle, recovered[11:4], recovered[3:0]);

    initial begin
        for (mode = 0; mode < 2; mode = mode + 1) begin
            swizzle = mode[0];
            seen = 0;
            for (i = 0; i < 4096; i = i + 1) begin
                word_index = i[11:0];
                #1;
                folded = i[11:8] ^ i[7:4];
                expected = i[3:0];
                if (swizzle)
                    expected = expected ^ (folded << 1) ^ (folded[3] ? 4'd3 : 4'd0);
                if (row !== i[11:4] || bank !== expected ||
                    recovered !== word_index || seen[physical] !== 1'b0) begin
                    $display("FAIL mode=%d word=%h physical=%h expected bank=%h recovered=%h",
                             swizzle, word_index, physical, expected, recovered);
`ifdef __ICARUS__
                    $finish_and_return(1);
`endif
                    $finish;
                end
                seen[physical] = 1'b1;
            end
            if ((&seen) !== 1'b1) begin
                $display("FAIL incomplete physical coverage in mode %d", mode);
`ifdef __ICARUS__
                $finish_and_return(1);
`endif
                $finish;
            end
        end
        $display("PASS 8192 mappings, complete coverage and inversion in both modes");
        $finish;
    end
endmodule

`default_nettype wire
