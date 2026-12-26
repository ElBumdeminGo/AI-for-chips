`timescale 1ns/1ps
`default_nettype none

// iverilog -g2005 -Wall -s tb_m5_csr -o csr.vvp m5_csr.v tb_m5_csr.v
// vvp csr.vvp
module tb_m5_csr;
    reg clk = 0, reset = 1, timer_irq = 0, software_irq = 0, trap = 0;
    reg [31:0] pc = 32'h80000400, insn = 0, rs1 = 0, reason = 0, bad = 0;
    reg [63:0] ticks = 64'h12345678_9abcdef0;
    reg [1:0] retired = 0;
    wire pending, csr_valid, returning, wait_hint, machine;
    wire [31:0] interrupt_code, handler, read_value, return_pc;
    m5_csr dut (
        .clk(clk), .reset(reset), .pc(pc), .insn(insn), .rs1(rs1), .ticks(ticks),
        .timer_irq(timer_irq), .software_irq(software_irq), .retired(retired),
        .trap(trap), .reason(reason), .bad(bad), .pending(pending),
        .interrupt_code(interrupt_code), .handler(handler), .csr_valid(csr_valid),
        .returning(returning), .wait_hint(wait_hint), .read_value(read_value),
        .return_pc(return_pc), .machine(machine)
    );
    always #5 clk = ~clk;

    integer checks = 0;
    task check;
        input condition;
        begin
            checks = checks + 1;
            if (condition !== 1'b1) begin
                $display("FAIL check %0d insn=%h read=%h M=%b pending=%b handler=%h",
                         checks, insn, read_value, machine, pending, handler);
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
            retired = commit;
            #1;
            check(csr_valid == allowed);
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
    task mret;
        input expected_machine;
        begin
            insn = 32'h30200073;
            #1;
            check(returning);
            retired = 1;
            tick;
            retired = 0;
            check(machine == expected_machine);
        end
    endtask

    initial begin
        tick;
        reset = 0;
        check(machine && !pending);
        // One idle cycle, two retired instructions, then the inhibit write
        // itself counts. All subsequent CSR reads happen while frozen.
        tick;
        retired = 2;
        tick;
        write_csr(12'h320, 5);
        read_csr(12'hb00, 3);
        read_csr(12'hb02, 3);
        write_csr(12'hb80, 1);
        write_csr(12'hb00, 32'hffffffff);
        write_csr(12'hb82, 2);
        write_csr(12'hb02, 32'hfffffffe);
        write_csr(12'h320, 0);
        insn = 32'h13;
        retired = 2;
        tick;
        write_csr(12'h320, 5);
        read_csr(12'hc00, 1);
        read_csr(12'hc80, 2);
        read_csr(12'hc02, 1);
        read_csr(12'hc82, 3);
        read_csr(12'hc01, 32'h9abcdef0);
        read_csr(12'hc81, 32'h12345678);

        // CSRRW only writes on retirement. CSRRS/CSRRC with zero source
        // are reads, including on read-only registers. Immediate forms
        // consume zimm instead of rs1 data.
        write_csr(12'h340, 32'h12340000);
        access(12'h340, 1, 1, 32'hffffffff, 1, 0);
        access(12'h340, 2, 0, 32'hffffffff, 1, 1);
        access(12'h340, 3, 0, 32'hffffffff, 1, 1);
        read_csr(12'h340, 32'h12340000);
        access(12'h340, 6, 7, 0, 1, 1);
        access(12'h340, 7, 2, 32'hffffffff, 1, 1);
        read_csr(12'h340, 32'h12340005);
        access(12'hf14, 2, 0, 0, 1, 1);
        access(12'hf14, 7, 0, 0, 1, 1);
        access(12'hf14, 1, 0, 0, 0, 0);
        access(12'hc00, 2, 1, 0, 0, 0);
        access(12'h777, 2, 0, 0, 0, 0);

        // Both sources enabled. MIE masks both in M mode. Machine
        // software interrupt has priority over machine timer interrupt.
        write_csr(12'h305, 32'h1001);
        write_csr(12'h304, 32'hffffffff);
        timer_irq = 1;
        software_irq = 1;
        read_csr(12'h304, 32'h88);
        read_csr(12'h344, 32'h88);
        check(!pending);
        write_csr(12'h300, 8);
        check(pending && interrupt_code == 32'h80000003);
        reason = interrupt_code;
        trap = 1;
        #1;
        check(handler == 32'h100c);
        tick;
        trap = 0;
        check(machine && !pending && return_pc == pc);
        read_csr(12'h300, 32'h1880);
        read_csr(12'h342, 32'h80000003);
        software_irq = 0;
        mret(1);
        check(pending && interrupt_code == 32'h80000007);
        reason = interrupt_code;
        #1;
        check(handler == 32'h101c);
        timer_irq = 0;

        // Return to U with only TIME enabled. Privileged instructions
        // and machine registers must be inaccessible. Lower privilege
        // cannot mask a machine interrupt by clearing MIE.
        write_csr(12'h306, 2);
        write_csr(12'h341, 32'h80000803);
        check(return_pc == 32'h80000800);
        write_csr(12'h300, 32'h20000);
        mret(0);
        check(!returning);
        insn = 32'h10500073;
        #1;
        check(!wait_hint);
        access(12'h300, 2, 0, 0, 0, 0);
        access(12'h340, 1, 1, 0, 0, 0);
        access(12'hc00, 2, 0, 0, 0, 0);
        access(12'hc82, 2, 0, 0, 0, 0);
        read_csr(12'hc01, 32'h9abcdef0);
        read_csr(12'hc81, 32'h12345678);
        timer_irq = 1;
        #1;
        check(pending);
        timer_irq = 0;

        // Synchronous exceptions ignore vectored offsets.
        pc = 32'h80000840;
        reason = 5;
        bad = 32'hbad0;
        trap = 1;
        #1;
        check(handler == 32'h1000);
        tick;
        trap = 0;
        check(machine && return_pc == pc);
        read_csr(12'h300, 0);
        read_csr(12'h342, 5);
        read_csr(12'h343, 32'hbad0);
        read_csr(12'h340, 32'h12340005);
        mret(0);
        $display("PASS m5_csr %0d checks", checks);
        $finish;
    end
endmodule

`default_nettype wire
