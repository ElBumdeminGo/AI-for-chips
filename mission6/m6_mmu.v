`timescale 1ns/1ps
`default_nettype none
// Sv32, one hart. PTEs and data are in a coherent, exclusive SRAM.
// A fault or A/D update in a younger lane is deferred to the head.
module m6_permissions (
    input wire [7:0] flags,
    input wire [1:0] priv,
    input wire fetch, store, sum, mxr,
    output wire allow
);
    wire user_ok = priv == 0 ? flags[4] : !flags[4] || (!fetch && sum);
    assign allow = user_ok && (fetch ? flags[3] : store ? flags[2] :
                             flags[1] || (flags[3] && mxr));
endmodule

// Each replica has one asynchronous lookup and a common refill port.
// Cache one 4 KiB slice even on a superpage hit. All SATP writes and all
// SFENCE.VMA variants invalidate the whole cache, including global entries.
module m6_tlb #(parameter FETCH=0, parameter BITS=5) (
    input wire clk, reset, flush,
    input wire [31:0] va,
    input wire [1:0] priv,
    input wire vm, sum, mxr, store,
    input wire refill,
    input wire [19:0] vpn,
    input wire [21:0] ppn,
    input wire [7:0] flags,
    output wire [31:0] pa,
    output wire miss, page_fault, high
);
    localparam N = 1 << BITS;
    reg [N-1:0] valid;
    reg [49-BITS:0] entries [0:N-1];
    wire [BITS-1:0] index = va[11+BITS:12];
    wire [19-BITS:0] tag;
    wire [21:0] frame;
    wire [7:0] attr;
    assign {tag,frame,attr} = entries[index];
    wire translated = vm && priv != 3;
    wire hit = valid[index] && tag == va[31:12+BITS];
    wire allow;
    m6_permissions perm(attr,priv,FETCH!=0,store,sum,mxr,allow);
    assign pa = translated ? {frame[19:0],va[11:0]} : va;
    assign page_fault = translated && hit && !allow;
    assign high = translated && hit && allow && |frame[21:20];
    assign miss = translated && (!hit || (allow && store && !attr[7]));
    always @(posedge clk) begin
        if (reset || flush) valid <= 0;
        else if (refill) begin
            valid[vpn[BITS-1:0]] <= 1;
            entries[vpn[BITS-1:0]] <= {vpn[19:BITS],ppn,flags};
        end
    end
endmodule

module m6_mmu (
    input wire clk, reset, flush, interrupt,
    input wire [31:0] satp,
    input wire [1:0] privilege, data_priv,
    input wire sum, mxr,
    input wire [31:0] iva,
    output wire [31:0] ipa,
    output wire i_page, i_access, i_wait,
    input wire [127:0] dva,
    input wire [3:0] store,
    input wire need_data,
    output wire [127:0] dpa,
    output wire [3:0] d_page, d_access, d_miss,
    output wire stall,
    output wire [31:0] pt_addr, pt_data,
    input wire [31:0] pt_q,
    output wire pt_write, walking, refill
);
    reg busy, instruction, level0, write_req, failed, bus_error;
    reg [19:0] vpn;
    reg [21:0] table_ppn;
    wire [21:0] frame = level0 ? pt_q[31:10] : {pt_q[31:20],vpn[9:0]};
    wire [7:0] flags = pt_q[7:0] | (write_req ? 8'hc0 : 8'h40);
    wire ipf, ihigh, imiss;
    wire [3:0] dpf, dhigh, dmiss;
    m6_tlb #(.FETCH(1)) itlb(clk,reset,flush,iva,privilege,satp[31],sum,mxr,1'b0,
        refill && instruction,vpn,frame,flags,ipa,imiss,ipf,ihigh);
    genvar j;
    generate for (j=0; j<4; j=j+1) begin : dtlb
        m6_tlb cache(clk,reset,flush,dva[j*32+:32],data_priv,satp[31],sum,mxr,
            store[j],refill && !instruction,vpn,frame,flags,dpa[j*32+:32],
            dmiss[j],dpf[j],dhigh[j]);
    end endgenerate
    wire ifail = failed && instruction;
    wire dfail = failed && !instruction;
    assign i_page = ipf || (ifail && !bus_error);
    assign i_access = ihigh || (ifail && bus_error);
    assign i_wait = imiss && !ifail;
    assign d_page = dpf | {3'b0,dfail && !bus_error};
    assign d_access = dhigh | {3'b0,dfail && bus_error};
    assign d_miss = dmiss & {3'b111,!dfail};
    // During a walk take no interrupt until the PTE operation and any
    // required A/D write have completed. Interrupts win over new requests.
    wire request = !interrupt && !failed &&
                   (imiss || (!ipf && !ihigh && need_data && dmiss[0]));
    assign stall = busy || request;
    assign walking = busy;
    assign pt_addr = {table_ppn[19:0],level0 ? vpn[9:0] : vpn[19:10],2'b00};
    wire outside = table_ppn[21:15] != 7'b0010000;
    wire leaf = pt_q[1] || pt_q[3];
    wire permitted;
    m6_permissions perm(pt_q[7:0],instruction ? privilege : data_priv,
                        instruction,write_req,sum,mxr,permitted);
    wire invalid = !pt_q[0] || (pt_q[2] && !pt_q[1]) ||
                   (!leaf && (level0 || pt_q[4] || pt_q[6] || pt_q[7])) ||
                   (leaf && (!permitted || (!level0 && |pt_q[19:10])));
    assign refill = busy && !reset && !flush && !outside && !invalid && leaf;
    // A single writer and a frozen CPU make this a serialized RMW.
    assign pt_write = refill && flags != pt_q[7:0];
    assign pt_data = {pt_q[31:8],flags};
    always @(posedge clk) begin
        if (reset || flush) begin
            busy <= 0;
            failed <= 0;
            bus_error <= 0;
            instruction <= 0;
            level0 <= 0;
            table_ppn <= 0;
            vpn <= 0;
            write_req <= 0;
        end else if (busy) begin
            if (outside || invalid || leaf) begin
                failed <= outside || invalid;
                bus_error <= outside;
                busy <= 0;
            end else begin
                level0 <= 1;
                table_ppn <= pt_q[31:10];
            end
        end else begin
            failed <= 0;
            if (request) begin
                busy <= 1;
                level0 <= 0;
                table_ppn <= satp[21:0];
                instruction <= imiss;
                vpn <= imiss ? iva[31:12] : dva[31:12];
                write_req <= !imiss && store[0];
            end
        end
    end
endmodule
`default_nettype wire
