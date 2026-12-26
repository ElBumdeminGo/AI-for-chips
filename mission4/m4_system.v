`timescale 1ns/1ps
`default_nettype none
// Single-core EL1h/EL0t profile. System instructions execute alone.
// Only the IRQ mask and NZCV are mutable in PSTATE. See m4_design.md.
module m4_system #(parameter SYSTEM=1, parameter [31:0] CNTFRQ=1000000) (
    input wire clk, reset, irq, empty,
    input wire [31:0] insn,
    input wire [63:0] pc, rt, sp,
    input wire [3:0] nzcv,
    input wire commit, trap, interrupt, fp_access, align_data, align_pc,
    input wire [5:0] ifault, dfault,
    input wire [63:0] bad_va,
    input wire writing,
    output wire sys, svc, sys_ready, irq_pending, allow_fp, we_gpr,
    output reg [63:0] result,
    output wire control, swap_sp, set_flags,
    output wire [63:0] target, next_sp,
    output wire [3:0] next_flags,
    output reg user,
    output wire mmu_on, flush, invalidate_i,
    output reg [63:0] ttbr
);
    reg [63:0] elr, spsr, esr, far_addr, vbar, sp0, sp1, tpidr, mair;
    reg mask_irq, translation;
    reg [1:0] fpen;
    reg [63:0] counter, compare;
    reg [1:0] ctl;
    wire expired = ctl[0] && counter >= compare;
    // Remember a pulse even when a memory operation or WFI owns the head.
    // Multiple external pulses before service coalesce into one request.
    reg pending;
    always @(posedge clk) begin
        if (reset || (trap && interrupt)) pending <= 0;
        else if (irq) pending <= 1;
    end
    wire wake = irq || pending || (expired && !ctl[1]);
    assign irq_pending = SYSTEM && !mask_irq && wake;
    assign mmu_on = SYSTEM && translation;
    assign allow_fp = !SYSTEM || fpen == 3 || (!user && fpen == 1);

    // Key on the MRS form. Register permissions are checked before issue.
    wire [31:0] key = (insn & 32'hffffffE0) | 32'h00200000;
    wire read_sys = insn[21];
    reg known, read_only, public_reg;
    always @* begin
        known = 1;
        read_only = 0;
        public_reg = 0;
        result = 0;
        case (key)
            32'hd538c000: result = vbar;
            32'hd5384020: result = elr;
            32'hd5384000: result = spsr;
            32'hd5385200: result = esr;
            32'hd5386000: result = far_addr;
            32'hd5384100: result = sp0;
            32'hd5381000: result = {63'b0,translation};
            32'hd5382000: result = ttbr;
            32'hd5382040: result = 64'd25;  // T0SZ fixed at 25
            32'hd538a200: result = mair;
            32'hd5381040: result = {42'b0,fpen,20'b0};
            32'hd5384240: begin result = 64'd4; read_only = 1; end
            32'hd53b4220: result = {56'b0,mask_irq,7'b0};
            32'hd53b4200: begin result = {32'b0,nzcv,28'b0}; public_reg = 1; end
            32'hd53b4400: begin result = 64'h02000000; public_reg = allow_fp; end
            32'hd53bd040: begin result = tpidr; public_reg = 1; end
            32'hd53be020: begin result = counter; read_only = 1; public_reg = 1; end
            32'hd53be000: begin result = {32'b0,CNTFRQ}; read_only = 1; public_reg = 1; end
            32'hd53be240: result = compare;
            32'hd53be200: result = (compare - counter) & 64'hffffffff;
            32'hd53be220: result = {61'b0,expired,ctl};
            default: known = 0;
        endcase
    end
    wire reg_op = known && (!user || public_reg) && (read_sys || !read_only);
    wire eret = !user && insn == 32'hd69f03e0 &&
                (spsr[3:0] == 0 || spsr[3:0] == 5) && elr[1:0] == 0;
    wire isb = insn == 32'hd5033fdf;
    wire barrier = (insn & 32'hfffff0df) == 32'hd503309f;
    wire tlbi = !user && insn == 32'hd508871f;
    wire iallu = !user && insn == 32'hd508751f;
    wire daifset = !user && insn == 32'hd50342df;
    wire daifclr = !user && insn == 32'hd50342ff;
    wire wfi = !user && insn == 32'hd503207f;
    assign svc = SYSTEM && (insn & 32'hffe0001f) == 32'hd4000001;
    assign sys = SYSTEM && (reg_op || eret || isb || barrier || tlbi || iallu ||
                            daifset || daifclr || wfi);
    wire write_reg = reg_op && !read_sys;
    wire change_maps = write_reg && (key == 32'hd5381000 || key == 32'hd5382000 ||
                                      key == 32'hd5382040);
    wire drain = barrier || tlbi || iallu || change_maps;
    assign sys_ready = (!drain || empty) && (!wfi || wake);
    assign flush = commit && sys && (tlbi || change_maps);
    assign invalidate_i = commit && sys && iallu;
    assign we_gpr = reg_op && read_sys;
    assign control = trap || (commit && sys && (eret || isb || tlbi || change_maps || iallu));
    wire [63:0] vector_base = vbar + (user ? 64'h400 : 64'h200);
    assign target = trap ? (vector_base + (interrupt ? 64'h80 : 0)) :
                    eret ? elr : pc + 4;
    wire returning = commit && sys && eret;
    assign swap_sp = (trap && user) || (returning && spsr[3:0] == 0);
    assign next_sp = trap ? sp1 : sp0;
    assign set_flags = returning || (commit && sys && write_reg && key == 32'hd53b4200);
    assign next_flags = returning ? spsr[31:28] : rt[31:28];

    // SVC resumes at the next PC. Faults and asynchronous exceptions restart
    // the head instruction. Invalid encodings have ESR.EC = 0.
    wire [5:0] ec = |ifault ? (user ? 6'h20 : 6'h21) :
                    align_pc ? 6'h22 : fp_access ? 6'h07 :
                    (|dfault || align_data) ? (user ? 6'h24 : 6'h25) :
                    svc ? 6'h15 : 6'h00;
    wire [24:0] iss = |ifault ? {19'b0,ifault} :
                      (|dfault || align_data) ? {18'b0,writing,align_data ? 6'h21 : dfault} :
                      svc ? {9'b0,insn[20:5]} : 25'b0;

    always @(posedge clk) begin
        if (reset) begin
            elr <= 0; spsr <= 0; esr <= 0; far_addr <= 0; vbar <= 0;
            sp0 <= 0; sp1 <= 0; tpidr <= 0; mair <= 0;
            mask_irq <= 1; user <= 0; translation <= 0; ttbr <= 0;
            fpen <= 0; counter <= 0; compare <= 0; ctl <= 0;
        end else begin
            counter <= counter + 1;
            if (trap) begin
                elr <= (svc && !interrupt) ? pc + 4 : pc;
                spsr <= {32'b0,nzcv,20'd0,mask_irq,3'b0,user ? 4'h0 : 4'h5};
                if (!interrupt) begin
                    esr <= {32'b0,ec,1'b1,iss};
                    if (|ifault) far_addr <= pc;
                    else if (align_data || align_pc || |dfault) far_addr <= bad_va;
                end
                if (user) sp0 <= sp;
                user <= 0;
                mask_irq <= 1;
            end else if (commit && sys) begin
                if (eret) begin
                    if (spsr[3:0] == 0) sp1 <= sp;
                    user <= spsr[3:0] == 0;
                    mask_irq <= spsr[7];
                end
                if (daifset || daifclr) mask_irq <= daifset;
                if (write_reg) begin
                    case (key)
                        32'hd538c000: vbar <= {rt[63:11],11'b0};
                        32'hd5384020: elr <= rt;
                        32'hd5384000: spsr <= rt & 64'hf000008f;
                        32'hd5385200: esr <= rt & 64'hffffffff;
                        32'hd5386000: far_addr <= rt;
                        32'hd5384100: sp0 <= rt;
                        32'hd5381000: translation <= rt[0];
                        32'hd5382000: ttbr <= {16'b0,rt[47:12],12'b0};
                        32'hd538a200: mair <= rt;
                        32'hd5381040: fpen <= rt[21:20];
                        32'hd53b4220: mask_irq <= rt[7];
                        32'hd53bd040: tpidr <= rt;
                        32'hd53be240: compare <= rt;
                        32'hd53be200: compare <= counter + {{32{rt[31]}},rt[31:0]};
                        32'hd53be220: ctl <= rt[1:0];
                    endcase
                end
            end
        end
    end
endmodule
`default_nettype wire
