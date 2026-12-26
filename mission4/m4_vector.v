`timescale 1ns/1ps
`default_nettype none

// A64 SIMD/FP execution. Hold valid and operands through ready. Withdrawing
// valid clears pending work at the next edge. Unsupported encodings do nothing.
module m4_vector (
    input  wire         clk, reset, valid,
    input  wire [31:0]  insn,
    input  wire [63:0]  gpr,       // raw Rn (SP for memory), Rt for MSR FPSR
    input  wire [4:0]   debug_index,
    output wire         supported, ready, we_gpr,
    output wire [63:0]  result,
    output wire [127:0] debug_value,
    output reg  [4:0]   fpsr,
    input  wire         mem_ready,
    input  wire [63:0]  mem_rdata, // aligned 64-bit word
    output wire         mem_valid,
    output wire [63:0]  mem_addr,  // byte address, including S lane select
    output wire [7:0]   mem_mask,
    output wire [63:0]  mem_wdata,
    output wire         misaligned
);
    reg [127:0] v [0:31];
    wire [4:0] rd = insn[4:0], rn = insn[9:5], rm = insn[20:16];
    wire [127:0] vn = v[rn], vm = v[rm], vd = v[rd];
    assign debug_value = v[debug_index];
    wire [63:0] zr_value = rn == 31 ? 64'd0 : gpr;

    // Unsigned scaled imm12 only. Q transfers use two ordered 64-bit
    // requests. A load becomes visible only after accepting its final beat.
    wire [31:0] mem_kind = insn & 32'hff800000;
    wire qmem = mem_kind == 32'h3d800000;
    wire dmem = mem_kind == 32'hfd000000;
    wire smem = mem_kind == 32'hbd000000;
    wire memory = qmem || dmem || smem;
    wire load = insn[22];
    wire [11:0] imm = insn[21:10];
    wire [63:0] offset = qmem ? {48'b0,imm,4'b0} :
                         dmem ? {49'b0,imm,3'b0} : {50'b0,imm,2'b0};
    reg upper;
    reg [63:0] low_word;
    assign misaligned = (qmem && |gpr[3:0]) || (dmem && |gpr[2:0]) ||
                        (smem && |gpr[1:0]);
    assign mem_valid = !reset && valid && memory && !misaligned;
    assign mem_addr = gpr + offset + (upper ? 64'd8 : 64'd0);
    assign mem_mask = load ? 8'h00 :
                      smem ? (mem_addr[2] ? 8'hf0 : 8'h0f) : 8'hff;
    assign mem_wdata = smem ? (mem_addr[2] ? {vd[31:0],32'd0} : {32'd0,vd[31:0]}) :
                       upper ? vd[127:64] : vd[63:0];
    wire [31:0] s_word = mem_addr[2] ? mem_rdata[63:32] : mem_rdata[31:0];
    wire [127:0] loaded = qmem ? {mem_rdata,low_word} :
                          dmem ? {64'd0,mem_rdata} : {96'd0,s_word};

    // One segmented adder. Subtraction complements each byte of the second
    // operand and seeds carry at every lane boundary. Discard lane overflow.
    wire [31:0] packed_op = insn & 32'hdf20fc00;
    wire int_op = packed_op == 32'h4e208400;
    wire bit_op = packed_op == 32'h4e201c00;
    wire [1:0] size = insn[23:22];
    wire sub = insn[29];
    wire [127:0] sum;
    wire [16:0] carry;
    assign carry[0] = sub;
    genvar k;
    generate
        for (k = 0; k < 16; k = k+1) begin : byte_adder
            wire boundary = size == 0 || (size == 1 && k%2 == 0) ||
                            (size == 2 && k%4 == 0) || k%8 == 0;
            wire cin = boundary ? sub : carry[k];
            wire [7:0] rhs = vm[8*k +: 8] ^ {8{sub}};
            assign {carry[k+1],sum[8*k +: 8]} = {1'b0,vn[8*k +: 8]} + {1'b0,rhs} + cin;
        end
    endgenerate
    reg [127:0] bits;
    always @* begin
        case ({insn[29],size})
            3'b000: bits = vn & vm;                    // AND
            3'b001: bits = vn & ~vm;                   // BIC
            3'b010: bits = vn | vm;                    // ORR
            3'b011: bits = vn | ~vm;                   // ORN
            3'b100: bits = vn ^ vm;                    // EOR
            3'b101: bits = (vd & vn) | (~vd & vm);     // BSL
            3'b110: bits = (vm & vn) | (~vm & vd);     // BIT
            default: bits = (~vm & vn) | (vm & vd);    // BIF
        endcase
    end

    // Integer / FP bit transfers, broadcasts, lane extraction and FPSR.
    wire [31:0] move_op = insn & 32'hfffffc00;
    wire from_w = move_op == 32'h1e270000, from_x = move_op == 32'h9e670000;
    wire to_w = move_op == 32'h1e260000, to_x = move_op == 32'h9e660000;
    wire from_hi = move_op == 32'h9eaf0000, to_hi = move_op == 32'h9eae0000;
    wire move_s = move_op == 32'h1e204000, move_d = move_op == 32'h1e604000;
    wire dup_b = move_op == 32'h4e010c00, dup_h = move_op == 32'h4e020c00;
    wire dup_s = move_op == 32'h4e040c00, dup_d = move_op == 32'h4e080c00;
    wire dup_gpr = dup_b || dup_h || dup_s || dup_d;
    wire [127:0] broadcast = dup_b ? {16{zr_value[7:0]}} :
                             dup_h ? {8{zr_value[15:0]}} :
                             dup_s ? {4{zr_value[31:0]}} : {2{zr_value}};
    // The lowest set bit of imm5 selects element width, higher bits its index.
    wire [31:0] copy_op = insn & 32'hffe0fc00;
    wire umov = (copy_op == 32'h0e003c00 && |rm[2:0]) ||
                (copy_op == 32'h4e003c00 && rm[3:0] == 4'h8);
    wire [63:0] extracted = rm[0] ? {56'd0,vn[rm[4:1]*8 +: 8]} :
                            rm[1] ? {48'd0,vn[rm[4:2]*16 +: 16]} :
                            rm[2] ? {32'd0,vn[rm[4:3]*32 +: 32]} :
                                    vn[rm[4]*64 +: 64];
    wire mrs = insn[31:5] == (32'hd53b4420 >> 5);
    wire msr = insn[31:5] == (32'hd51b4420 >> 5);
    wire read_gpr_dest = to_w || to_x || to_hi || umov || mrs;
    assign result = mrs ? {59'b0,fpsr} : umov ? extracted :
                    to_w ? {32'b0,vn[31:0]} : to_hi ? vn[127:64] : vn[63:0];

    // Four single or two double lanes. Scalar arithmetic uses lane zero.
    // Gate inactive operands and register arithmetic before committing.
    wire [31:0] fp_kind = insn & 32'hffa0fc00;
    wire fp_add = fp_kind == 32'h1e202800 || fp_kind == 32'h4e20d400;
    wire fp_sub = fp_kind == 32'h1e203800 || fp_kind == 32'h4ea0d400;
    wire fp_mul = fp_kind == 32'h1e200800 || fp_kind == 32'h6e20dc00;
    wire arithmetic = fp_add || fp_sub || fp_mul;
    wire [1:0] fp_op = fp_mul ? 2'd2 : fp_sub ? 2'd1 : 2'd0;
    wire scalar = !insn[30], is_double = insn[22];
    wire [127:0] singles, doubles;
    wire [4:0] s_flags [0:3];
    wire [4:0] d_flags [0:1];
    reg fp_pending;
    reg [127:0] fp_hold;
    reg [4:0] flags_hold;
    wire start_fp = valid && arithmetic && !fp_pending;
    generate
        for (k = 0; k < 4; k = k+1) begin : fp32
            wire enable = start_fp && !is_double && (!scalar || k == 0);
            m4_fp #(.E(8),.F(23)) lane (
                .a(enable ? vn[32*k +: 32] : 32'b0),
                .b(enable ? vm[32*k +: 32] : 32'b0), .op(fp_op),
                .result(singles[32*k +: 32]), .exceptions(s_flags[k])
            );
        end
        for (k = 0; k < 2; k = k+1) begin : fp64
            wire enable = start_fp && is_double && (!scalar || k == 0);
            m4_fp #(.E(11),.F(52)) lane (
                .a(enable ? vn[64*k +: 64] : 64'b0),
                .b(enable ? vm[64*k +: 64] : 64'b0), .op(fp_op),
                .result(doubles[64*k +: 64]), .exceptions(d_flags[k])
            );
        end
    endgenerate
    wire [4:0] exc32 = s_flags[0] | (scalar ? 5'd0 : s_flags[1] | s_flags[2] | s_flags[3]);
    wire [4:0] exc64 = d_flags[0] | (scalar ? 5'd0 : d_flags[1]);
    wire [127:0] fp32_out = scalar ? {96'd0,singles[31:0]} : singles;
    wire [127:0] fp64_out = scalar ? {64'd0,doubles[63:0]} : doubles;

    assign supported = memory || arithmetic || int_op || bit_op || read_gpr_dest ||
                       from_w || from_x || from_hi || move_s || move_d || dup_gpr || msr;
    assign ready = !reset && valid && supported &&
                   (memory ? (misaligned || (mem_ready && (!qmem || upper))) :
                    arithmetic ? fp_pending : 1'b1);
    assign we_gpr = ready && read_gpr_dest && rd != 31;
    wire write_vec = ready && !misaligned && !read_gpr_dest && !msr && (!memory || load);
    wire [127:0] write_data =
        memory ? loaded : arithmetic ? fp_hold : int_op ? sum : bit_op ? bits :
        dup_gpr ? broadcast : move_s ? {96'd0,vn[31:0]} : move_d ? {64'd0,vn[63:0]} :
        from_w ? {96'd0,zr_value[31:0]} : from_hi ? {zr_value,vd[63:0]} :
        {64'd0,zr_value};

    integer j;
    always @(posedge clk) begin
        if (reset) begin
            for (j = 0; j < 32; j = j+1) v[j] <= 128'b0;
            fpsr <= 0;
            upper <= 0;
            fp_pending <= 0;
        end else begin
            if (!valid) upper <= 1'b0;
            else if (mem_valid && mem_ready && qmem) begin
                upper <= !upper;
                if (load && !upper) low_word <= mem_rdata;
            end
            fp_pending <= start_fp;
            if (start_fp) begin
                fp_hold <= is_double ? fp64_out : fp32_out;
                flags_hold <= is_double ? exc64 : exc32;
            end
            if (write_vec) v[rd] <= write_data;
            if (ready && msr) fpsr <= rd == 31 ? 5'b0 : gpr[4:0];
            else if (ready && arithmetic) fpsr <= fpsr | flags_hold;
        end
    end
endmodule

`default_nettype wire
