`timescale 1ns/1ps
`default_nettype none

// iverilog -g2005 -Wall -s tb_m4_mmu -o mmu.vvp m4_mmu.v tb_m4_mmu.v
// vvp mmu.vvp
module tb_m4_mmu;
    reg clk = 0, reset = 1, enable = 0, flush = 0, user = 0;
    reg i_valid = 0, d_valid = 0, d_write = 0, pt_ready = 0;
    reg [63:0] ttbr = 64'hface_f123_4567_8000, pt_data = 0;
    reg [63:0] i_va, d_va;
    wire i_hit, d_hit, pt_valid;
    wire [63:0] i_pa, d_pa, pt_addr;
    wire [5:0] i_fsc, d_fsc;
    m4_mmu dut (
        .clk(clk), .reset(reset), .enable(enable), .flush(flush), .user(user),
        .ttbr(ttbr), .i_valid(i_valid), .i_va(i_va), .d_valid(d_valid),
        .d_va(d_va), .d_write(d_write), .pt_ready(pt_ready), .pt_data(pt_data),
        .i_hit(i_hit), .i_pa(i_pa), .i_fsc(i_fsc),
        .d_hit(d_hit), .d_pa(d_pa), .d_fsc(d_fsc),
        .pt_valid(pt_valid), .pt_addr(pt_addr)
    );
    always #5 clk = ~clk;

    localparam [63:0] A = 64'h0000_007a_bcd1_2345, B = 64'h0000_0012_345f_6ff8;
    localparam [63:0] L2 = 64'h0000_abcd_9000_1000, L3 = 64'h0000_8000_3000_2000;
    localparam [63:0] PAGE = 64'h0000_9123_abcd_e000;
    localparam [63:0] AF = 64'h400, EL0 = 64'h40, RO = 64'h80;
    localparam [63:0] UXN = 64'd1 << 54, PXN = 64'd1 << 53;
    integer checks = 0;
    task check;
        input condition;
        input [511:0] message;
        begin
            checks = checks + 1;
            if (condition !== 1'b1) begin
                $display("FAIL %0s at %0d pt=%h i=%h/%h d=%h/%h",
                         message, checks, pt_addr, i_pa, i_fsc, d_pa, d_fsc);
                $finish_and_return(1);
            end
        end
    endtask
    task tick;
        begin @(posedge clk); #1; end
    endtask
    task invalidate;
        begin
            flush = 1;
            tick;
            flush = 0;
        end
    endtask
    task respond;
        input [63:0] expected, desc;
        begin
            check(pt_valid && pt_addr == expected, "wrong PTE request");
            pt_data = ~desc; // Must not sample a stalled response.
            tick;
            check(pt_valid && pt_addr == expected, "request changed while stalled");
            pt_data = desc;
            pt_ready = 1;
            tick;
            pt_ready = 0;
        end
    endtask
    task tables;
        input [63:0] va;
        begin
            tick;
            respond({16'b0, ttbr[47:12], va[38:30], 3'b0}, L2 | 3);
            respond(L2 + (((va >> 21) & 511) * 8), L3 | 3);
        end
    endtask
    task walk;
        input [63:0] va, desc;
        begin
            tables(va);
            respond(L3 + (((va >> 12) & 511) * 8), desc);
            check(!pt_valid, "walk did not terminate");
        end
    endtask

    integer p, u;
    reg [63:0] attrs, old_addr;
    initial begin
        i_va = 64'hffff_ffff_ffff_ffff;
        d_va = 64'h80_0000_0000;
        tick;
        reset = 0;
        check(i_hit && d_hit && i_pa == i_va && d_pa == d_va &&
              i_fsc == 0 && d_fsc == 0, "disabled translation");
        enable = 1;
        i_valid = 1;
        d_valid = 1;
        tick;
        check(i_hit && d_hit && i_fsc == 1 && d_fsc == 1 && !pt_valid,
              "39-bit range check");

        // Both miss together. Service data first, retaining both addresses.
        d_va = A;
        i_va = B;
        #1;
        check(!i_hit && !d_hit && i_fsc == 0 && d_fsc == 0, "cold lookup");
        walk(A, PAGE | AF | 3);
        check(!i_hit && d_hit && d_fsc == 0 && d_pa == PAGE + A[11:0], "D priority");
        walk(B, PAGE | AF | 3);
        check(i_hit && i_fsc == 0 && i_pa == PAGE + B[11:0], "I mapping");
        d_valid = 0;
        d_va = A ^ 64'hff;
        flush = 1;
        #1;
        check(d_hit && d_fsc == 0 && d_pa == PAGE + d_va[11:0], "live offset during flush");
        tick;
        flush = 0;
        check(!d_hit && !i_hit, "synchronous invalidation");

        // Evaluate all AP, UXN and PXN combinations on the same cached
        // translations at both privilege levels and for reads and writes.
        i_va = A;
        d_va = A;
        d_valid = 1;
        for (p = 0; p < 16; p = p + 1) begin
            invalidate;
            attrs = (p[0] ? EL0 : 0) | (p[1] ? RO : 0) |
                    (p[2] ? UXN : 0) | (p[3] ? PXN : 0);
            walk(A, PAGE | attrs | AF | 3);
            check(!i_hit, "D fill polluted I TLB");
            walk(A, PAGE | attrs | AF | 3);
            for (u = 0; u < 2; u = u + 1) begin
                user = u[0];
                d_write = 0;
                tick;
                check(i_hit && i_fsc == ((user ? !p[0] || p[2] : p[3]) ? 15 : 0),
                      "execute permission");
                check(d_hit && d_fsc == ((user && !p[0]) ? 15 : 0), "read permission");
                d_write = 1;
                tick;
                check(d_hit && d_fsc == ((p[1] || (user && !p[0])) ? 15 : 0),
                      "write permission");
                check(!pt_valid, "permissions forced another walk");
            end
        end
        i_valid = 0;
        invalidate;
        tick;
        respond({16'b0, ttbr[47:12], A[38:30], 3'b0}, 0);
        tick;
        check(d_hit && d_fsc == 5 && !pt_valid, "L1 negative cache");
        invalidate;
        tick;
        respond({16'b0, ttbr[47:12], A[38:30], 3'b0}, L2 | 3);
        respond(L2 + (((A >> 21) & 511) * 8), L3 | 1);
        check(d_hit && d_fsc == 6, "L2 block outside subset");
        invalidate;
        walk(A, PAGE | AF | 2);
        check(d_hit && d_fsc == 7, "L3 invalid descriptor");
        invalidate;
        walk(A, PAGE | RO | 3);
        check(d_hit && d_fsc == 11, "AF precedes permission");

        // Change TTBR and live address during an outstanding L3 read.
        invalidate;
        tables(A);
        old_addr = pt_addr;
        d_va = B;
        ttbr = 64'h5000;
        invalidate;
        check(pt_valid && pt_addr == old_addr, "flush withdrew a pending request");
        d_va = A;
        respond(old_addr, PAGE | AF | EL0 | 3);
        check(!pt_valid && !d_hit, "stale fill after flush");
        walk(A, L2 | AF | EL0 | 3);
        check(d_hit && d_pa == L2 + A[11:0], "new root after flush");

        // Same-index replacement, then invalidate on the terminal edge.
        d_va = A + 65536;
        walk(d_va, PAGE | AF | EL0 | 3);
        d_va = A;
        #1;
        check(!d_hit, "old tag survived conflict");
        tables(A);
        pt_data = PAGE | AF | EL0 | 3;
        pt_ready = 1;
        invalidate;
        pt_ready = 0;
        check(!pt_valid && !d_hit, "flush lost to concurrent fill");
        $display("PASS m4_mmu %0d checks", checks);
        $finish;
    end
endmodule

`default_nettype wire
