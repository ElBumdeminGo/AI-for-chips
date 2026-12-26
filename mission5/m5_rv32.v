`timescale 1ns/1ps
`default_nettype none
// In-order, two-wide RV32IMA core. Both instructions must be available in
// the same cycle. The word-wide data port reads before writing at the edge.
// A hart has exclusive access to RAM. No other writer can invalidate an LR.
module m5_rv32 #(parameter [31:0] RESET_PC = 32'h80000000) (
    input wire clk, reset, wide,
    input wire [31:0] dtb,
    output reg [31:0] pc,
    input wire [63:0] code,
    input wire fault_i, fault_next,
    output wire valid,
    output wire [31:0] address, wdata,
    output wire [3:0] mask,
    input wire [31:0] rdata,
    input wire fault_d,
    input wire [63:0] ticks,
    input wire timer_irq, software_irq,
    output wire [1:0] retired,
    output wire trap, machine,
    output wire [31:0] reason, bad
);
    reg [31:0] x [0:31];
    wire [31:0] i0 = code[31:0], i1 = code[63:32];
    wire [4:0] rd0 = i0[11:7], rd1 = i1[11:7];
    wire [4:0] ra = i0[19:15], rb = i0[24:20], rc = i1[19:15], re = i1[24:20];
    wire [31:0] a = ra == 0 ? 0 : x[ra];
    wire [31:0] b = rb == 0 ? 0 : x[rb];
    wire legal0, wr0, br0, take0, mem0, st0, mis0;
    wire legal1, wr1, br1, take1, mem1, st1, mis1;
    wire [31:0] alu0, target0, addr0, value0, load0;
    wire [31:0] alu1, target1, addr1, value1, load1;
    wire [3:0] mask0, mask1;
    m5_lane older(
        .pc(pc), .insn(i0), .a(a), .b(b), .legal(legal0), .we(wr0),
        .result(alu0), .branch(br0), .taken(take0), .target(target0),
        .memory(mem0), .store(st0), .addr(addr0), .mask(mask0), .wdata(value0),
        .misaligned(mis0), .rdata(rdata), .load_data(load0)
    );
    // Same-cycle bypass never consumes RAM data. Keep a conservative load
    // interlock even if a bit field is actually part of an immediate.
    wire dep_a = wr0 && rd0 == rc, dep_b = wr0 && rd0 == re;
    wire [31:0] c = rc == 0 ? 0 : dep_a ? alu0 : x[rc];
    wire [31:0] e = re == 0 ? 0 : dep_b ? alu0 : x[re];
    m5_lane younger(
        .pc(pc + 32'd4), .insn(i1), .a(c), .b(e), .legal(legal1), .we(wr1),
        .result(alu1), .branch(br1), .taken(take1), .target(target1),
        .memory(mem1), .store(st1), .addr(addr1), .mask(mask1), .wdata(value1),
        .misaligned(mis1), .rdata(rdata), .load_data(load1)
    );
    wire math_op = i0[6:0] == 7'h33 && i0[31:25] == 1;
    wire [31:0] math_value;
    m5_math arithmetic(.fn(i0[14:12]), .a(a), .b(b), .result(math_value));
    wire amo, amo_write;
    wire [31:0] amo_result, amo_data;
    wire csr, pending, mret, wfi;
    wire [31:0] interrupt_code, handler, return_pc, csr_value;
    m5_csr control(
        .clk(clk), .reset(reset), .pc(pc), .insn(i0), .rs1(a),
        .ticks(ticks), .timer_irq(timer_irq), .software_irq(software_irq),
        .retired(retired), .trap(trap), .reason(reason), .bad(bad),
        .pending(pending), .interrupt_code(interrupt_code), .handler(handler),
        .csr_valid(csr), .returning(mret), .wait_hint(wfi), .read_value(csr_value),
        .return_pc(return_pc), .machine(machine)
    );
    wire fence = i0[6:0] == 7'h0f && i0[14:13] == 0;
    wire ecall = i0 == 32'h00000073;
    wire ebreak = i0 == 32'h00100073;
    wire unsupported = !(legal0 || math_op || amo || csr || fence || wfi || mret || ecall || ebreak);
    wire first_jump = br0 && take0;
    wire second_jump = br1 && take1;
    wire first_mis = first_jump && |target0[1:0];
    wire second_mis = second_jump && |target1[1:0];
    wire bad_align = mis0 || (amo && |a[1:0]);
    wire write_access = st0 || (amo && i0[31:27] != 2);
    // Never pair a store with a potentially stale instruction it rewrites.
    // Defer any fault in the second lane until it reaches the head.
    wire eligible = wide && legal0 && legal1 && !first_jump && !fault_next &&
                    !mis1 && !second_mis && !(mem0 && (mem1 || dep_a || dep_b)) &&
                    !(st0 && {addr0[31:2],2'b0} == pc + 32'd4);
    assign address = amo ? a : mem0 ? addr0 : eligible && mem1 ? addr1 : 0;
    wire access_fault = (amo || mem0) && fault_d;
    wire pair_ok = eligible && !(mem1 && fault_d);
    assign trap = !reset && (pending || fault_i || unsupported || first_mis ||
                             ecall || ebreak || bad_align || access_fault);
    assign reason = pending ? interrupt_code : fault_i ? 32'd1 :
                    unsupported ? 32'd2 : first_mis ? 32'd0 :
                    ebreak ? 32'd3 : ecall ? (machine ? 32'd11 : 32'd8) :
                    bad_align ? (write_access ? 32'd6 : 32'd4) :
                    access_fault ? (write_access ? 32'd7 : 32'd5) : 0;
    assign bad = pending ? 0 : fault_i ? pc : unsupported ? i0 :
                 first_mis ? target0 : ebreak ? pc : (bad_align || access_fault) ? address : 0;
    wire go = !reset && !trap;
    wire second = go && pair_ok;
    assign retired = second ? 2 : go ? 1 : 0;
    assign valid = go && (amo || mem0 || (pair_ok && mem1));
    assign mask = !valid ? 0 : amo ? {4{amo_write}} : mem0 ? mask0 : mask1;
    assign wdata = amo ? amo_data : mem0 ? value0 : value1;
    m5_amo atomics(
        .clk(clk), .reset(reset), .clear(trap || (go && (mret || st0 || (pair_ok && st1)))),
        .commit(go), .insn(i0), .addr(a), .data(b), .old(rdata), .legal(amo),
        .writing(amo_write), .next(amo_data), .result(amo_result)
    );
    wire [31:0] result0 = amo ? amo_result : math_op ? math_value : csr ? csr_value :
                          mem0 ? load0 : alu0;
    wire write0 = (wr0 || amo || math_op || csr) && rd0 != 0;
    wire write1 = second && wr1;
    always @(posedge clk) begin
        if (reset) begin
            pc <= RESET_PC;
            x[10] <= 0;  // hart 0
            x[11] <= dtb;
        end else if (trap) begin
            pc <= handler;
        end else begin
            pc <= mret ? return_pc : first_jump ? target0 :
                  (second && second_jump) ? target1 : pc + (second ? 32'd8 : 32'd4);
            if (write0 && !(write1 && rd0 == rd1)) x[rd0] <= result0;
            if (write1) x[rd1] <= mem1 ? load1 : alu1;
        end
    end
endmodule
`default_nettype wire
