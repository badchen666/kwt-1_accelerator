`timescale 1ns/1ps
// Stream 2x2 FP32 tiles through four-lane bias+residual and write FX16 SRAM lines.
module encoder_r1_stream (
    input wire clk,rst_n,input wire start_valid,output wire start_ready,
    input wire [31:0] cfg_bias_base,cfg_residual_base,cfg_dst_base,input wire cfg_residual_fx16,
    output reg busy,output reg done_valid,output reg error_valid,
    input wire tile_valid,input wire [127:0] tile_data,input wire [5:0] tile_row_group,input wire [6:0] tile_col_tile,
    input wire [3:0] tile_row_valid,input wire [3:0] tile_col_valid,input wire tile_last,
    output wire mem_rd_req_valid,input wire mem_rd_req_ready,output wire [31:0] mem_rd_req_addr,
    output wire [7:0] mem_rd_req_tag,output wire mem_rd_req_last,output wire [1:0] mem_rd_req_priority,
    output wire mem_rd_req_credit,input wire mem_rd_resp_valid,input wire [255:0] mem_rd_resp_data,
    input wire [7:0] mem_rd_resp_tag,input wire mem_rd_resp_last,
    output wire mem_wr_valid,input wire mem_wr_ready,output wire [31:0] mem_wr_addr,output wire [255:0] mem_wr_data,
    output wire [31:0] mem_wr_strb,output wire mem_wr_last,output wire [1:0] mem_wr_priority,
    output wire dbg_valid,output wire [127:0] dbg_bias_sum,dbg_fp32,output wire [63:0] dbg_fx16,
    output wire [7:0] dbg_error,output wire [31:0] dbg_tag,output wire dbg_last,
    output wire [31:0] dbg_tile_drops,output wire [31:0] dbg_output_count
);
    localparam TILE_DEPTH=8,RES_DEPTH=16;
    reg active,residual_fx16;reg [31:0] bias_base,residual_base,dst_base;
    reg [3:0] bias_req_count,bias_resp_count;reg [9:0] residual_req_count;reg [4:0] residual_outstanding;
    wire [9:0] residual_total=residual_fx16?396:792;
    wire bias_request=active&&bias_req_count<8;
    wire residual_request=active&&bias_req_count==8&&residual_req_count<residual_total&&residual_outstanding<8&&
        (residual_fifo_count+residual_outstanding<RES_DEPTH);
    assign mem_rd_req_valid=bias_request||residual_request;
    assign mem_rd_req_addr=bias_request?bias_base+{23'd0,bias_req_count,5'd0}:residual_base+{17'd0,residual_req_count,5'd0};
    assign mem_rd_req_tag={3'd0,residual_request,4'd0};assign mem_rd_req_last=residual_request&&residual_req_count==residual_total-1;
    assign mem_rd_req_priority=3;assign mem_rd_req_credit=1;wire mem_req_fire=mem_rd_req_valid&&mem_rd_req_ready;
    wire residual_req_fire=mem_req_fire&&residual_request,bias_response=mem_rd_resp_valid&&!mem_rd_resp_tag[4];
    wire residual_response=mem_rd_resp_valid&&mem_rd_resp_tag[4];
    reg [255:0] bias_mem[0:7],residual_fifo[0:RES_DEPTH-1];reg [3:0] residual_rd_ptr,residual_wr_ptr;reg [4:0] residual_fifo_count;
    reg [1:0] residual_sub;wire residual_available=residual_fifo_count!=0;wire [255:0] residual_head=residual_fifo[residual_rd_ptr];
    wire [127:0] residual_value=residual_fx16?{64'd0,residual_head[residual_sub*64+:64]}:residual_head[residual_sub[0]*128+:128];
    reg [127:0] tile_fifo_data[0:TILE_DEPTH-1];reg [5:0] tile_fifo_rg[0:TILE_DEPTH-1];reg [6:0] tile_fifo_nt[0:TILE_DEPTH-1];
    reg [1:0] tile_fifo_row_valid[0:TILE_DEPTH-1],tile_fifo_col_valid[0:TILE_DEPTH-1];reg tile_fifo_last[0:TILE_DEPTH-1];
    reg [2:0] tile_rd_ptr,tile_wr_ptr;reg [3:0] tile_fifo_count;wire tile_fifo_push=tile_valid&&active;
    reg pair_have_even,pair_valid,pair_last;reg [127:0] pair_even,pair_odd,pair_pending_even;
    reg [5:0] pair_rg,pair_pending_rg;reg [6:0] pair_nt,pair_pending_nt;reg [1:0] pair_row_valid,pair_pending_row_valid;reg beat_row;
    wire pair_final_beat=beat_row||!pair_row_valid[1];wire vector_input_valid=active&&pair_valid&&bias_resp_count==8&&residual_available;
    wire vector_input_fire,pair_output_final=vector_input_fire&&pair_final_beat;
    wire pair_capture=active&&(tile_fifo_count!=0)&&(pair_have_even?(!pair_valid||pair_output_final):(!pair_valid||vector_input_fire));
    wire tile_fifo_pop=pair_capture;wire residual_pop=vector_input_fire&&(residual_fx16?(residual_sub==3):residual_sub[0]);
    reg [127:0] vector_y;integer lane;
    always @*begin
        vector_y=0;for(lane=0;lane<4;lane=lane+1)
            vector_y[lane*32+:32]=lane<2?pair_even[(beat_row*2+lane)*32+:32]:pair_odd[(beat_row*2+lane-2)*32+:32];
    end
    wire vector_s_ready,vector_m_valid;wire [127:0] vector_bias_sum,vector_fp32;wire [63:0] vector_fx16;wire [7:0] vector_error;
    wire [3:0] vector_lane_valid;wire [31:0] vector_tag;wire vector_last;
    wire [31:0] input_tag=(({26'd0,pair_rg,1'b0}+beat_row)*16)+{28'd0,pair_nt[4:1]};
    wire [127:0] selected_bias=pair_nt[1]?bias_mem[pair_nt[4:2]][255:128]:bias_mem[pair_nt[4:2]][127:0];
    wire vector_m_ready=active&&(vector_tag[1:0]!=3||mem_wr_ready);wire vector_output_fire=vector_m_valid&&vector_m_ready;
    encoder_bias_residual8 u_vector(.clk(clk),.rst_n(rst_n),.s_valid(vector_input_valid),.s_ready(vector_s_ready),.s_y(vector_y),
        .s_bias(selected_bias),.s_residual(residual_value),.s_lane_valid(4'hf),.s_tag(input_tag),.s_last(pair_final_beat&&pair_last),
        .m_valid(vector_m_valid),.m_ready(vector_m_ready),.m_bias_sum(vector_bias_sum),.m_fp32(vector_fp32),.m_fx16(vector_fx16),
        .m_error(vector_error),.m_lane_valid(vector_lane_valid),.m_tag(vector_tag),.m_last(vector_last));
    assign vector_input_fire=vector_input_valid&&vector_s_ready;
    reg [255:0] write_line[0:1];wire write_row=vector_tag[4];
    assign mem_wr_valid=vector_m_valid&&(vector_tag[1:0]==3)&&active;
    assign mem_wr_addr=dst_base+(vector_tag[31:4]*128)+{28'd0,vector_tag[3:2],5'd0};
    assign mem_wr_data={vector_fx16,write_line[write_row][191:0]};assign mem_wr_strb=32'hffffffff;assign mem_wr_last=vector_last;assign mem_wr_priority=3;
    assign start_ready=!active;assign dbg_valid=vector_output_fire;assign dbg_bias_sum=vector_bias_sum;assign dbg_fp32=vector_fp32;
    assign dbg_fx16=vector_fx16;assign dbg_error=vector_error;assign dbg_tag=vector_tag;assign dbg_last=vector_last;
    reg [31:0] tile_drops,output_count;assign dbg_tile_drops=tile_drops;assign dbg_output_count=output_count;
    always @(posedge clk or negedge rst_n)begin
        if(!rst_n)begin
            active<=0;busy<=0;done_valid<=0;error_valid<=0;residual_fx16<=0;bias_base<=0;residual_base<=0;dst_base<=0;
            bias_req_count<=0;bias_resp_count<=0;residual_req_count<=0;residual_outstanding<=0;residual_rd_ptr<=0;residual_wr_ptr<=0;
            residual_fifo_count<=0;residual_sub<=0;tile_rd_ptr<=0;tile_wr_ptr<=0;tile_fifo_count<=0;pair_have_even<=0;pair_valid<=0;
            pair_last<=0;pair_even<=0;pair_odd<=0;pair_rg<=0;pair_nt<=0;pair_row_valid<=0;beat_row<=0;tile_drops<=0;output_count<=0;
            write_line[0]<=0;write_line[1]<=0;
        end else begin
            done_valid<=0;
            if(start_valid&&start_ready)begin
                active<=1;busy<=1;error_valid<=0;residual_fx16<=cfg_residual_fx16;bias_base<=cfg_bias_base;residual_base<=cfg_residual_base;dst_base<=cfg_dst_base;
                bias_req_count<=0;bias_resp_count<=0;residual_req_count<=0;residual_outstanding<=0;residual_rd_ptr<=0;residual_wr_ptr<=0;
                residual_fifo_count<=0;residual_sub<=0;tile_rd_ptr<=0;tile_wr_ptr<=0;tile_fifo_count<=0;pair_have_even<=0;pair_valid<=0;
                pair_last<=0;beat_row<=0;tile_drops<=0;output_count<=0;write_line[0]<=0;write_line[1]<=0;
            end else if(active)begin
                if(mem_req_fire)begin if(bias_request)bias_req_count<=bias_req_count+1'b1;else residual_req_count<=residual_req_count+1'b1;end
                case({residual_req_fire,residual_response})2'b10:residual_outstanding<=residual_outstanding+1'b1;2'b01:residual_outstanding<=residual_outstanding-1'b1;default:begin end endcase
                if(bias_response)begin if(bias_resp_count>=8)error_valid<=1;else begin bias_mem[bias_resp_count[2:0]]<=mem_rd_resp_data;bias_resp_count<=bias_resp_count+1'b1;end end
                if(residual_response)begin if(residual_fifo_count==RES_DEPTH)error_valid<=1;else begin residual_fifo[residual_wr_ptr]<=mem_rd_resp_data;residual_wr_ptr<=residual_wr_ptr+1'b1;end end
                case({residual_response,residual_pop})2'b10:residual_fifo_count<=residual_fifo_count+1'b1;2'b01:residual_fifo_count<=residual_fifo_count-1'b1;default:begin end endcase
                if(residual_pop)residual_rd_ptr<=residual_rd_ptr+1'b1;
                if(vector_input_fire)begin
                    if(residual_fx16)residual_sub<=residual_sub+1'b1;else residual_sub<={1'b0,residual_sub[0]+1'b1};
                    if(pair_final_beat)begin pair_valid<=0;beat_row<=0;end else beat_row<=1;
                end
                if(tile_fifo_push)begin
                    if(tile_fifo_count==TILE_DEPTH)begin error_valid<=1;tile_drops<=tile_drops+1'b1;end
                    else begin
                        tile_fifo_data[tile_wr_ptr]<=tile_data;tile_fifo_rg[tile_wr_ptr]<=tile_row_group;tile_fifo_nt[tile_wr_ptr]<=tile_col_tile;
                        tile_fifo_row_valid[tile_wr_ptr]<=tile_row_valid[1:0];tile_fifo_col_valid[tile_wr_ptr]<=tile_col_valid[1:0];
                        tile_fifo_last[tile_wr_ptr]<=tile_last;tile_wr_ptr<=tile_wr_ptr+1'b1;
                    end
                end
                case({tile_fifo_push&&tile_fifo_count!=TILE_DEPTH,tile_fifo_pop})2'b10:tile_fifo_count<=tile_fifo_count+1'b1;2'b01:tile_fifo_count<=tile_fifo_count-1'b1;default:begin end endcase
                if(tile_fifo_pop)begin
                    tile_rd_ptr<=tile_rd_ptr+1'b1;
                    if(!pair_have_even)begin
                        if(tile_fifo_nt[tile_rd_ptr][0])error_valid<=1;pair_pending_even<=tile_fifo_data[tile_rd_ptr];pair_pending_rg<=tile_fifo_rg[tile_rd_ptr];
                        pair_pending_nt<=tile_fifo_nt[tile_rd_ptr];pair_pending_row_valid<=tile_fifo_row_valid[tile_rd_ptr];pair_have_even<=1;
                    end else begin
                        if(!tile_fifo_nt[tile_rd_ptr][0]||tile_fifo_rg[tile_rd_ptr]!=pair_pending_rg)error_valid<=1;
                        pair_even<=pair_pending_even;pair_odd<=tile_fifo_data[tile_rd_ptr];pair_last<=tile_fifo_last[tile_rd_ptr];
                        pair_rg<=pair_pending_rg;pair_nt<=pair_pending_nt;pair_row_valid<=pair_pending_row_valid;pair_valid<=1;pair_have_even<=0;beat_row<=0;
                    end
                end
                if(vector_output_fire)begin
                    output_count<=output_count+1'b1;if(|vector_error)error_valid<=1;
                    if(vector_last)begin active<=0;busy<=0;done_valid<=1;end
                    if(vector_tag[1:0]!=3)write_line[write_row][vector_tag[1:0]*64+:64]<=vector_fx16;
                end
            end
        end
    end
    wire unused_inputs=&{1'b0,mem_rd_resp_last,vector_lane_valid,pair_pending_rg,tile_fifo_col_valid};
endmodule
