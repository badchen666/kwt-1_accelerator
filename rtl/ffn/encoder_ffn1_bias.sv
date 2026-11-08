`timescale 1ns/1ps
// FFN1 FP32 MXE tile stream + 256-column bias.  Eight-lane II=1 epilogue;
// residual is exactly +0, so m_fp32 is RNE(X1W1 + b1), ready for host GELU.
module encoder_ffn1_bias (
    input wire clk,input wire rst_n,
    input wire start_valid,output wire start_ready,
    input wire [31:0] cfg_bias_base,
    output reg busy,output reg done_valid,output reg error_valid,
    input wire tile_valid,input wire [511:0] tile_data,
    input wire [4:0] tile_row_group,input wire [5:0] tile_col_tile,
    input wire [3:0] tile_row_valid,input wire [3:0] tile_col_valid,input wire tile_last,
    output wire mem_rd_req_valid,input wire mem_rd_req_ready,output wire [31:0] mem_rd_req_addr,
    output wire [7:0] mem_rd_req_tag,output wire mem_rd_req_last,output wire [1:0] mem_rd_req_priority,
    output wire mem_rd_req_credit,input wire mem_rd_resp_valid,input wire [255:0] mem_rd_resp_data,
    input wire [7:0] mem_rd_resp_tag,input wire mem_rd_resp_last,
    output wire dbg_valid,output wire [255:0] dbg_fp32,output wire [15:0] dbg_error,
    output wire [31:0] dbg_tag,output wire dbg_last,
    output wire [31:0] dbg_tile_drops,output wire [31:0] dbg_output_count
);
    localparam TILE_DEPTH=32;
    reg active;
    reg [31:0] bias_base;
    reg [5:0] bias_req_count,bias_resp_count;
    reg [2:0] bias_outstanding;
    wire bias_request=active&&(bias_req_count<32)&&(bias_outstanding<4);
    assign mem_rd_req_valid=bias_request;
    assign mem_rd_req_addr=bias_base+{21'd0,bias_req_count,5'd0};
    assign mem_rd_req_tag=8'd0;
    assign mem_rd_req_last=bias_request&&(bias_req_count==31);
    assign mem_rd_req_priority=2'd3;
    assign mem_rd_req_credit=1'b1;
    wire bias_req_fire=bias_request&&mem_rd_req_ready;
    wire bias_response=mem_rd_resp_valid&&active&&(bias_resp_count<32);

    reg [255:0] bias_mem[0:31];
    reg [511:0] tile_fifo_data[0:TILE_DEPTH-1];
    reg [4:0] tile_fifo_rg[0:TILE_DEPTH-1];
    reg [5:0] tile_fifo_nt[0:TILE_DEPTH-1];
    reg [3:0] tile_fifo_row_valid[0:TILE_DEPTH-1],tile_fifo_col_valid[0:TILE_DEPTH-1];
    reg tile_fifo_last[0:TILE_DEPTH-1];
    reg [4:0] tile_rd_ptr,tile_wr_ptr;
    reg [5:0] tile_fifo_count;
    wire tile_fifo_push=tile_valid&&active;

    reg pair_have_even,pair_valid,pair_last;
    reg [511:0] pair_even,pair_odd,pair_pending_even;
    reg [4:0] pair_rg,pair_pending_rg;
    reg [5:0] pair_nt,pair_pending_nt;
    reg [3:0] pair_row_valid,pair_pending_row_valid;
    reg [1:0] beat_row;
    wire pair_final_beat=(beat_row==3)||!pair_row_valid[beat_row+1'b1];
    wire vector_input_valid=active&&pair_valid&&(bias_resp_count==32);
    wire vector_s_ready,vector_m_valid;
    wire vector_input_fire=vector_input_valid&&vector_s_ready;
    wire pair_output_final=vector_input_fire&&pair_final_beat;
    wire pair_capture=active&&(tile_fifo_count!=0)&&
        (pair_have_even?(!pair_valid||pair_output_final):(!pair_valid||vector_input_fire));
    wire tile_fifo_pop=pair_capture;

    reg [255:0] vector_y;
    integer lane;
    always @* begin
        vector_y=0;
        for(lane=0;lane<8;lane=lane+1)
            vector_y[lane*32+:32]=lane<4?pair_even[(beat_row*4+lane)*32+:32]:
                pair_odd[(beat_row*4+lane-4)*32+:32];
    end
    wire [255:0] vector_bias_sum,vector_fp32;
    wire [127:0] vector_fx16;
    wire [15:0] vector_error;
    wire [7:0] vector_lane_valid;
    wire [31:0] vector_tag;
    wire vector_last;
    wire [31:0] input_tag=({24'd0,pair_rg,2'd0}+beat_row)*32+{26'd0,pair_nt[5:1]};
    encoder_bias_residual8 #(.CHECK_FX16(0)) u_vector(
        .clk(clk),.rst_n(rst_n),.s_valid(vector_input_valid),.s_ready(vector_s_ready),
        .s_y(vector_y),.s_bias(bias_mem[pair_nt[5:1]]),.s_residual(256'd0),
        .s_lane_valid(8'hff),.s_tag(input_tag),.s_last(pair_final_beat&&pair_last),
        .m_valid(vector_m_valid),.m_ready(1'b1),.m_bias_sum(vector_bias_sum),
        .m_fp32(vector_fp32),.m_fx16(vector_fx16),.m_error(vector_error),
        .m_lane_valid(vector_lane_valid),.m_tag(vector_tag),.m_last(vector_last));

    assign start_ready=!active;
    assign dbg_valid=vector_m_valid;
    assign dbg_fp32=vector_fp32;
    assign dbg_error=vector_error;
    assign dbg_tag=vector_tag;
    assign dbg_last=vector_last;
    reg [31:0] tile_drops,output_count;
    assign dbg_tile_drops=tile_drops;
    assign dbg_output_count=output_count;

    integer i;
    always @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            active<=0;busy<=0;done_valid<=0;error_valid<=0;bias_base<=0;
            bias_req_count<=0;bias_resp_count<=0;bias_outstanding<=0;
            tile_rd_ptr<=0;tile_wr_ptr<=0;tile_fifo_count<=0;
            pair_have_even<=0;pair_valid<=0;pair_last<=0;pair_even<=0;pair_odd<=0;
            pair_pending_even<=0;pair_rg<=0;pair_nt<=0;pair_pending_rg<=0;pair_pending_nt<=0;
            pair_row_valid<=0;pair_pending_row_valid<=0;beat_row<=0;
            tile_drops<=0;output_count<=0;
        end else begin
            done_valid<=0;
            if(start_valid&&start_ready) begin
                active<=1;busy<=1;error_valid<=0;bias_base<=cfg_bias_base;
                bias_req_count<=0;bias_resp_count<=0;bias_outstanding<=0;
                tile_rd_ptr<=0;tile_wr_ptr<=0;tile_fifo_count<=0;
                pair_have_even<=0;pair_valid<=0;pair_last<=0;beat_row<=0;
                tile_drops<=0;output_count<=0;
            end else if(active) begin
                if(bias_req_fire)bias_req_count<=bias_req_count+1'b1;
                case({bias_req_fire,bias_response})
                    2'b10:bias_outstanding<=bias_outstanding+1'b1;
                    2'b01:bias_outstanding<=bias_outstanding-1'b1;
                    default:begin end
                endcase
                if(bias_response)begin
                    bias_mem[bias_resp_count[4:0]]<=mem_rd_resp_data;
                    bias_resp_count<=bias_resp_count+1'b1;
                end
                if(mem_rd_resp_valid&&active&&(bias_resp_count>=32))error_valid<=1;
                if(vector_input_fire)begin
                    if(pair_final_beat)begin pair_valid<=0;beat_row<=0;end
                    else beat_row<=beat_row+1'b1;
                end
                if(tile_fifo_push)begin
                    if(tile_fifo_count==TILE_DEPTH)begin error_valid<=1;tile_drops<=tile_drops+1'b1;end
                    else begin
                        tile_fifo_data[tile_wr_ptr]<=tile_data;
                        tile_fifo_rg[tile_wr_ptr]<=tile_row_group;
                        tile_fifo_nt[tile_wr_ptr]<=tile_col_tile;
                        tile_fifo_row_valid[tile_wr_ptr]<=tile_row_valid;
                        tile_fifo_col_valid[tile_wr_ptr]<=tile_col_valid;
                        tile_fifo_last[tile_wr_ptr]<=tile_last;
                        tile_wr_ptr<=tile_wr_ptr+1'b1;
                    end
                end
                case({tile_fifo_push&&(tile_fifo_count<TILE_DEPTH),tile_fifo_pop})
                    2'b10:tile_fifo_count<=tile_fifo_count+1'b1;
                    2'b01:tile_fifo_count<=tile_fifo_count-1'b1;
                    default:begin end
                endcase
                if(tile_fifo_pop)begin
                    tile_rd_ptr<=tile_rd_ptr+1'b1;
                    if(!pair_have_even)begin
                        if(tile_fifo_nt[tile_rd_ptr][0])error_valid<=1;
                        pair_pending_even<=tile_fifo_data[tile_rd_ptr];
                        pair_pending_rg<=tile_fifo_rg[tile_rd_ptr];
                        pair_pending_nt<=tile_fifo_nt[tile_rd_ptr];
                        pair_pending_row_valid<=tile_fifo_row_valid[tile_rd_ptr];
                        pair_have_even<=1;
                    end else begin
                        if(!tile_fifo_nt[tile_rd_ptr][0]||(tile_fifo_rg[tile_rd_ptr]!=pair_pending_rg))error_valid<=1;
                        pair_even<=pair_pending_even;pair_odd<=tile_fifo_data[tile_rd_ptr];
                        pair_last<=tile_fifo_last[tile_rd_ptr];pair_rg<=pair_pending_rg;
                        pair_nt<=pair_pending_nt;pair_row_valid<=pair_pending_row_valid;
                        pair_valid<=1;pair_have_even<=0;beat_row<=0;
                    end
                end
                if(vector_m_valid)begin
                    output_count<=output_count+1'b1;
                    if(|vector_error)error_valid<=1;
                    if(vector_last)begin active<=0;busy<=0;done_valid<=1;end
                end
            end
        end
    end
endmodule
