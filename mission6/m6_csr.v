`timescale 1ns/1ps
`default_nettype none

// RV32IMAC, M/S/U, IALIGN=16. One hart with MTIP and MSIP inputs.
// M firmware injects STIP through mip and clears it when rearming the
// timer. The core supplies the selected trap reason, PC and fault value.
// CSR, fence and return instructions execute alone. Decodes stay live
// while stalled, but no architectural updates occur except cycle counting.
module m6_csr (
    input wire clk, reset, stall,
    input wire [31:0] pc, insn, rs1,
    input wire [63:0] ticks,
    input wire timer_irq, software_irq,
    input wire [2:0] retired,
    input wire trap,
    input wire [31:0] reason, bad,
    output wire pending,
    output wire [31:0] interrupt_code, handler,
    output wire csr_valid, returning, wait_hint,
    output reg [31:0] read_value,
    output wire [31:0] return_pc,
    output wire machine,
    output reg [1:0] privilege,
    output wire [1:0] data_priv,
    output reg [31:0] satp, status,
    output wire sfence, flush, sum, mxr
);
    localparam [1:0] U = 0, S = 1, M = 3;
    localparam [31:0] SSTATUS = 32'h000c0122; // MXR, SUM, SPP, SPIE, SIE
    localparam [31:0] MSTATUS = 32'h007e01aa; // same plus M controls, excluding MPP
    localparam [31:0] SUP_IRQ = 32'h222;      // SEIP, STIP, SSIP
    localparam [31:0] ALL_IRQ = 32'h2aa;      // add MTIP and MSIP

    reg [31:0] ie, soft_ip, medeleg, mideleg;
    reg [31:0] mtvec, mscratch, mepc, mcause, mtval, mcounteren;
    reg [31:0] stvec, sscratch, sepc, scause, stval, scounteren;
    reg [31:0] inhibit;
    reg [63:0] cycles, instret;
    assign machine = privilege == M;
    assign data_priv = status[17] ? status[12:11] : privilege;
    assign sum = status[18];
    assign mxr = status[19];

    // A higher privilege can interrupt a lower one independently of xIE.
    // Delegated interrupts are masked in M. Choose destination first, then
    // use the architectural priority order within that destination.
    wire [31:0] ip = soft_ip | {24'b0, timer_irq, 3'b0, software_irq, 3'b0};
    wire [31:0] enabled = ie & ip;
    wire [31:0] to_m = (!machine || status[3]) ? enabled & ~mideleg : 0;
    wire [31:0] to_s = (privilege == U || (privilege == S && status[1])) ?
                       enabled & mideleg : 0;
    wire [31:0] selected = |to_m ? to_m : to_s;
    assign pending = |selected;
    assign interrupt_code = selected[3] ? 32'h80000003 :
                            selected[7] ? 32'h80000007 :
                            selected[9] ? 32'h80000009 :
                            selected[1] ? 32'h80000001 : 32'h80000005;

    // M-originated exceptions never descend, including those taken with
    // MPRV set. Vectored offsets apply only to interrupt causes.
    wire delegate = !machine && !(|reason[30:5]) &&
                    (reason[31] ? mideleg[reason[4:0]] : medeleg[reason[4:0]]);
    wire [31:0] vector = delegate ? stvec : mtvec;
    assign handler = {vector[31:2], 2'b00} +
                     ((vector[0] && reason[31]) ? {25'b0,reason[4:0],2'b0} : 32'b0);

    wire mret = machine && insn == 32'h30200073;
    wire sret = (machine || (privilege == S && !status[22])) && insn == 32'h10200073;
    wire vm_access = machine || (privilege == S && !status[20]);
    assign returning = mret || sret;
    assign return_pc = sret ? sepc : mepc;
    assign sfence = vm_access && (insn & 32'hfe007fff) == 32'h12000073;
    // WFI is a hint. A supervisor request with TW set is rejected.
    assign wait_hint = (machine || (privilege == S && !status[21])) && insn == 32'h10500073;

    wire [11:0] num = insn[31:20];
    wire [31:0] operand = insn[14] ? {27'd0,insn[19:15]} : rs1;
    wire [1:0] op = insn[13:12];
    wire modify = op == 1 || insn[19:15] != 0;
    wire [31:0] updated = op == 1 ? operand :
                          op == 2 ? read_value | operand : read_value & ~operand;
    wire [31:0] allowed_counts = machine ? 32'h7 :
                                 privilege == S ? mcounteren : mcounteren & scounteren;
    reg known;
    always @* begin
        known = 1;
        read_value = 0;
        case (num)
            12'h100: read_value = status & SSTATUS;
            12'h104: read_value = ie & mideleg;
            12'h105: read_value = stvec;
            12'h106: read_value = scounteren;
            12'h140: read_value = sscratch;
            12'h141: read_value = sepc;
            12'h142: read_value = scause;
            12'h143: read_value = stval;
            12'h144: read_value = ip & mideleg;
            12'h180: begin read_value = satp; known = vm_access; end
            12'h300: read_value = status;
            12'h301: read_value = 32'h40141105; // RV32IMACSU, fixed extensions
            12'h302: read_value = medeleg;
            12'h303: read_value = mideleg;
            12'h304: read_value = ie;
            12'h305: read_value = mtvec;
            12'h306: read_value = mcounteren;
            12'h310: read_value = 0; // mstatush, little-endian
            12'h320: read_value = inhibit;
            12'h340: read_value = mscratch;
            12'h341: read_value = mepc;
            12'h342: read_value = mcause;
            12'h343: read_value = mtval;
            12'h344: read_value = ip;
            12'hb00: read_value = cycles[31:0];
            12'hb80: read_value = cycles[63:32];
            12'hb02: read_value = instret[31:0];
            12'hb82: read_value = instret[63:32];
            12'hc00, 12'hc80: begin
                known = allowed_counts[0];
                read_value = num[7] ? cycles[63:32] : cycles[31:0];
            end
            12'hc01, 12'hc81: begin
                known = allowed_counts[1];
                read_value = num[7] ? ticks[63:32] : ticks[31:0];
            end
            12'hc02, 12'hc82: begin
                known = allowed_counts[2];
                read_value = num[7] ? instret[63:32] : instret[31:0];
            end
            12'hf11, 12'hf12, 12'hf13, 12'hf14, 12'hf15: read_value = 0;
            default: known = 0;
        endcase
    end
    assign csr_valid = insn[6:0] == 7'h73 && op != 0 && known &&
                       privilege >= num[9:8] && (!modify || num[11:10] != 3);
    wire commit = !reset && !stall && !trap && |retired;
    wire writing = commit && csr_valid && modify;
    // Preserve all nine ASID bits. The MMU may conservatively invalidate
    // all entries, including on a selective SFENCE.VMA instruction.
    assign flush = (commit && sfence) || (writing && num == 12'h180);

    // Explicit counter writes replace that counter's implicit increment.
    // The other counter still advances unless separately inhibited.
    always @(posedge clk) begin
        if (reset) begin
            cycles <= 0;
            instret <= 0;
        end else begin
            if (writing && num == 12'hb00) cycles[31:0] <= updated;
            else if (writing && num == 12'hb80) cycles[63:32] <= updated;
            else if (!inhibit[0]) cycles <= cycles + 1;
            if (writing && num == 12'hb02) instret[31:0] <= updated;
            else if (writing && num == 12'hb82) instret[63:32] <= updated;
            else if (commit && !inhibit[2]) instret <= instret + {61'b0,retired};
        end
    end

    always @(posedge clk) begin
        if (reset) begin
            privilege <= M;
            status <= 0; ie <= 0; soft_ip <= 0; medeleg <= 0; mideleg <= 0;
            satp <= 0; inhibit <= 0;
            mtvec <= 0; mscratch <= 0; mepc <= 0; mcause <= 0; mtval <= 0; mcounteren <= 0;
            stvec <= 0; sscratch <= 0; sepc <= 0; scause <= 0; stval <= 0; scounteren <= 0;
        end else if (!stall) begin
            if (trap && delegate) begin
                sepc <= {pc[31:1],1'b0};
                stval <= bad;
                scause <= reason;
                status[8] <= privilege == S;
                status[5] <= status[1];
                status[1] <= 0;
                privilege <= S;
            end else if (trap) begin
                mepc <= {pc[31:1],1'b0};
                mtval <= bad;
                mcause <= reason;
                status[12:11] <= privilege;
                status[7] <= status[3];
                status[3] <= 0;
                privilege <= M;
            end else if (commit && mret) begin
                privilege <= status[12:11];
                status[12:11] <= U;
                status[7] <= 1;
                status[3] <= status[7];
                if (status[12:11] != M) status[17] <= 0;
            end else if (commit && sret) begin
                privilege <= status[8] ? S : U;
                status[8] <= 0;
                status[5] <= 1;
                status[1] <= status[5];
                status[17] <= 0;
            end else if (writing) begin
                case (num)
                    12'h100: status <= (status & ~SSTATUS) | (updated & SSTATUS);
                    12'h104: ie <= (ie & ~mideleg) | (updated & mideleg);
                    12'h105: stvec <= {updated[31:2],1'b0,updated[0]};
                    12'h106: scounteren <= updated & 7;
                    12'h140: sscratch <= updated;
                    12'h141: sepc <= {updated[31:1],1'b0};
                    12'h142: scause <= updated;
                    12'h143: stval <= updated;
                    12'h144: if (mideleg[1]) soft_ip[1] <= updated[1];
                    12'h180: satp <= updated;
                    12'h300: status <= (updated & MSTATUS) |
                                      (updated[12:11] == 2 ? 0 : updated & 32'h1800);
                    12'h302: medeleg <= updated & 32'h0000b3ff;
                    12'h303: mideleg <= updated & SUP_IRQ;
                    12'h304: ie <= updated & ALL_IRQ;
                    12'h305: mtvec <= {updated[31:2],1'b0,updated[0]};
                    12'h306: mcounteren <= updated & 7;
                    12'h320: inhibit <= updated & 5;
                    12'h340: mscratch <= updated;
                    12'h341: mepc <= {updated[31:1],1'b0};
                    12'h342: mcause <= updated;
                    12'h343: mtval <= updated;
                    12'h344: soft_ip <= updated & SUP_IRQ;
                    default: ;
                endcase
            end
        end
    end
endmodule

`default_nettype wire
