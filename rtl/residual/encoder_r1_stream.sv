`timescale 1ns/1ps
// Stream Wc FP32 tiles through bias+residual and write R1 FX16 to shared SRAM.
// No full projected/residual/R1 matrix is stored locally.  The residual FIFO is
// 16x32 B and the tile FIFO is 32x512 bit; all memory traffic uses DMA arbiters.
module encoder_r1_stream (
    input wire clk,rst_n,
    input wire start_valid,output wire start_ready,
    input wire [31:0] cfg_bias_base,cfg_residual_base,cfg_dst_base,
    input wire cfg_residual_fx16,
    output reg busy,output reg done_valid,output reg error_valid,
    input wire tile_valid,input wire [511:0] tile_data,
    input wire [4:0] tile_row_group,tile_col_tile,input wire [3:0] tile_row_valid,
    input wire [3:0] tile_col_valid,input wire tile_last,
    output wire mem_rd_req_valid,input wire mem_rd_req_ready,output wire [31:0] mem_rd_req_addr,
    output wire [7:0] mem_rd_req_tag,output wire mem_rd_req_last,output wire [1:0] mem_rd_req_priority,
    output wire mem_rd_req_credit,input wire mem_rd_resp_valid,input wire [255:0] mem_rd_resp_data,
    input wire [7:0] mem_rd_resp_tag,input wire mem_rd_resp_last,
    output wire mem_wr_valid,input wire mem_wr_ready,output wire [31:0] mem_wr_addr,
    output wire [255:0] mem_wr_data,output wire [31:0] mem_wr_strb,output wire mem_wr_last,
    output wire [1:0] mem_wr_priority,
    output wire dbg_valid,output wire [255:0] dbg_bias_sum,dbg_fp32,
    output wire [127:0] dbg_fx16,output wire [15:0] dbg_error,output wire [31:0] dbg_tag,
    output wire dbg_last,output wire [31:0] dbg_tile_drops,output wire [31:0] dbg_output_count
);
    localparam TILE_DEPTH=32,RES_DEPTH=16;
    reg active,residual_fx16;
    reg [31:0] bias_base,residual_base,dst_base;
    reg [3:0] bias_req_count,bias_resp_count;
    reg [9:0] residual_req_count;
    reg [4:0] residual_outstanding;
    reg [4:0] residual_req_rg;
    reg [2:0] residual_req_nt;
    reg [1:0] residual_req_br;
    wire [9:0] residual_total=residual_fx16?10'd396:10'd792;
    // FP32 residual reads follow the tile-stream order rg->column_pair->row.
    // The final row group has three valid rows, not four.
    wire [6:0] residual_request_row={residual_req_rg,2'd0}+{5'd0,residual_req_br};
    wire [9:0] residual_request_tag={residual_request_row,3'd0}+{7'd0,residual_req_nt};
    wire [31:0] residual_offset=residual_fx16?{17'd0,residual_req_count,5'd0}:
        {17'd0,residual_request_tag,5'd0};
    wire bias_request=active&&bias_req_count<8;
    wire residual_request=active&&bias_req_count==8&&residual_req_count<residual_total&&
        residual_outstanding<8&&(residual_fifo_count+residual_outstanding<RES_DEPTH);
    assign mem_rd_req_valid=bias_request||residual_request;
    assign mem_rd_req_addr=bias_request?bias_base+{23'd0,bias_req_count,5'd0}:
        residual_base+residual_offset;
    assign mem_rd_req_tag={3'd0,residual_request,4'd0};
    assign mem_rd_req_last=residual_request&&residual_req_count==residual_total-1;
    assign mem_rd_req_priority=2'd3;assign mem_rd_req_credit=1'b1;
    wire mem_req_fire=mem_rd_req_valid&&mem_rd_req_ready;
    wire residual_req_fire=mem_req_fire&&residual_request;
    wire bias_response=mem_rd_resp_valid&&!mem_rd_resp_tag[4];
    wire residual_response=mem_rd_resp_valid&&mem_rd_resp_tag[4];

    reg [255:0] bias_mem[0:7];
    reg [255:0] residual_fifo[0:RES_DEPTH-1];
    reg [3:0] residual_rd_ptr,residual_wr_ptr;
    reg [4:0] residual_fifo_count;
    reg residual_half;
    wire residual_available=residual_fifo_count!=0;
    wire [255:0] residual_head=residual_fifo[residual_rd_ptr];
    wire [255:0] residual_value=!residual_fx16?residual_head:
        residual_half?{128'd0,residual_head[255:128]}:{128'd0,residual_head[127:0]};

    reg [511:0] tile_fifo_data[0:TILE_DEPTH-1];
    reg [4:0] tile_fifo_rg[0:TILE_DEPTH-1],tile_fifo_nt[0:TILE_DEPTH-1];
    reg [3:0] tile_fifo_row_valid[0:TILE_DEPTH-1],tile_fifo_col_valid[0:TILE_DEPTH-1];
    reg tile_fifo_last[0:TILE_DEPTH-1];
    reg [4:0] tile_rd_ptr,tile_wr_ptr;
    reg [5:0] tile_fifo_count;
    wire tile_fifo_push=tile_valid&&active;
    reg pair_have_even,pair_valid,pair_last;
    reg [511:0] pair_even,pair_odd,pair_pending_even;
    reg [4:0] pair_rg,pair_nt,pair_pending_rg,pair_pending_nt;
    reg [3:0] pair_row_valid,pair_pending_row_valid;
    reg [1:0] beat_row;
    wire pair_final_beat=beat_row==3||!pair_row_valid[beat_row+1'b1];
    wire vector_input_valid=active&&pair_valid&&bias_resp_count==8&&residual_available;
    wire vector_input_fire;
    wire pair_output_final=vector_input_fire&&pair_final_beat;
    // Prefetch the next even tile into separate metadata registers.  The odd
    // tile is committed on the current pair's final beat, removing idle beats.
    wire pair_capture=active&&tile_fifo_count!=0&&
        (pair_have_even?(!pair_valid||pair_output_final):(!pair_valid||vector_input_fire));
    wire tile_fifo_pop=pair_capture;
    wire residual_pop=vector_input_fire&&(!residual_fx16||residual_half);

    reg [255:0] vector_y;
    integer lane;
    always @*begin
        vector_y=0;
        for(lane=0;lane<8;lane=lane+1)
            vector_y[lane*32+:32]=lane<4?pair_even[(beat_row*4+lane)*32+:32]:
                pair_odd[(beat_row*4+lane-4)*32+:32];
    end
    wire vector_s_ready,vector_m_valid;
    wire [255:0] vector_bias_sum,vector_fp32;
    wire [127:0] vector_fx16;wire [15:0] vector_error;
    wire [7:0] vector_lane_valid;wire [31:0] vector_tag;wire vector_last;
    wire [31:0] input_tag=({24'd0,pair_rg,2'd0}+beat_row)*8+{27'd0,pair_nt[4:1]};
    // Wc tiles arrive as four rows of one 8-column group, then the next
    // 8-column group.  Keep the four even-group FX16 beats and pair each
    // odd-group beat with the same row to form one aligned 32-byte write.
    reg [3:0] write_half_valid;
    reg [127:0] write_half_data[0:3];
    wire [1:0] write_row_index=vector_tag[4:3];
    wire [31:0] write_pair_tag={vector_tag[31:1],1'b0};
    wire vector_m_ready=active&&(!vector_tag[0]||mem_wr_ready);
    wire vector_output_fire=vector_m_valid&&vector_m_ready;
    encoder_bias_residual8 u_vector(.clk(clk),.rst_n(rst_n),.s_valid(vector_input_valid),
        .s_ready(vector_s_ready),.s_y(vector_y),.s_bias(bias_mem[pair_nt[4:1]]),
        .s_residual(residual_value),.s_lane_valid(8'hff),.s_tag(input_tag),
        .s_last(pair_final_beat&&pair_last),.m_valid(vector_m_valid),.m_ready(vector_m_ready),
        .m_bias_sum(vector_bias_sum),.m_fp32(vector_fp32),.m_fx16(vector_fx16),
        .m_error(vector_error),.m_lane_valid(vector_lane_valid),.m_tag(vector_tag),.m_last(vector_last));
    assign vector_input_fire=vector_input_valid&&vector_s_ready;
    assign mem_wr_valid=vector_m_valid&&vector_tag[0]&&write_half_valid[write_row_index]&&active;
    assign mem_wr_addr=dst_base+{write_pair_tag[27:0],4'd0};
    assign mem_wr_data={vector_fx16,write_half_data[write_row_index]};assign mem_wr_strb=32'hffffffff;
    assign mem_wr_last=vector_last;assign mem_wr_priority=2'd3;
    assign start_ready=!active;
    assign dbg_valid=vector_output_fire;assign dbg_bias_sum=vector_bias_sum;assign dbg_fp32=vector_fp32;
    assign dbg_fx16=vector_fx16;assign dbg_error=vector_error;assign dbg_tag=vector_tag;assign dbg_last=vector_last;

    reg [31:0] tile_drops,output_count;
    assign dbg_tile_drops=tile_drops;assign dbg_output_count=output_count;
    integer i;
    always @(posedge clk or negedge rst_n)begin
        if(!rst_n)begin
            active<=0;busy<=0;done_valid<=0;error_valid<=0;residual_fx16<=0;
            bias_base<=0;residual_base<=0;dst_base<=0;bias_req_count<=0;bias_resp_count<=0;
            residual_req_count<=0;residual_outstanding<=0;
            residual_req_rg<=0;residual_req_nt<=0;residual_req_br<=0;residual_rd_ptr<=0;residual_wr_ptr<=0;
            residual_fifo_count<=0;residual_half<=0;tile_rd_ptr<=0;tile_wr_ptr<=0;tile_fifo_count<=0;
            pair_have_even<=0;pair_valid<=0;pair_last<=0;pair_even<=0;pair_odd<=0;pair_rg<=0;pair_nt<=0;
            pair_row_valid<=0;beat_row<=0;tile_drops<=0;output_count<=0;
                write_half_valid<=4'd0;
        end else begin
            done_valid<=0;
            if(start_valid&&start_ready)begin
                active<=1;busy<=1;error_valid<=0;residual_fx16<=cfg_residual_fx16;
                bias_base<=cfg_bias_base;residual_base<=cfg_residual_base;dst_base<=cfg_dst_base;
                bias_req_count<=0;bias_resp_count<=0;residual_req_count<=0;residual_outstanding<=0;
            residual_req_rg<=0;residual_req_nt<=0;residual_req_br<=0;
                residual_rd_ptr<=0;residual_wr_ptr<=0;residual_fifo_count<=0;residual_half<=0;
                tile_rd_ptr<=0;tile_wr_ptr<=0;tile_fifo_count<=0;pair_have_even<=0;pair_valid<=0;
                pair_last<=0;beat_row<=0;tile_drops<=0;output_count<=0;
                write_half_valid<=4'd0;
            end else if(active)begin
                if(mem_req_fire)begin
                    if(bias_request)begin
                        bias_req_count<=bias_req_count+1'b1;
                    end else begin
                        residual_req_count<=residual_req_count+1'b1;
                        if(residual_req_rg==5'd24)begin
                            if(residual_req_br==2'd2)begin
                                residual_req_br<=2'd0;
                                if(residual_req_nt==3'd7)residual_req_nt<=3'd0;
                                else residual_req_nt<=residual_req_nt+1'b1;
                            end else begin
                                residual_req_br<=residual_req_br+1'b1;
                            end
                        end else begin
                            if(residual_req_br==2'd3)begin
                                residual_req_br<=2'd0;
                                if(residual_req_nt==3'd7)begin
                                    residual_req_nt<=3'd0;
                                    residual_req_rg<=residual_req_rg+1'b1;
                                end else begin
                                    residual_req_nt<=residual_req_nt+1'b1;
                                end
                            end else begin
                                residual_req_br<=residual_req_br+1'b1;
                            end
                        end
                    end
                end
                case({residual_req_fire,residual_response})
                    2'b10:residual_outstanding<=residual_outstanding+1'b1;
                    2'b01:residual_outstanding<=residual_outstanding-1'b1;
                    default:begin end
                endcase
                if(bias_response)begin
                    if(bias_resp_count>=8)begin error_valid<=1;end
                    else begin bias_mem[bias_resp_count[2:0]]<=mem_rd_resp_data;bias_resp_count<=bias_resp_count+1'b1;end
                end
                if(residual_response)begin
                    if(residual_fifo_count==RES_DEPTH)error_valid<=1;
                    else begin residual_fifo[residual_wr_ptr]<=mem_rd_resp_data;residual_wr_ptr<=residual_wr_ptr+1'b1;end
                end
                case({residual_response,residual_pop})
                    2'b10:residual_fifo_count<=residual_fifo_count+1'b1;
                    2'b01:residual_fifo_count<=residual_fifo_count-1'b1;
                    default:begin end
                endcase
                if(residual_pop)residual_rd_ptr<=residual_rd_ptr+1'b1;
                if(vector_input_fire)begin
                    if(residual_fx16)residual_half<=~residual_half;
                    if(pair_final_beat)begin pair_valid<=0;beat_row<=0;end
                    else beat_row<=beat_row+1'b1;
                end
                if(tile_fifo_push)begin
                    if(tile_fifo_count==TILE_DEPTH)begin error_valid<=1;tile_drops<=tile_drops+1'b1;end
                    else begin
                        tile_fifo_data[tile_wr_ptr]<=tile_data;tile_fifo_rg[tile_wr_ptr]<=tile_row_group;
                        tile_fifo_nt[tile_wr_ptr]<=tile_col_tile;tile_fifo_row_valid[tile_wr_ptr]<=tile_row_valid;
                        tile_fifo_col_valid[tile_wr_ptr]<=tile_col_valid;tile_fifo_last[tile_wr_ptr]<=tile_last;
                        tile_wr_ptr<=tile_wr_ptr+1'b1;
                    end
                end
                case({tile_fifo_push&&tile_fifo_count!=TILE_DEPTH,tile_fifo_pop})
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
                        if(!tile_fifo_nt[tile_rd_ptr][0]||tile_fifo_rg[tile_rd_ptr]!=pair_pending_rg)error_valid<=1;
                        pair_even<=pair_pending_even;pair_odd<=tile_fifo_data[tile_rd_ptr];
                        pair_last<=tile_fifo_last[tile_rd_ptr];
                        pair_rg<=pair_pending_rg;pair_nt<=pair_pending_nt;
                        pair_row_valid<=pair_pending_row_valid;
                        pair_valid<=1;pair_have_even<=0;beat_row<=0;
                    end
                end
                if(vector_output_fire)begin
                    output_count<=output_count+1'b1;
                    if(|vector_error)error_valid<=1;
                    if(vector_last)begin active<=0;busy<=0;done_valid<=1;end
                    if(vector_tag[0])begin
                        if(!write_half_valid[write_row_index])error_valid<=1'b1;
                        write_half_valid[write_row_index]<=1'b0;
                    end else begin
                        if(write_half_valid[write_row_index])error_valid<=1'b1;
                        write_half_valid[write_row_index]<=1'b1;
                        write_half_data[write_row_index]<=vector_fx16;
                    end
                end
            end
        end
    end
endmodule
