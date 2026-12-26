`timescale 1ns/1ps
`default_nettype none

// iverilog -g2005 -Wall -s tb_m6_mmu -o mmu.vvp m6_mmu.v tb_m6_mmu.v
// vvp mmu.vvp
module tb_m6_mmu;
    localparam [1:0] U = 0, S = 1, M = 3;
    localparam [21:0] ROOT = 22'h080003, TABLE = 22'h080207;
    localparam [21:0] F0 = 22'h081025, F1 = 22'h082032;
    localparam [31:0] VM = {1'b1,9'h1a7,ROOT};
    localparam [31:0] VA = {10'h2a6,10'h123,12'b0}, ALIAS = VA + 32'h20000;
    localparam [31:0] POINTER = {TABLE,2'b11,8'h21};
    localparam [31:0] SP = {12'h204,10'b0,2'b01,8'h07};
    reg clk = 0, reset = 1, flush = 0, interrupt = 0;
    reg [1:0] privilege = S, data_priv = S;
    reg [31:0] satp = 0, iva = VA + 2;
    reg [127:0] dva = {VA + 32'hffc,VA + 32'h108,VA + 32'h80,VA + 32'h4};
    reg [3:0] store = 0;
    reg need_data = 1, sum = 0, mxr = 0;
    wire [31:0] ipa, pt_addr, pt_data;
    wire [127:0] dpa;
    wire [3:0] d_page, d_access, d_miss;
    wire i_page, i_access, i_wait, stall, pt_write, walking, refill;

    // A small asynchronous SRAM model with exactly two populated entries.
    // Unexpected physical addresses read invalid. All writes are checked.
    reg [31:0] walk_va = VA, root_pte = POINTER, leaf_pte = {F0,2'b10,8'h07};
    wire [31:0] root_addr = {ROOT[19:0],walk_va[31:22],2'b0};
    wire [31:0] leaf_addr = {TABLE[19:0],walk_va[21:12],2'b0};
    wire [31:0] pt_q = pt_addr == root_addr ? root_pte :
                       pt_addr == leaf_addr ? leaf_pte : 0;
    m6_mmu dut (
        .clk(clk), .reset(reset), .flush(flush), .interrupt(interrupt),
        .satp(satp), .privilege(privilege), .data_priv(data_priv), .sum(sum), .mxr(mxr),
        .iva(iva), .ipa(ipa), .i_page(i_page), .i_access(i_access), .i_wait(i_wait),
        .dva(dva), .store(store), .need_data(need_data), .dpa(dpa),
        .d_page(d_page), .d_access(d_access), .d_miss(d_miss), .stall(stall),
        .pt_addr(pt_addr), .pt_data(pt_data), .pt_q(pt_q), .pt_write(pt_write),
        .walking(walking), .refill(refill)
    );
    integer checks = 0, writes = 0;
    task check;
        input condition;
        begin
            checks = checks + 1;
            if (condition !== 1'b1) begin
                $display("FAIL %0d va=%h addr=%h pte=%h stall=%b i=%b%b%b D=%b/%b/%b",
                    checks, walk_va, pt_addr, pt_q, stall, i_wait, i_page, i_access,
                    d_miss, d_page, d_access);
                $finish_and_return(1);
            end
        end
    endtask
    always @(posedge clk) begin
        if (pt_write) begin
            check(walking && refill && !reset && !flush);
            check(pt_addr == root_addr || pt_addr == leaf_addr);
            check((pt_data & ~32'hc0) == (pt_q & ~32'hc0));
            writes = writes + 1;
            if (pt_addr == root_addr) root_pte <= pt_data;
            else leaf_pte <= pt_data;
        end
    end
    task tick;
        begin #2; clk = 1; #2; clk = 0; #2; end
    endtask
    task invalidate;
        begin
            flush = 1;
            tick;
            flush = 0;
            #1; check(!walking);
        end
    endtask
    task start_walk;
        begin
            #1; check(stall && !walking && !pt_write && !refill);
            tick;
            check(stall && walking && pt_addr == root_addr);
        end
    endtask
    task to_leaf;
        begin
            check(!pt_write && !refill);
            tick;
            check(stall && walking && pt_addr == leaf_addr);
        end
    endtask
    task finish_leaf;
        input update;
        input [31:0] pte;
        begin
            check(refill && pt_write == update && pt_data == pte);
            tick;
            check(!walking && !pt_write && !refill);
        end
    endtask
    task reject;
        input fetch, physical;
        begin
            check(!refill && !pt_write);
            tick;
            check(!stall && !walking && !pt_write);
            if (fetch)
                check(!i_wait && i_access == physical && i_page == !physical);
            else
                check(!d_miss[0] && d_access[0] == physical && d_page[0] == !physical);
        end
    endtask
    task bad_root;
        input [31:0] entry;
        begin
            root_pte = entry;
            invalidate;
            start_walk;
            reject(0,0);
        end
    endtask
    task bad_leaf;
        input [31:0] entry;
        begin
            root_pte = POINTER;
            leaf_pte = entry;
            invalidate;
            start_walk;
            to_leaf;
            reject(0,0);
        end
    endtask

    initial begin
        tick;
        reset = 0;
        check(!stall && ipa == iva && dpa == dva && !i_wait && d_miss == 0);
        satp = VM;
        privilege = M;
        data_priv = M;
        #1; check(!stall && ipa == iva && dpa == dva);

        // MPRV translates data alone. An interrupt prevents launching a walk.
        data_priv = S;
        interrupt = 1;
        #1; check(!stall && !i_wait && d_miss == 15);
        tick;
        check(!walking);
        interrupt = 0;
        start_walk;
        interrupt = 1;
        to_leaf;
        finish_leaf(1,{F0,2'b10,8'h47});
        interrupt = 0;
        #1; check(!stall && d_miss == 0 && d_page == 0 && d_access == 0);
        check(dpa == {32'h81025ffc,32'h81025108,32'h81025080,32'h81025004});
        check(writes == 1 && leaf_pte[7:0] == 8'h47);

        // The four DTLB copies receive the same refill. A younger store
        // waits until it reaches slot zero before requesting the D update.
        store = 4'b0100;
        tick;
        check(d_miss == 4'b0100 && !stall && !walking && writes == 1);
        store = 4'b0101;
        start_walk;
        to_leaf;
        finish_leaf(1,{F0,2'b10,8'hc7});
        check(d_miss == 0 && !stall && writes == 2 && leaf_pte[7:0] == 8'hc7);
        tick;
        check(!pt_write && writes == 2);
        data_priv = U;
        #1; check(d_page == 15 && !stall && d_miss == 0);
        data_priv = S;
        store = 0;

        // A second VPN at the same direct-mapped index replaces the first.
        walk_va = ALIAS;
        dva[31:0] = ALIAS + 4;
        leaf_pte = {F1,2'b00,8'h43};
        start_walk;
        to_leaf;
        finish_leaf(0,leaf_pte);
        check(!stall && d_miss == 14 && dpa[31:0] == 32'h82032004);
        store = 1;
        #1; check(!stall && d_page == 1 && d_miss == 14);
        store = 0;
        leaf_pte = {F0,2'b00,8'h43};
        #1; check(dpa[31:0] == 32'h82032004);
        invalidate;
        start_walk;
        to_leaf;
        finish_leaf(0,leaf_pte);
        check(dpa[31:0] == 32'h81025004 && writes == 2);

        // Fetch has priority over data. Execute-only U page. SUM cannot
        // grant S-mode fetch, but SUM+MXR grants S-mode loads on a TLB hit.
        walk_va = VA;
        dva[31:0] = VA + 4;
        privilege = U;
        data_priv = U;
        mxr = 1;
        leaf_pte = {F1,2'b01,8'h19};
        invalidate;
        check(i_wait && d_miss == 15);
        start_walk;
        to_leaf;
        finish_leaf(1,{F1,2'b01,8'h59});
        check(!i_wait && !i_page && !i_access && ipa == 32'h82032002);
        check(stall && d_miss == 15);
        start_walk;
        to_leaf;
        finish_leaf(0,leaf_pte);
        check(!stall && d_page == 0 && d_miss == 0);
        mxr = 0;
        #1; check(d_page == 15 && !i_page && !stall);
        privilege = S;
        data_priv = S;
        mxr = 1;
        #1; check(i_page && d_page == 15 && !stall);
        sum = 1;
        #1; check(i_page && d_page == 0 && !stall);
        store = 15;
        #1; check(d_page == 15 && d_miss == 0);
        invalidate;
        start_walk;
        to_leaf;
        reject(1,0);
        check(d_miss == 15 && writes == 3);

        // Aligned 4 MiB leaf. A/D are updated in the root PTE itself.
        privilege = M;
        sum = 0;
        mxr = 0;
        root_pte = SP;
        invalidate;
        start_walk;
        finish_leaf(1,SP | 32'hc0);
        check(dpa[31:0] == {10'h204,VA[21:12],12'h004} && !stall && writes == 4);
        check(root_pte == (SP | 32'hc0));

        // No A/D side effects for malformed, invalid or disallowed PTEs.
        bad_root(SP | 32'h400);
        bad_root(0);
        bad_root(32'h5);
        bad_root(POINTER | 32'h10);
        bad_root(POINTER | 32'h40);
        bad_root(POINTER | 32'h80);
        bad_leaf(POINTER);
        bad_leaf({F1,2'b00,8'h03});
        bad_leaf({F1,2'b00,8'h05});
        store = 0;
        bad_leaf({F1,2'b00,8'h13});
        bad_leaf({F1,2'b00,8'h09});
        check(writes == 4);

        // Page walks outside board RAM fault as physical accesses. Also
        // reject a translated PA above 4 GiB instead of wrapping on the bus.
        root_pte = {22'h087fff + 22'd1,2'b00,8'h01};
        invalidate;
        start_walk;
        tick;
        check(walking && stall && pt_addr == {20'h88000,VA[21:12],2'b0});
        reject(0,1);
        satp = VM | 32'h100000;
        privilege = S;
        invalidate;
        start_walk;
        reject(1,1);
        satp = VM;
        root_pte = POINTER;
        leaf_pte = {22'h181025,2'b00,8'h4b};
        need_data = 0;
        invalidate;
        start_walk;
        to_leaf;
        finish_leaf(0,leaf_pte);
        check(!i_page && i_access && !stall);
        privilege = M;
        need_data = 1;
        start_walk;
        to_leaf;
        finish_leaf(0,leaf_pte);
        check(d_access == 15 && d_page == 0 && d_miss == 0 && !stall);

        // Cancel at the last possible edge before writing A or refilling.
        leaf_pte = {F0,2'b00,8'h03};
        invalidate;
        start_walk;
        to_leaf;
        check(pt_write && refill);
        invalidate;
        check(d_miss == 15 && writes == 4);
        start_walk;
        to_leaf;
        reset = 1;
        tick;
        reset = 0;
        check(!walking && d_miss == 15 && writes == 4 && leaf_pte[7:0] == 3);
        $display("PASS m6_mmu %0d checks, %0d PTE updates", checks, writes);
        $finish;
    end
endmodule

`default_nettype wire
