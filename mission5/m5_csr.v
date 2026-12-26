`timescale 1ns/1ps
`default_nettype none
// RV32 machine and user modes, bare addressing. One hart and one timer.
// CSR side effects are synchronous and occur only on retirement.
module m5_csr (
    input wire clk, reset,
    input wire [31:0] pc, insn, rs1,
    input wire [63:0] ticks,
    input wire timer_irq, software_irq,
    input wire [1:0] retired,
    input wire trap,
    input wire [31:0] reason, bad,
    output wire pending,
    output wire [31:0] interrupt_code,
    output wire [31:0] handler,
    output wire csr_valid, returning, wait_hint,
    output reg [31:0] read_value,
    output wire [31:0] return_pc,
    output reg machine
);
    reg [31:0] status, ie, vector, scratch, epc, cause, tval, counteren, inhibit;
    reg [63:0] cycles, instret;
    wire [31:0] ip = {24'b0,timer_irq,3'b0,software_irq,3'b0};
    wire [31:0] enabled = ie & ip;
    assign pending = (!machine || status[3]) && |enabled;
    assign interrupt_code = enabled[3] ? 32'h80000003 : 32'h80000007;
    assign handler = {vector[31:2],2'b00} +
        ((vector[0] && reason[31]) ? {25'b0,reason[4:0],2'b0} : 32'b0);
    assign return_pc = epc;
    assign returning = machine && insn == 32'h30200073;
    // Treat WFI as a hint. The timer continues at the same rate in both modes.
    assign wait_hint = machine && insn == 32'h10500073;

    wire [11:0] num = insn[31:20];
    wire [31:0] operand = insn[14] ? {27'd0,insn[19:15]} : rs1;
    wire [1:0] op = insn[13:12];
    wire modify = op == 1 || insn[19:15] != 0;
    wire [31:0] updated = op == 1 ? operand :
                          op == 2 ? read_value | operand : read_value & ~operand;
    reg known;
    always @* begin
        known = 1;
        read_value = 0;
        case (num)
            12'h300: read_value = status;
            12'h301: read_value = 32'h40101101;  // RV32IMAU
            12'h304: read_value = ie;
            12'h305: read_value = vector;
            12'h306: read_value = counteren;
            12'h310: read_value = 0;
            12'h320: read_value = inhibit;
            12'h340: read_value = scratch;
            12'h341: read_value = epc;
            12'h342: read_value = cause;
            12'h343: read_value = tval;
            12'h344: read_value = ip;
            12'hb00: read_value = cycles[31:0];
            12'hb80: read_value = cycles[63:32];
            12'hb02: read_value = instret[31:0];
            12'hb82: read_value = instret[63:32];
            12'hc00, 12'hc80: begin
                known = machine || counteren[0];
                read_value = num[7] ? cycles[63:32] : cycles[31:0];
            end
            12'hc01, 12'hc81: begin
                known = machine || counteren[1];
                read_value = num[7] ? ticks[63:32] : ticks[31:0];
            end
            12'hc02, 12'hc82: begin
                known = machine || counteren[2];
                read_value = num[7] ? instret[63:32] : instret[31:0];
            end
            12'hf11, 12'hf12, 12'hf13, 12'hf14, 12'hf15: read_value = 0;
            default: known = 0;
        endcase
    end
    assign csr_valid = insn[6:0] == 7'h73 && op != 0 && known &&
                       (machine || num[9:8] == 0) && (!modify || num[11:10] != 3);
    wire writing = (|retired) && csr_valid && modify;
    always @(posedge clk) begin
        if (reset) begin
            machine <= 1;
            status <= 0; ie <= 0; vector <= 0; scratch <= 0;
            epc <= 0; cause <= 0; tval <= 0; counteren <= 0; inhibit <= 0;
            cycles <= 0; instret <= 0;
        end else begin
            if (!inhibit[0]) cycles <= cycles + 1;
            if (!inhibit[2]) instret <= instret + {62'b0,retired};
            if (trap) begin
                epc <= pc;
                tval <= bad;
                cause <= reason;
                status[12:11] <= {2{machine}};
                status[7] <= status[3];
                status[3] <= 0;
                machine <= 1;
            end else if ((|retired) && returning) begin
                machine <= status[12];
                status[12:11] <= 0;
                status[7] <= 1;
                status[3] <= status[7];
                if (!status[12]) status[17] <= 0;
            end else if (writing) begin
                case (num)
                    12'h300: status <= (updated & 32'h00020088) |
                                       ((&updated[12:11]) ? 32'h1800 : 32'd0);
                    12'h304: ie <= updated & 32'h88;
                    12'h305: vector <= {updated[31:2],1'b0,updated[0]};
                    12'h306: counteren <= updated & 7;
                    12'h320: inhibit <= updated & 5;
                    12'h340: scratch <= updated;
                    12'h341: epc <= {updated[31:2],2'b0};
                    12'h342: cause <= updated;
                    12'h343: tval <= updated;
                    12'hb00: cycles[31:0] <= updated;
                    12'hb80: cycles[63:32] <= updated;
                    12'hb02: instret[31:0] <= updated;
                    12'hb82: instret[63:32] <= updated;
                    default: ;
                endcase
            end
        end
    end
endmodule
`default_nettype wire
