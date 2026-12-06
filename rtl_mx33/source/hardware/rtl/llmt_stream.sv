`timescale 1ns/1ps
// Reserve the final result slot BEFORE accepting the first block of a dot.
// A producer supplies a complete group (2/4/8 blocks) without downstream stalls.
// The LLMT supports valid bubbles, but result pressure never stops a group.
module llmt_stream #(parameter DEPTH=8, PTR=$clog2(DEPTH), GATE_ARITH=0)(
    input wire clk,rst_n,s_valid,output wire s_ready,
    input wire [255:0] s_a,s_b,input wire [7:0] s_sa,s_sb,
    input wire s_last,input wire [31:0] s_tag,
    output wire m_valid,input wire m_ready,
    output wire [31:0] m_data,m_tag,output wire m_error,
    output wire [PTR:0] reserved,
    input wire arithmetic_source_clk, scan_enable,
    output wire fifo_update
);
    reg active;
    reg [PTR:0] used;
    reg [PTR-1:0] allocate,returned,retire;
    reg [DEPTH-1:0] complete;
    reg [31:0] data[0:DEPTH-1],tags[0:DEPTH-1];
    wire accept=s_valid && s_ready;
    wire start=accept && !active;
    wire pop=m_valid && m_ready;
    wire result_valid; wire [31:0] result_data;
    assign s_ready=active || used<DEPTH;
    assign m_valid=complete[retire];
    assign m_data=data[retire]; assign m_tag=tags[retire];
    assign m_error=m_data[30:23]==255;
    assign reserved=used;
    assign fifo_update=accept || result_valid || pop;
    wire arithmetic_busy;
    wire [255:0] iso_a = accept ? s_a : 256'b0;
    wire [255:0] iso_b = accept ? s_b : 256'b0;
    wire [7:0]   iso_sa = accept ? s_sa : 8'b0;
    wire [7:0]   iso_sb = accept ? s_sb : 8'b0;
    mxfp8_llmt_full #(.SPLIT_ICG(GATE_ARITH)) dot(
        .clk(GATE_ARITH ? arithmetic_source_clk : clk),
        .scan_enable(scan_enable),
        .rst_n(rst_n),.valid_in(accept),.last_in(s_last),
        .data_in_a(iso_a),.shared_scale_a(iso_sa),.data_in_b(iso_b),.shared_scale_b(iso_sb),
        .acc_fp32_out(result_data),.valid_out(result_valid),.pipeline_busy(arithmetic_busy));
    always @(posedge clk)begin
        if(!rst_n)begin active<=0; used<=0; allocate<=0; returned<=0; retire<=0; complete<=0; end
        else begin
            case({start,pop})
                2'b10:used<=used+1'b1;
                2'b01:used<=used-1'b1;
                default:used<=used;
            endcase
            if(accept)active<=!s_last;
            if(start)begin tags[allocate]<=s_tag; allocate<=allocate+1'b1; end
            if(result_valid)begin
                data[returned]<=result_data; complete[returned]<=1; returned<=returned+1'b1;
            end
            if(pop)begin complete[retire]<=0; retire<=retire+1'b1; end
        end
    end
`ifndef SYNTHESIS
    initial if(DEPTH<2 || 2**PTR!=DEPTH)$fatal(1,"LLMT queue depth must be a power of two");
    always @(posedge clk)if(rst_n)begin
        if(used>DEPTH)$fatal(1,"LLMT credit overflow");
        if(result_valid && (used==0 || complete[returned]))$fatal(1,"LLMT unsolicited/overwritten result");
        if(pop && used==0)$fatal(1,"LLMT credit underflow");
    end
`endif
endmodule
