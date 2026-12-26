`timescale 1ns/1ps
`default_nettype none

// iverilog -g2005 -Wall -s tb_m6_csr -o csr.vvp m6_csr.v tb_m6_csr.v
// vvp csr.vvp
module tb_m6_csr;
    localparam [1:0] U = 0, S = 1, M = 3;
    localparam [31:0] MRET = 32'h30200073, SRET = 32'h10200073;
    localparam [31:0] WFI = 32'h10500073, FENCE_VMA = 32'h12208073;
    reg clk = 0, reset = 1, timer_irq = 0, software_irq = 0, trap = 0, stall = 0;
    reg [31:0] pc = 32'h80000402, insn = 0, rs1 = 0, reason = 0, bad = 0;
    reg [63:0] ticks = 64'h12345678_9abcdef0;
    reg [2:0] retired = 0;
    wire pending, csr_valid, returning, wait_hint, machine, sfence, flush, sum, mxr;
    wire [1:0] privilege, data_priv;
    wire [31:0] interrupt_code, handler, read_value, return_pc, satp, status;
    m6_csr dut (
        .clk(clk), .reset(reset), .stall(stall), .pc(pc), .insn(insn),
        .rs1(rs1), .ticks(ticks), .timer_irq(timer_irq), .software_irq(software_irq),
        .retired(retired), .trap(trap), .reason(reason), .bad(bad), .pending(pending),
        .interrupt_code(interrupt_code), .handler(handler), .csr_valid(csr_valid),
        .returning(returning), .wait_hint(wait_hint), .read_value(read_value),
        .return_pc(return_pc), .machine(machine), .privilege(privilege),
        .data_priv(data_priv), .satp(satp), .status(status), .sfence(sfence),
        .flush(flush), .sum(sum), .mxr(mxr)
    );
    always #5 clk = ~clk;

    integer checks = 0;
    task check;
        input condition;
        begin
            checks = checks + 1;
            if (condition !== 1'b1) begin
                $display("FAIL %0d insn=%h read=%h priv=%d status=%h pending=%b handler=%h",
                         checks, insn, read_value, privilege, status, pending, handler);
                $finish_and_return(1);
            end
        end
    endtask
    task tick;
        begin @(posedge clk); #1; end
    endtask
    task access;
        input [11:0] csr;
        input [2:0] fn;
        input [4:0] source;
        input [31:0] value;
        input allowed, commit;
        begin
            insn = {csr, source, fn, 5'd2, 7'h73};
            rs1 = value;
            retired = {2'b0,commit};
            #1;
            check(csr_valid == allowed);
            check(flush == (csr == 12'h180 && allowed && commit && !stall &&
                             (fn[1:0] == 1 || source != 0)));
            tick;
            retired = 0;
        end
    endtask
    task write_csr;
        input [11:0] csr;
        input [31:0] value;
        begin access(csr, 1, 1, value, 1, 1); end
    endtask
    task read_csr;
        input [11:0] csr;
        input [31:0] expected;
        begin
            access(csr, 2, 0, 0, 1, 0);
            check(read_value == expected);
        end
    endtask
    task denied;
        input [11:0] csr;
        begin access(csr, 2, 0, 0, 0, 0); end
    endtask
    task probe;
        input [31:0] opcode;
        input is_return, is_wait, is_fence;
        begin
            insn = opcode;
            #1;
            check(!csr_valid && returning == is_return && wait_hint == is_wait &&
                  sfence == is_fence && !flush);
            tick;
        end
    endtask
    task resume;
        input [31:0] opcode, saved_pc;
        input [1:0] mode;
        begin
            insn = opcode;
            retired = 1;
            #1;
            check(returning && return_pc == saved_pc);
            tick;
            retired = 0;
            check(privilege == mode && machine == (mode == M));
        end
    endtask
    task enter;
        input [31:0] cause, value, destination;
        input [1:0] mode;
        begin
            reason = cause;
            bad = value;
            trap = 1;
            #1;
            check(handler == destination && !flush);
            tick;
            trap = 0;
            retired = 0;
            check(privilege == mode);
        end
    endtask

    initial begin
        tick;
        reset = 0;
        check(machine && !pending && !flush && satp == 0);
        // Cycles count stalls. Retirement is suppressed on stalls.
        retired = 4;
        tick;
        stall = 1;
        tick;
        stall = 0;
        write_csr(12'h320, 5);
        read_csr(12'hb00, 3);
        read_csr(12'hb02, 5);
        write_csr(12'hb80, 1);
        write_csr(12'hb00, 32'hffffffff);
        write_csr(12'hb82, 2);
        write_csr(12'hb02, 32'hfffffffc);
        write_csr(12'h320, 0);
        insn = 32'h13;
        retired = 4;
        tick;
        write_csr(12'h320, 5);
        read_csr(12'hc00, 1);
        read_csr(12'hc80, 2);
        read_csr(12'hc02, 1);
        read_csr(12'hc82, 3);
        read_csr(12'hc01, 32'h9abcdef0);
        read_csr(12'hc81, 32'h12345678);
        read_csr(12'h301, 32'h40141105);

        // Non-retiring writes, readonly CSRs and zimm versus register forms.
        write_csr(12'h340, 32'h12340000);
        access(12'h340, 1, 1, 32'hffffffff, 1, 0);
        access(12'h340, 2, 0, 32'hffffffff, 1, 1);
        access(12'h340, 3, 0, 32'hffffffff, 1, 1);
        access(12'h340, 6, 7, 0, 1, 1);
        access(12'h340, 7, 2, 32'hffffffff, 1, 1);
        read_csr(12'h340, 32'h12340005);
        access(12'hf14, 7, 0, 0, 1, 1);
        access(12'hf14, 1, 0, 0, 0, 0);
        access(12'hc00, 2, 1, 0, 0, 0);
        denied(12'h777);

        // Legacy M-mode boot, software interrupt priority and IALIGN=16.
        write_csr(12'h305, 32'h1001);
        write_csr(12'h304, 32'hffffffff);
        timer_irq = 1;
        software_irq = 1;
        read_csr(12'h304, 32'h2aa);
        read_csr(12'h344, 32'h88);
        check(!pending);
        write_csr(12'h300, 8);
        check(pending && interrupt_code == 32'h80000003);
        enter(interrupt_code, 0, 32'h100c, M);
        check(!pending && return_pc == pc);
        read_csr(12'h300, 32'h1880);
        read_csr(12'h342, 32'h80000003);
        software_irq = 0;
        resume(MRET, pc, M);
        check(pending && interrupt_code == 32'h80000007);
        enter(interrupt_code, 0, 32'h101c, M);
        timer_irq = 0;
        resume(MRET, pc, M);
        write_csr(12'h302, 32'hffffffff);
        write_csr(12'h303, 32'hffffffff);
        read_csr(12'h302, 32'hb3ff);
        read_csr(12'h303, 32'h222);
        write_csr(12'h302, 32'h2100);
        write_csr(12'h105, 32'h2001);

        // MPRV controls data accesses but never delegates M-originated faults.
        write_csr(12'h300, 32'h007e0800);
        check(data_priv == S && machine && sum && mxr);
        probe(FENCE_VMA, 0, 0, 1);
        probe(WFI, 0, 1, 0);
        write_csr(12'h180, 32'hffffffff);
        read_csr(12'h180, 32'hffffffff);
        stall = 1;
        write_csr(12'h180, 0);
        stall = 0;
        check(satp == 32'hffffffff);
        // A trap cancels even a purportedly retiring SATP write.
        retired = 1;
        enter(13, 32'h4010, 32'h1000, M);
        check(satp == 32'hffffffff);
        read_csr(12'h343, 32'h4010);
        write_csr(12'h341, 32'h80000803);
        write_csr(12'h300, 32'h007e0800);
        resume(MRET, 32'h80000802, S);
        check(!status[17] && data_priv == S && sum && mxr);
        denied(12'h300);
        denied(12'h180);
        probe(FENCE_VMA, 0, 0, 0);
        probe(WFI, 0, 0, 0);
        probe(SRET, 0, 0, 0);
        probe(MRET, 0, 0, 0);
        write_csr(12'h100, 0);
        check(status == 32'h00700080 && !sum && !mxr);
        enter(9, 0, 32'h1000, M);

        // Normal S-mode and full ASID readback with conservative invalidation.
        write_csr(12'h306, 3);
        write_csr(12'h300, 32'h802);
        resume(MRET, pc, S);
        write_csr(12'h180, 32'hcac81234);
        read_csr(12'h180, 32'hcac81234);
        access(12'h180, 2, 0, 0, 1, 1);
        write_csr(12'h180, 32'h80081234);
        check(satp == 32'h80081234);
        probe(32'h12000073, 0, 0, 1);
        probe(FENCE_VMA, 0, 0, 1);
        retired = 1;
        stall = 1;
        #1; check(!flush);
        tick;
        stall = 0;
        #1; check(flush);
        tick;
        retired = 0;
        probe(32'h120000f3, 0, 0, 0);
        probe(WFI, 0, 1, 0);
        write_csr(12'h106, 6);
        read_csr(12'hc00, 1);
        denied(12'hc02);
        read_csr(12'h104, 32'h222);

        // Firmware turns MTIP into STIP. S-mode cannot clear STIP via sip.
        timer_irq = 1;
        #1; check(!status[3] && pending && interrupt_code == 32'h80000007);
        enter(interrupt_code, 0, 32'h101c, M);
        timer_irq = 0;
        write_csr(12'h344, 32'h20);
        check(!pending);
        resume(MRET, pc, S);
        check(pending && interrupt_code == 32'h80000005);
        enter(interrupt_code, 0, 32'h2014, S);
        read_csr(12'h100, 32'h120);
        read_csr(12'h142, 32'h80000005);
        write_csr(12'h144, 0);
        read_csr(12'h144, 32'h20);
        write_csr(12'h104, 2);
        resume(SRET, pc, S);
        check(!pending);
        write_csr(12'h144, 2);
        check(pending && interrupt_code == 32'h80000001);
        software_irq = 1;
        #1; check(pending && interrupt_code == 32'h80000003);
        enter(interrupt_code, 0, 32'h100c, M);
        software_irq = 0;
        read_csr(12'h304, 32'h8a);
        write_csr(12'h344, 0);
        resume(MRET, pc, S);

        // User counter access is the intersection of M and S enables.
        // Delegation records previous privilege and preserves halfword PCs.
        write_csr(12'h141, 32'h4023);
        write_csr(12'h100, 0);
        resume(SRET, 32'h4022, U);
        denied(12'h300);
        denied(12'h100);
        denied(12'h180);
        denied(12'hc00);
        denied(12'hc82);
        read_csr(12'hc01, 32'h9abcdef0);
        read_csr(12'hc81, 32'h12345678);
        probe(WFI, 0, 0, 0);
        probe(SRET, 0, 0, 0);
        probe(FENCE_VMA, 0, 0, 0);
        pc = 32'h4022;
        enter(13, 32'hdead0123, 32'h2000, S);
        read_csr(12'h141, pc);
        read_csr(12'h142, 13);
        read_csr(12'h143, 32'hdead0123);
        check(!status[8] && !status[1]);
        write_csr(12'h144, 2);
        check(!pending);
        resume(SRET, pc, U);
        check(pending && interrupt_code == 32'h80000001);
        enter(interrupt_code, 0, 32'h2004, S);
        write_csr(12'h144, 0);
        resume(SRET, pc, U);
        enter(8, 0, 32'h2000, S);
        read_csr(12'h142, 8);
        $display("PASS m6_csr %0d checks", checks);
        $finish;
    end
endmodule
`default_nettype wire
