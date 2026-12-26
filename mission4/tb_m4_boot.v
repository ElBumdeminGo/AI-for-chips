`timescale 1ns/1ps
`default_nettype none

// Run in a directory containing boot.hex, 8192 lines of 32 hex digits.
// The rightmost byte of each line is at the lowest address. All three
// ports see the same memory. Simultaneous reads sample before writes.
module tb_m4_boot #(parameter SYSTEM = 1);
    reg clk = 0, reset = 1;
    always #5 clk = ~clk;
    reg [127:0] mem [0:8191];
    integer cycles, instructions, walks, delay, irq_at, max_cycles, trace;
    wire irq = !reset && cycles == irq_at;
    wire im_valid, dm_valid, pt_valid;
    wire [63:0] im_addr, dm_addr, pt_addr;
    wire [15:0] dm_mask;
    wire [127:0] dm_wdata;
    wire [127:0] im_data = mem[im_addr[16:4]];
    wire [127:0] dm_data = mem[dm_addr[16:4]];
    wire [127:0] pt_line = mem[pt_addr[16:4]];
    wire [63:0] pt_data = pt_addr[3] ? pt_line[127:64] : pt_line[63:0];

    // Each port independently rotates through 1..delay stall cycles per
    // transaction, starting at a different phase. Zero means always ready.
    integer iw, dw, pw, ilat, dlat, plat;
    wire im_ready = iw >= ilat;
    wire dm_ready = dw >= dlat;
    wire pt_ready = pw >= plat;
    function integer latency;
        input integer phase;
        begin latency = delay == 0 ? 0 : (phase % delay) + 1; end
    endfunction

    wire stopped, branch_commit, redirect;
    wire [2:0] cause;
    wire [1:0] retired;
    wire [63:0] pc0, pc1, stop_pc, debug_value;
    wire [127:0] debug_v;
    wire [3:0] nzcv;
    wire [4:0] fpsr;
    m4_cpu #(.SYSTEM(SYSTEM)) dut (
        .clk(clk), .reset(reset), .irq(irq),
        .pt_valid(pt_valid), .pt_addr(pt_addr), .pt_ready(pt_ready), .pt_data(pt_data),
        .im_valid(im_valid), .im_addr(im_addr), .im_ready(im_ready), .im_data(im_data),
        .dm_valid(dm_valid), .dm_addr(dm_addr), .dm_ready(dm_ready), .dm_data(dm_data),
        .dm_mask(dm_mask), .dm_wdata(dm_wdata),
        .stopped(stopped), .cause(cause), .stop_pc(stop_pc), .retired(retired),
        .pc0(pc0), .pc1(pc1), .branch_commit(branch_commit), .redirect(redirect),
        .debug_index(5'd0), .debug_value(debug_value), .debug_v(debug_v),
        .nzcv(nzcv), .fpsr(fpsr)
    );

    task fail;
        input [511:0] message;
        begin
            $display("ERROR %0s at cycle %0d pc=%h", message, cycles, pc0);
`ifdef __ICARUS__
            $finish_and_return(1);
`endif
            $finish;
        end
    endtask

    reg [63:0] held_i, held_pt;
    reg [207:0] held_d;
    integer lane;
    always @(posedge clk) begin
        if (reset) begin
            cycles <= 0;
            instructions <= 0;
            walks <= 0;
            iw <= 0; dw <= 0; pw <= 0;
            ilat <= latency(0);
            dlat <= latency(1);
            plat <= latency(2);
        end else begin
            if (cycles >= max_cycles) fail("watchdog");
            if ((^{im_valid,dm_valid,pt_valid,stopped,retired}) === 1'bx || retired > 2)
                fail("unknown control or impossible retirement width");
            if (iw != 0 && (!im_valid || held_i !== im_addr)) fail("I request changed");
            if (dw != 0 && (!dm_valid || held_d !== {dm_addr,dm_mask,dm_wdata}))
                fail("D request changed");
            if (pw != 0 && (!pt_valid || held_pt !== pt_addr)) fail("PT request changed");
            if (im_valid && ((^im_addr) === 1'bx || |im_addr[63:17] || |im_addr[3:0]))
                fail("bad I address");
            if (dm_valid && ((^{dm_addr,dm_mask}) === 1'bx || |dm_addr[63:17] || |dm_addr[3:0]))
                fail("bad D address or mask");
            if (pt_valid && ((^pt_addr) === 1'bx || |pt_addr[63:17] || |pt_addr[2:0]))
                fail("bad descriptor address");
            held_i <= im_addr;
            held_d <= {dm_addr,dm_mask,dm_wdata};
            held_pt <= pt_addr;
            iw <= im_valid && !im_ready ? iw+1 : 0;
            dw <= dm_valid && !dm_ready ? dw+1 : 0;
            pw <= pt_valid && !pt_ready ? pw+1 : 0;
            if (im_valid && im_ready) ilat <= latency(ilat);
            if (pt_valid && pt_ready) begin
                plat <= latency(plat);
                walks <= walks+1;
            end
            if (dm_valid && dm_ready) begin
                dlat <= latency(dlat);
                for (lane = 0; lane < 16; lane = lane+1) begin
                    if (dm_mask[lane]) begin
                        if ((^dm_wdata[lane*8 +: 8]) === 1'bx) fail("unknown store byte");
                        mem[dm_addr[16:4]][lane*8 +: 8] <= dm_wdata[lane*8 +: 8];
                    end
                end
            end
            cycles <= cycles + 1;
            instructions <= instructions + retired;
            if (trace && retired != 0) $display("TRACE pc=%h insn=%h",pc0,dut.core.insn0);
            if (trace && retired == 2) $display("TRACE pc=%h insn=%h",pc1,dut.core.insn1);
        end
    end

    integer i;
    initial begin
        if (!$value$plusargs("delay=%d",delay)) delay = 0;
        if (!$value$plusargs("irq_at=%d",irq_at)) irq_at = -1;
        if (!$value$plusargs("max_cycles=%d",max_cycles)) max_cycles = 200000;
        trace = $test$plusargs("trace");
        if (delay < 0 || max_cycles < 1 || irq_at < -1) fail("invalid simulation options");
        $readmemh("boot.hex", mem);
        for (i = 0; i < 8192; i = i+1)
            if ((^mem[i]) === 1'bx) fail("incomplete or unknown boot image");
        repeat (2) @(negedge clk);
        reset = 0;
        while (stopped !== 1'b1) @(negedge clk);
        // The top-level stop indication must include posted write drain.
        if (dut.empty !== 1'b1 || dm_valid !== 1'b0) fail("stopped before D drain");
        $writememh("dump.hex",mem);
        $display("BOOT cycles=%0d retired=%0d cause=%0d pc=%h walks=%0d",
                 cycles,instructions,cause,stop_pc,walks);
        $finish;
    end
endmodule

`default_nettype wire
