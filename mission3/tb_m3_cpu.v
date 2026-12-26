// File-driven system bench for m3_run.py. There is no DPI or vendor IP.
`timescale 1ns/1ps
`default_nettype none
module tb_m3_cpu #(parameter DUAL=1, PREDICT=1, BYPASS=1, POSTED=1);
    reg clk = 0, reset = 1;
    always #5 clk = ~clk;
    reg [127:0] code [0:255];
    reg [127:0] data [0:255];
    reg [4:0] debug_index;
    wire [63:0] debug_value, pc0, pc1, stop_pc, im_addr, dm_addr;
    wire [127:0] dm_wdata;
    wire [15:0] dm_mask;
    wire [3:0] nzcv;
    wire [2:0] cause;
    wire [1:0] retired;
    wire stopped, im_valid, dm_valid, branch_commit, redirect;
    integer latency, itimer, dtimer;
    wire im_ready = itimer >= latency;
    wire dm_ready = dtimer >= latency;
    // Speculative code fetches outside the page return illegal encodings.
    wire [127:0] im_data = im_addr < 4096 ? code[im_addr[11:4]] : 128'd0;
    wire [127:0] dm_data = data[dm_addr[11:4]];
    m3_cpu #(.DUAL(DUAL), .PREDICT(PREDICT), .BYPASS(BYPASS), .POSTED(POSTED)) dut (
        .clk(clk), .reset(reset),
        .im_valid(im_valid), .im_addr(im_addr), .im_ready(im_ready), .im_data(im_data),
        .dm_valid(dm_valid), .dm_addr(dm_addr), .dm_ready(dm_ready), .dm_data(dm_data),
        .dm_mask(dm_mask), .dm_wdata(dm_wdata),
        .stopped(stopped), .cause(cause), .stop_pc(stop_pc), .retired(retired),
        .pc0(pc0), .pc1(pc1), .branch_commit(branch_commit), .redirect(redirect),
        .debug_index(debug_index), .debug_value(debug_value), .nzcv(nzcv)
    );

    reg [63:0] held_i;
    reg [207:0] held_d;
    integer cycles, pairs, branches, flushes, ifills, dfills, stores, byte_n;
    task fail;
        input [511:0] msg;
        begin
            $display("ERROR %0s at cycle %0d PC %h", msg, cycles, pc0);
            $finish_and_return(1);
        end
    endtask
    always @(posedge clk) begin
        if (reset) begin
            itimer <= 0;
            dtimer <= 0;
            cycles <= 0;
            pairs <= 0;
            branches <= 0;
            flushes <= 0;
            ifills <= 0;
            dfills <= 0;
            stores <= 0;
        end else if (!stopped) begin
            if (cycles > 100000) fail("watchdog");
            if ((^retired === 1'bx) || retired > 2 || (!DUAL && retired > 1))
                fail("bad retirement width");
            if (itimer && (!im_valid || held_i !== im_addr)) fail("I request changed");
            if (dtimer && (!dm_valid || held_d !== {dm_addr,dm_mask,dm_wdata}))
                fail("D request changed");
            if (dm_valid && (dm_addr < 4096 || dm_addr >= 8192 || |dm_addr[3:0]))
                fail("out-of-range or unaligned data line");
            held_i <= im_addr;
            held_d <= {dm_addr,dm_mask,dm_wdata};
            itimer <= im_valid && !im_ready ? itimer+1 : 0;
            dtimer <= dm_valid && !dm_ready ? dtimer+1 : 0;
            cycles <= cycles+1;
            if (retired != 0) $display("P %h",pc0);
            if (retired == 2) begin
                $display("P %h",pc1);
                pairs <= pairs+1;
            end
            if (branch_commit) branches <= branches+1;
            if (redirect) flushes <= flushes+1;
            if (im_valid && im_ready) ifills <= ifills+1;
            if (dut.req_valid && dut.req_ready && (|dut.req_mask) && retired == 0)
                fail("store without retirement");
            if (dm_valid && dm_ready) begin
                if (|dm_mask) begin
                    stores <= stores+1;
                    for (byte_n=0;byte_n<16;byte_n=byte_n+1)
                        if (dm_mask[byte_n])
                            data[dm_addr[11:4]][8*byte_n +: 8] <= dm_wdata[8*byte_n +: 8];
                end else dfills <= dfills+1;
            end
        end
    end

    integer input_file, runs, run, k, ilines, dlines;
    reg [127:0] word;
    initial begin
        input_file = $fopen("programs.txt","r");
        if (!input_file || $fscanf(input_file,"%d",runs)!=1) fail("no programs.txt");
        for (run=0;run<runs;run=run+1) begin
            reset = 1;
            if ($fscanf(input_file,"%d %d %d",latency,ilines,dlines)!=3) fail("bad header");
            if (ilines>256 || dlines>256) fail("image too large");
            for (k=0;k<256;k=k+1) begin
                code[k] = 0;
                data[k] = 0;
            end
            for (k=0;k<ilines;k=k+1) begin
                if ($fscanf(input_file,"%h",word)!=1) fail("bad instruction");
                code[k] = word;
            end
            for (k=0;k<dlines;k=k+1) begin
                if ($fscanf(input_file,"%h",word)!=1) fail("bad data");
                data[k] = word;
            end
            repeat (2) @(negedge clk);
            reset = 0;
            $display("BEGIN %0d",run);
            while (!stopped) @(negedge clk);
            $display("END %0d %h %h %0d %0d %0d %0d %0d %0d %0d",
                     cause,stop_pc,nzcv,cycles,pairs,branches,flushes,ifills,dfills,stores);
            for (k=0;k<32;k=k+1) begin
                debug_index = k[4:0];
                #1;
                $display("X %h",debug_value);
            end
            for (k=0;k<256;k=k+1)
                if (data[k] !== 128'b0) $display("D %0d %h",k,data[k]);
            @(negedge clk);
        end
        $fclose(input_file);
        $finish;
    end
endmodule
`default_nettype wire
