`timescale 1ns/1ps
`default_nettype none
// Linux board. One clock, always-ready instruction window and data word.
// Timing model: 16 MHz CPU, 1 MHz real-time counter, no host wall clock.
// The outside world supplies only SRAM and a byte-level serial link.
module m6_soc #(parameter RX_FIFO = 1) (
    input wire clk, reset, legacy,
    input wire [2:0] width,
    input wire [127:0] code,
    input wire [127:0] ramq,
    output wire [31:0] pc, ipa, satp, pt_addr, pt_data,
    input wire [31:0] pt_q,
    output wire walking, refill, pt_write, stall,
    output wire [127:0] dpa, busdata,
    output wire [15:0] strobes,
    input wire rxvalid,
    input wire [7:0] rx,
    output wire rxack, txvalid,
    output wire [7:0] tx,
    output wire [2:0] retired,
    output wire [1:0] privilege,
    output wire trap,
    output wire [31:0] reason, bad,
    output wire power
);
    // Legacy mode keeps Mission 5's 64 MiB decode, DTB and reset vector.
    function in_ram;
        input [31:0] physical;
        input small_ram;
        begin
            in_ram = physical[31:27] == 5'b10000 && !(small_ram && physical[26]);
        end
    endfunction
    wire [31:0] addr = dpa[31:0], data = busdata[31:0];
    wire [15:0] enables;
    wire [3:0] in_memory;
    genvar i;
    generate for (i=0; i<4; i=i+1) begin : sram_ports
        assign in_memory[i] = in_ram(dpa[32*i+:32],legacy);
        assign strobes[4*i+:4] = in_memory[i] ? enables[4*i+:4] : 0;
    end endgenerate
    wire uart = addr[31:3] == 29'h02000000;
    wire clint = addr[31:16] == 16'h1100;
    wire syscon = addr[31:12] == 20'h11100;
    wire [31:0] word = {addr[31:2],2'b00};
    wire valid;
    wire [3:0] mask = enables[3:0];
    wire store = valid && |mask;
    wire [7:0] byte_in = addr[1:0] == 3 ? data[31:24] :
                         addr[1:0] == 2 ? data[23:16] :
                         addr[1:0] == 1 ? data[15:8] : data[7:0];

    assign power = syscon && store && (data[15:0] == 16'h5555 || data[15:0] == 16'h7777);

    // Only polled 8250 registers. Loopback lets the Linux driver test MCR.
    reg [7:0] ier, lcr, mcr, scr, dll, dlm;
    reg fifo;
    wire dlab = lcr[7];
    assign txvalid = store && uart && addr[2:0] == 0 && !dlab && !mcr[4];
    assign tx = byte_in;
    wire read_rx = valid && !(|mask) && uart && addr[2:0] == 0 && !dlab;
    wire have_rx;
    wire [7:0] rx_data;
    generate
        if (RX_FIFO) begin : buffered
            // Decouple incoming characters from the guest's polling rate.
            // A full queue exerts backpressure on the byte-level link.
            wire configure = store && uart && addr[2:0] == 2;
            m6_rx_queue receiver(
                .clk(clk), .reset(reset),
                .clear(configure && (byte_in[1] || byte_in[0] != fifo)),
                .fifo(fifo), .push_valid(rxvalid), .push_data(rx), .accepted(rxack),
                .pop(read_rx), .available(have_rx), .head(rx_data)
            );
        end else begin : direct
            assign rxack = read_rx;
            assign have_rx = rxvalid;
            assign rx_data = rx;
        end
    endgenerate
    reg [7:0] serial;
    always @* begin
        case (addr[2:0])
            0: serial = dlab ? dll : (have_rx ? rx_data : 0);
            1: serial = dlab ? dlm : ier;
            // The Linux polling timer reads IIR before LSR, even on a
            // board without a UART interrupt line. RX takes priority.
            2: serial = {fifo,fifo,2'b00,
                         (have_rx && ier[0]) ? 4'h4 : ier[1] ? 4'h2 : 4'h1};
            3: serial = lcr;
            4: serial = mcr;
            5: serial = {7'b0110000,have_rx};
            6: serial = mcr[4] ? {mcr[3:2],mcr[0],mcr[1],4'd0} : 8'hb0;
            default: serial = scr;
        endcase
    end
    always @(posedge clk) begin
        if (reset) begin
            ier <= 0; lcr <= 3; mcr <= 0; scr <= 0; dll <= 1; dlm <= 0; fifo <= 0;
        end else if (store && uart) begin
            case (addr[2:0])
                0: if (dlab) dll <= byte_in;
                1: if (dlab) dlm <= byte_in; else ier <= byte_in & 8'h0f;
                2: fifo <= byte_in[0];
                3: lcr <= byte_in;
                4: mcr <= byte_in;
                7: scr <= byte_in;
            endcase
        end
    end

    reg [63:0] mtime, cmp;
    reg [3:0] phase;
    reg msip;
    always @(posedge clk) begin
        if (reset) begin
            phase <= 0; mtime <= 0; cmp <= ~64'd0; msip <= 0;
        end else begin
            phase <= phase + 1'b1;
            if (&phase) mtime <= mtime + 1'b1;
            if (store && clint && mask == 15) begin
                case (word[15:0])
                    16'h0000: msip <= data[0];
                    16'h4000: cmp[31:0] <= data;
                    16'h4004: cmp[63:32] <= data;
                    16'hbff8: mtime[31:0] <= data;
                    16'hbffc: mtime[63:32] <= data;
                    default: ;
                endcase
            end
        end
    end
    reg [31:0] peripherals;
    always @* begin
        case (word)
            32'h11000000: peripherals = {31'b0,msip};
            32'h11004000: peripherals = cmp[31:0];
            32'h11004004: peripherals = cmp[63:32];
            32'h1100bff8: peripherals = mtime[31:0];
            32'h1100bffc: peripherals = mtime[63:32];
            default: peripherals = uart ? {24'd0,serial} << {addr[1:0],3'b000} : 0;
        endcase
    end
    m6_rv32 cpu(
        .clk(clk), .reset(reset), .width(width),
        .dtb(legacy ? 32'h83fff000 : 32'h87f00000),
        .pc(pc), .ipa(ipa), .code(code), .fetch_ok(in_ram(ipa,legacy)),
        .valid(valid), .dpa(dpa), .wdata(busdata), .mask(enables),
        .rdata({ramq[127:32],in_memory[0] ? ramq[31:0] : peripherals}),
        .ram(in_memory), .io(addr[31:8] == 24'h100000 || clint || syscon),
        .pt_addr(pt_addr), .pt_data(pt_data), .pt_q(pt_q),
        .walking(walking), .refill(refill), .pt_write(pt_write), .stall(stall),
        .ticks(mtime), .timer_irq(mtime >= cmp), .software_irq(msip),
        .retired(retired), .trap(trap), .privilege(privilege), .satp(satp),
        .reason(reason), .bad(bad)
    );
endmodule

module m6_rx_queue (
    input wire clk, reset, clear, fifo, push_valid,
    input wire [7:0] push_data,
    output wire accepted,
    input wire pop,
    output wire available,
    output wire [7:0] head
);
    reg [7:0] bytes [0:63];
    reg [5:0] rd, wr;
    reg [6:0] count;
    assign available = count != 0;
    assign head = bytes[rd];
    assign accepted = !reset && !clear && push_valid && (fifo ? !count[6] : !available);
    wire take = pop && available;
    always @(posedge clk) begin
        if (reset || clear) begin
            rd <= 0; wr <= 0; count <= 0;
        end else begin
            if (accepted) begin
                bytes[wr] <= push_data;
                wr <= wr + 1'b1;
            end
            if (take) rd <= rd + 1'b1;
            if (accepted && !take) count <= count + 1'b1;
            else if (take && !accepted) count <= count - 1'b1;
        end
    end
endmodule
`default_nettype wire
