`timescale 1ns/1ps
`default_nettype none

module tb_m4_cache;
    reg clk = 0, reset = 1;
    always #5 clk = ~clk;
    reg i_valid = 0, d_valid = 0, im_ready = 0, dm_ready = 0;
    reg [63:0] i_addr = 0, d_addr = 0, d_wdata = 0;
    reg [7:0] d_mask = 0;
    wire i_ready, d_ready, im_valid, dm_valid;
    wire [63:0] i_data, d_data, im_addr, dm_addr;
    wire [15:0] dm_mask;
    wire [127:0] dm_wdata;

    function [31:0] insn;
        input [63:0] pc;
        begin insn = 32'hcafe0000 ^ pc[31:0] ^ pc[63:32]; end
    endfunction
    wire [127:0] im_data = {insn(im_addr+64'd12), insn(im_addr+64'd8),
                            insn(im_addr+64'd4), insn(im_addr)};
    reg [127:0] ram [0:127];
    wire [127:0] dm_data = ram[dm_addr[10:4]];

    m4_cache dut (
        .clk(clk), .reset(reset), .invalidate_i(1'b0),
        .i_valid(i_valid), .i_addr(i_addr), .i_ready(i_ready), .i_data(i_data),
        .d_valid(d_valid), .d_addr(d_addr), .d_mask(d_mask), .d_wdata(d_wdata),
        .d_ready(d_ready), .d_data(d_data),
        .im_valid(im_valid), .im_addr(im_addr), .im_ready(im_ready), .im_data(im_data),
        .dm_valid(dm_valid), .dm_addr(dm_addr), .dm_mask(dm_mask),
        .dm_wdata(dm_wdata), .dm_ready(dm_ready), .dm_data(dm_data)
    );

    task fail;
        input [8*64-1:0] message;
        begin
            $display("FAIL %0s at %0t pc=%h D=%h", message, $time, i_addr, d_addr);
`ifdef __ICARUS__
            $finish_and_return(1);
`endif
            $finish;
        end
    endtask
    initial begin
        #100000;
        fail("timeout");
    end

    integer i_fills = 0, d_fills = 0, stores = 0, b;
    reg stalled_i = 0, stalled_d = 0;
    reg [63:0] held_i;
    reg [207:0] held_d;
    always @(posedge clk) begin
        if (reset) begin
            stalled_i = 0;
            stalled_d = 0;
        end else begin
            if (stalled_i && {im_valid, im_addr} !== {1'b1, held_i})
                fail("changed stalled I bus");
            if (stalled_d && {dm_valid, dm_addr, dm_mask, dm_wdata} !== {1'b1, held_d})
                fail("changed stalled D bus");
            stalled_i = im_valid && !im_ready;
            stalled_d = dm_valid && !dm_ready;
            held_i = im_addr;
            held_d = {dm_addr, dm_mask, dm_wdata};
            if (im_valid && im_addr[3:0] !== 0) fail("unaligned I line");
            if (i_ready && (!i_valid || i_data !== {insn(i_addr+64'd4), insn(i_addr)}))
                fail("stale or incorrect fetch");
            if (im_valid && im_ready) i_fills = i_fills + 1;
            if (dm_valid && dm_ready) begin
                if (dm_mask == 0) d_fills = d_fills + 1;
                else stores = stores + 1;
                for (b = 0; b < 16; b = b + 1)
                    if (dm_mask[b]) ram[dm_addr[10:4]][8*b +: 8] <= dm_wdata[8*b +: 8];
            end
        end
    end

    // Tasks start and finish on falling edges. The CPU samples on rising edges.
    task fetch;
        input [63:0] pc;
        input integer misses;
        integer start;
        begin
            start = i_fills;
            i_valid = 1; i_addr = pc; im_ready = 1;
            #1;
            if (misses == 0 && i_ready !== 1) fail("I hit stalled");
            while (i_ready !== 1) begin @(negedge clk); #1; end
            if (i_data !== {insn(pc+64'd4), insn(pc)}) fail("bad instruction pair");
            @(negedge clk);
            i_valid = 0;
            if (i_fills - start != misses) fail("wrong I refill count");
        end
    endtask

    task load;
        input [63:0] addr, expected;
        input miss;
        integer start;
        begin
            start = d_fills;
            d_valid = 1; d_addr = addr; d_mask = 0; dm_ready = 0;
            #1;
            if (miss) begin
                if (dm_valid !== 1 || dm_addr !== {addr[63:4], 4'b0} ||
                    dm_mask !== 0 || d_ready !== 0) fail("bad D miss");
                repeat (2) @(negedge clk);
                dm_ready = 1;
                @(negedge clk); #1;
            end
            if (d_ready !== 1 || d_data !== expected || dm_valid !== 0) fail("bad D hit");
            @(negedge clk);
            d_valid = 0;
            if (d_fills - start != miss) fail("wrong D refill count");
        end
    endtask

    task write_word;
        input [63:0] addr, data;
        input [7:0] mask;
        integer start;
        begin
            start = stores;
            d_valid = 1; d_addr = addr; d_mask = mask; d_wdata = data; dm_ready = 0;
            #1;
            if (dm_valid !== 1 || dm_addr !== {addr[63:4], 4'b0} ||
                dm_mask !== ({8'b0, mask} << (addr[3]*8)) ||
                (addr[3] ? dm_wdata[127:64] : dm_wdata[63:0]) !== data ||
                d_ready !== 0) fail("bad write-through request");
            repeat (2) @(negedge clk);
            dm_ready = 1;
            #1;
            if (d_ready !== 1) fail("store completion");
            @(negedge clk);
            d_valid = 0;
            if (stores - start != 1) fail("lost or duplicated store");
        end
    endtask

    integer j, half, mask_num, lane;
    reg [127:0] reference;
    reg [63:0] value;
    initial begin
        for (j = 0; j < 128; j = j + 1)
            ram[j] = 128'hffeeddccbbaa9988_7766554433221100;
        repeat (2) @(negedge clk);
        reset = 0;
        fork
            fetch(64'h3fc, 2); // wraps cache index 63 to 0
            load(0, 64'h7766554433221100, 1);
        join
        fetch(64'h3f0, 0);
        fetch(64'h3f4, 0);
        fetch(64'h3f8, 0);
        fetch(64'h3fc, 0);
        fetch(64'h1_0000_03fc, 2); // same indices, different upper tags
        fetch(64'h3fc, 2);

        // Redirect to a resident line that the outstanding miss will evict.
        i_valid = 1; i_addr = 64'h800; im_ready = 0;
        repeat (2) @(negedge clk);
        if (im_valid !== 1 || im_addr !== 64'h800) fail("missing stalled I refill");
        i_addr = 64'h400;
        #1;
        if (i_ready !== 0) fail("redirect accepted before refill completed");
        @(negedge clk);
        im_ready = 1;
        @(negedge clk);
        fetch(64'h400, 1);

        // Cancel a crossing fetch while waiting for its second line.
        i_valid = 1; i_addr = 64'h40c; im_ready = 0;
        repeat (2) @(negedge clk);
        if (im_valid !== 1 || im_addr !== 64'h410) fail("missing second line");
        i_valid = 0; i_addr = 64'h620;
        @(negedge clk);
        im_ready = 1;
        repeat (2) @(negedge clk);
        if (i_ready !== 0 || im_valid !== 0) fail("canceled request");
        fetch(64'h40c, 0);

        load(8, 64'hffeeddccbbaa9988, 0);
        write_word(0, 64'h8877665544332211, 8'h85);
        write_word(8, 64'h0123456789abcdef, 8'h42);
        load(0, 64'h8866554433331111, 0);
        load(8, 64'hff23ddccbbaacd88, 0);
        // A store miss must leave the colliding resident line intact.
        write_word(64'h400, 64'hdeadbeefcafefeed, 8'hff);
        load(0, 64'h8866554433331111, 0);
        load(64'h400, 64'hdeadbeefcafefeed, 1);
        load(8, 64'hff23ddccbbaacd88, 1);
        load(0, 64'h8866554433331111, 0);

        // Warm lines become misses after synchronous reset.
        reset = 1;
        @(negedge clk);
        reset = 0;
        fork
            fetch(64'h40c, 2);
            load(0, 64'h8866554433331111, 1);
        join
        // Toggle selected bytes so each mask exercises both written and
        // untouched positions. Compare cache and external RAM after each store.
        reference = 128'hff23ddccbbaacd88_8866554433331111;
        for (half = 0; half < 2; half = half + 1) begin
            for (mask_num = 1; mask_num < 256; mask_num = mask_num + 1) begin
                value = ~reference[half*64 +: 64];
                write_word(half*8, value, mask_num[7:0]);
                for (lane = 0; lane < 8; lane = lane + 1)
                    if (mask_num[lane])
                        reference[half*64 + lane*8 +: 8] = value[lane*8 +: 8];
                if (ram[0] !== reference) fail("external byte mismatch");
                load(0, reference[63:0], 0);
                load(8, reference[127:64], 0);
            end
        end
        $display("PASS m4_cache: %0d I fills, %0d D fills, %0d stores", i_fills, d_fills, stores);
        $finish;
    end
endmodule

`default_nettype wire
