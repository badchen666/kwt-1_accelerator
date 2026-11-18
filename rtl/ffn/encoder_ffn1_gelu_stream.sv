// 2x2 FFN1 scheduler with byte-enabled Q8.8 spill and 8x64-bit response FIFO.
module encoder_ffn1_gelu_stream (
    input wire clk,input wire rst_n,input wire start_valid,output wire start_ready,
    input wire [31:0] cfg_bias_base,input wire [31:0] cfg_spill_base,input wire cfg_g_sram_mode,
    input wire cfg_acc_direct_mode,
    input wire [31:0] cfg_g_sram_base,input wire [5:0] cfg_row_group_base,input wire cfg_dst_bank,
    input wire [6:0] cfg_dst_entry,input wire [7:0] cfg_entry_count,input wire [6:0] cfg_col_tile_count,
    input wire [8:0] cfg_sram_entry_base,
    output reg busy,output reg done_valid,output reg error_valid,
    input wire mxe_issue_valid,input wire mxe_issue_last,input wire [5:0] mxe_issue_row_group,output wire mxe_issue_ready,
    input wire acc_valid,input wire [4*65-1:0] acc_sum,input wire [3:0] acc_is_nan,input wire [3:0] acc_is_overflow,
    input wire [5:0] acc_row_group,input wire [6:0] acc_col_tile,input wire [3:0] acc_row_valid,
    input wire [3:0] acc_col_valid,input wire acc_last,
    output wire mem_rd_req_valid,input wire mem_rd_req_ready,output wire [31:0] mem_rd_req_addr,
    output wire [7:0] mem_rd_req_tag,output wire mem_rd_req_last,output wire [1:0] mem_rd_req_priority,
    output wire mem_rd_req_credit,input wire mem_rd_resp_valid,input wire [255:0] mem_rd_resp_data,
    input wire [7:0] mem_rd_resp_tag,input wire mem_rd_resp_last,
    output wire mem_wr_req_valid,input wire mem_wr_req_ready,output wire [31:0] mem_wr_req_addr,
    output wire [255:0] mem_wr_req_data,output wire [31:0] mem_wr_req_strb,output wire mem_wr_req_last,
    output wire [1:0] mem_wr_req_priority,
    output wire hidden_valid,input wire hidden_ready,output wire [63:0] hidden_data,output wire [3:0] hidden_error_mask,
    output wire [5:0] hidden_row_group,output wire [6:0] hidden_col_tile,output wire [3:0] hidden_row_valid,
    output wire [3:0] hidden_col_valid,output wire hidden_last,
    input wire s_valid,output wire s_ready,input wire [63:0] s_data,input wire [3:0] s_valid_mask,
    input wire [5:0] s_row_group,input wire [6:0] s_pair_index,input wire s_last,
    output wire quant_valid,input wire quant_ready,output wire [63:0] quant_data,output wire [5:0] quant_row_group,
    output wire [1:0] quant_row_valid,output wire [6:0] quant_pair_index,output wire quant_last,
    input wire shared_fill_valid,output wire shared_fill_ready,input wire shared_fill_bank,input wire [8:0] shared_fill_entry,
    input wire [511:0] shared_fill_data,input wire [15:0] shared_fill_scale,input wire shared_fill_last,
    output wire fill_valid,input wire fill_ready,output wire fill_bank,output wire [6:0] fill_entry,
    output wire [511:0] fill_data,output wire [15:0] fill_scale,output wire fill_last,
    output wire dbg_gelu_valid,output wire dbg_gelu_accept,output wire [63:0] dbg_gelu_data,
    output wire [5:0] dbg_gelu_row_group,output wire [6:0] dbg_gelu_pair_index,
    output reg [31:0] dbg_tile_drops,output reg [31:0] dbg_output_count,
    output wire [31:0] dbg_stream_status,output wire [1:0] dbg_chain_error
);
    localparam integer RESPONSE_DEPTH=8;
    reg active;reg [31:0] bias_base,spill_base,g_sram_base;reg g_sram_mode,acc_direct_mode;reg [5:0] row_group_base;
    reg dst_bank;reg [6:0] dst_entry;reg [7:0] expected_entries;reg bias_loaded;
    reg [6:0] col_tile_count;reg [8:0] sram_entry_base;
    reg [4:0] bias_req_count,bias_resp_count;reg [2:0] bias_outstanding;reg [255:0] bias_mem[0:15];
    wire [5:0] spill_line_count=(col_tile_count+3)>>2;
    assign start_ready=!active;
    wire [63:0] converted_acc;wire [7:0] converted_acc_error;genvar converter_lane;
    generate for(converter_lane=0;converter_lane<4;converter_lane=converter_lane+1)begin:g_spill_q88
        acc65_to_q88 converter(.acc_sum(acc_sum[converter_lane*65+:65]),.acc_is_nan(acc_is_nan[converter_lane]),
            .acc_is_overflow(acc_is_overflow[converter_lane]),.q88(converted_acc[converter_lane*16+:16]),
            .convert_error(converted_acc_error[converter_lane*2+:2]));
    end endgenerate
    localparam integer ACC_DEPTH=16;
    // ACC65 is a pulse interface.  Capture every returned tile before presenting
    // it to the much slower serialized SRAM write port; the issue credit below
    // guarantees that the MXE cannot overrun this FIFO.
    reg [63:0] acc_fifo_data[0:ACC_DEPTH-1];reg [7:0] acc_fifo_error[0:ACC_DEPTH-1];
    reg [5:0] acc_fifo_group[0:ACC_DEPTH-1];reg [6:0] acc_fifo_col[0:ACC_DEPTH-1];
    reg [1:0] acc_fifo_row_valid[0:ACC_DEPTH-1],acc_fifo_col_valid[0:ACC_DEPTH-1];
    reg acc_fifo_last[0:ACC_DEPTH-1];reg [3:0] acc_fifo_rd_ptr,acc_fifo_wr_ptr;
    reg [4:0] acc_fifo_count,outstanding_tiles;
    wire acc_fifo_head_valid=acc_fifo_count!=0;
    wire chain_acc_ready;
    wire direct_acc_valid=active&&acc_direct_mode&&acc_fifo_head_valid;
    wire direct_acc_pop=direct_acc_valid&&chain_acc_ready;
    wire [5:0] spill_head_group=acc_fifo_group[acc_fifo_rd_ptr];
    // The SRAM port requires a 32-byte-aligned address.  The replicated
    // 64-bit ACC payload and shifted byte strobe select the sub-word lane.
    wire [31:0] acc_spill_addr=spill_base+({26'd0,spill_head_group}<<10)+
        {25'd0,acc_fifo_col[acc_fifo_rd_ptr][6:2],5'd0};
    reg g_entry_pending;reg [8:0] g_entry_index;reg [511:0] g_entry_data;reg [15:0] g_entry_scale;
    reg g_entry_last;reg [1:0] g_write_beat;wire g_write_valid=active&&g_sram_mode&&g_entry_pending;
    wire spill_write_valid=active&&!acc_direct_mode&&acc_fifo_head_valid;
    wire [31:0] g_write_addr=g_sram_base+({23'd0,g_entry_index}<<8)+(g_write_beat[1]?128:0)+(g_write_beat[0]?64:0);
    // Lock the arbitration choice while a request is stalled so that the write
    // payload remains stable until the logical 256-bit request is accepted.
    reg write_grant_valid,write_grant_g;wire write_select_g=write_grant_valid?write_grant_g:g_write_valid;
    assign mem_wr_req_valid=spill_write_valid||g_write_valid;
    assign mem_wr_req_addr=write_select_g?g_write_addr:acc_spill_addr;
    assign mem_wr_req_data=write_select_g?(g_write_beat[0]?{248'd0,g_entry_scale[g_write_beat[1]*8+:8]}:
        g_entry_data[g_write_beat[1]*256+:256]):{4{acc_fifo_data[acc_fifo_rd_ptr]}};
    assign mem_wr_req_strb=write_select_g?(g_write_beat[0]?32'h1:32'hffffffff):
        (32'h000000ff<<{acc_fifo_col[acc_fifo_rd_ptr][1:0],3'd0});
    assign mem_wr_req_last=write_select_g?(g_entry_last&&g_write_beat==3):acc_fifo_last[acc_fifo_rd_ptr];
    assign mem_wr_req_priority=write_select_g?2:3;
    wire mem_wr_fire=mem_wr_req_valid&&mem_wr_req_ready;
    wire acc_write_fire=mem_wr_fire&&!write_select_g,g_write_fire=mem_wr_fire&&write_select_g;
    wire acc_fifo_pop=acc_direct_mode?direct_acc_pop:acc_write_fire;
    wire acc_push=acc_valid&&active;
    wire acc_push_accept=acc_push&&((acc_fifo_count<ACC_DEPTH)||acc_fifo_pop);
    reg [7:0] spill_error[0:127];reg [1:0] spill_col_valid[0:127];
    reg [1:0] spill_row_valid[0:49];reg [7:0] group_write_count[0:49];
    reg [5:0] issue_group_count,release_group_count;reg [6:0] issue_tile_count;
    wire [6:0] groups_in_flight={1'b0,issue_group_count}-{1'b0,release_group_count};
    // The sequencer checks ready on the first K beat and asserts last on the
    // final K beat.  Count a tile at last, reserving one slot for the tile
    // currently between its first and final K beats.
    wire issue_tile_accept=active&&mxe_issue_valid&&mxe_issue_last;
    wire [5:0] credit_used={1'b0,acc_fifo_count}+{1'b0,outstanding_tiles};
    assign mxe_issue_ready=active&&bias_loaded&&(g_sram_mode||(groups_in_flight<2))&&(credit_used<ACC_DEPTH-1);
    wire bias_request=active&&!bias_loaded&&(bias_req_count<16)&&(bias_outstanding<4);
    wire bias_req_fire=bias_request&&mem_rd_req_ready;
    wire bias_response=mem_rd_resp_valid&&active&&!mem_rd_resp_tag[4]&&!bias_loaded&&(bias_resp_count<16);
    reg [5:0] read_group;reg [5:0] read_req_count,read_resp_count;reg [6:0] core_accept_count;reg [2:0] spill_outstanding;
    // A 32-byte response contains four 64-bit tiles.  Do not read the line
    // until all four byte-enabled spill writes have reached the SRAM.
    wire current_group_has_data=group_write_count[read_group]>={read_req_count,2'b00}+8'd4;
    reg [63:0] response_data[0:RESPONSE_DEPTH-1];reg [7:0] response_error[0:RESPONSE_DEPTH-1];
    reg [5:0] response_group[0:RESPONSE_DEPTH-1];reg [6:0] response_col[0:RESPONSE_DEPTH-1];
    reg [1:0] response_row_valid[0:RESPONSE_DEPTH-1],response_col_valid[0:RESPONSE_DEPTH-1];reg response_last[0:RESPONSE_DEPTH-1];
    reg [2:0] response_rd_ptr,response_wr_ptr;reg [3:0] response_count;
    wire response_pop=!acc_direct_mode&&(response_count!=0)&&chain_acc_ready;
    reg unpack_valid;reg [255:0] unpack_data;reg [5:0] unpack_group;reg [6:0] unpack_col_base;
    reg [1:0] unpack_row_valid,unpack_col_valid[0:3];reg [7:0] unpack_error[0:3];reg unpack_last;reg [1:0] unpack_index;
    wire response_push=!acc_direct_mode&&unpack_valid&&((response_count<RESPONSE_DEPTH)||response_pop);
    wire spill_request=active&&!acc_direct_mode&&bias_loaded&&current_group_has_data&&(read_req_count<spill_line_count)&&
        !unpack_valid&&(spill_outstanding==0)&&(response_count<=4);
    wire spill_req_fire=spill_request&&mem_rd_req_ready;wire spill_response=mem_rd_resp_valid&&active&&mem_rd_resp_tag[4]&&bias_loaded;
    assign mem_rd_req_valid=bias_request||spill_request;
    assign mem_rd_req_addr=bias_request?(bias_base+{22'd0,bias_req_count,5'd0}):
        (spill_base+({26'd0,read_group}<<10)+{21'd0,read_req_count,5'd0});
    assign mem_rd_req_tag=bias_request?0:8'h10;assign mem_rd_req_last=bias_request?(bias_req_count==15):(read_req_count==spill_line_count-1'b1);
    assign mem_rd_req_priority=3;assign mem_rd_req_credit=1;
    wire [4095:0] bias_flat;genvar bias_index;
    generate for(bias_index=0;bias_index<16;bias_index=bias_index+1)begin:g_bias
        assign bias_flat[bias_index*256+:256]=bias_mem[bias_index];
    end endgenerate
    wire chain_rst_n=rst_n&&!start_valid;wire chain_numeric_error,chain_busy;wire [63:0] dbg_hidden_data;wire [7:0] dbg_hidden_error;wire dbg_hidden_valid;
    wire [63:0] chain_acc_data=acc_direct_mode?acc_fifo_data[acc_fifo_rd_ptr]:response_data[response_rd_ptr];
    wire [7:0] chain_acc_error=acc_direct_mode?acc_fifo_error[acc_fifo_rd_ptr]:response_error[response_rd_ptr];
    wire [5:0] chain_acc_group=acc_direct_mode?(row_group_base+acc_fifo_group[acc_fifo_rd_ptr]):response_group[response_rd_ptr];
    wire [6:0] chain_acc_col=acc_direct_mode?acc_fifo_col[acc_fifo_rd_ptr]:response_col[response_rd_ptr];
    wire [1:0] chain_acc_row_valid=acc_direct_mode?acc_fifo_row_valid[acc_fifo_rd_ptr]:response_row_valid[response_rd_ptr];
    wire [1:0] chain_acc_col_valid=acc_direct_mode?acc_fifo_col_valid[acc_fifo_rd_ptr]:response_col_valid[response_rd_ptr];
    wire chain_acc_last=acc_direct_mode?acc_fifo_last[acc_fifo_rd_ptr]:response_last[response_rd_ptr];
    ffn1_q88_gelu_core u_chain(
        .clk(clk),.rst_n(chain_rst_n),.acc_valid(acc_direct_mode?direct_acc_valid:(response_count!=0)),.acc_ready(chain_acc_ready),
        .acc_sum({196'd0,chain_acc_data}),.acc_is_nan(chain_acc_error[3:0]),
        .acc_is_overflow(chain_acc_error[7:4]),.acc_row_group(chain_acc_group),
        .acc_col_tile(chain_acc_col),.acc_row_valid({2'b00,chain_acc_row_valid}),
        .acc_col_valid({2'b00,chain_acc_col_valid}),.acc_last(chain_acc_last),.acc_q88_mode(1'b1),
        .cfg_last_col_tile(col_tile_count-1'b1),.bias_flat(bias_flat),
        .hidden_valid(hidden_valid),.hidden_ready(hidden_ready),.hidden_data(hidden_data),
        .hidden_error_mask(hidden_error_mask),.hidden_row_group(hidden_row_group),.hidden_col_tile(hidden_col_tile),
        .hidden_row_valid(hidden_row_valid),.hidden_col_valid(hidden_col_valid),.hidden_last(hidden_last),
        .s_valid(s_valid),.s_ready(s_ready),.s_data(s_data),.s_valid_mask(s_valid_mask),.s_row_group(s_row_group),
        .s_pair_index(s_pair_index),.s_last(s_last),.quant_valid(quant_valid),.quant_ready(quant_ready),.quant_data(quant_data),
        .quant_row_group(quant_row_group),.quant_row_valid(quant_row_valid),.quant_pair_index(quant_pair_index),.quant_last(quant_last),
        .numeric_error(chain_numeric_error),.busy(chain_busy),.dbg_hidden_valid(dbg_hidden_valid),.dbg_hidden_data(dbg_hidden_data),
        .dbg_hidden_error(dbg_hidden_error),.dbg_gelu_valid(dbg_gelu_valid),.dbg_gelu_accept(dbg_gelu_accept),
        .dbg_gelu_data(dbg_gelu_data),.dbg_gelu_row_group(dbg_gelu_row_group),.dbg_gelu_pair_index(dbg_gelu_pair_index));
    assign fill_valid=shared_fill_valid&&active&&!g_sram_mode;assign shared_fill_ready=active&&(g_sram_mode?!g_entry_pending:fill_ready);
    assign fill_bank=dst_bank;assign fill_entry=dst_entry+shared_fill_entry[6:0];assign fill_data=shared_fill_data;
    assign fill_scale=shared_fill_scale;assign fill_last=shared_fill_last;wire fill_fire=fill_valid&&fill_ready;
    wire shared_fill_accept=shared_fill_valid&&shared_fill_ready;
    wire [5:0] shared_relative_group=shared_fill_entry[8:3]-row_group_base;
    wire [8:0] shared_output_ordinal={1'b0,shared_relative_group,2'b00}+{6'd0,shared_fill_entry[2:0]};
    integer index;
    always @(posedge clk or negedge rst_n)begin
        if(!rst_n)begin
            active<=0;busy<=0;done_valid<=0;error_valid<=0;bias_base<=0;spill_base<=0;g_sram_mode<=0;acc_direct_mode<=0;g_sram_base<=0;
            row_group_base<=0;dst_bank<=0;dst_entry<=0;expected_entries<=0;bias_loaded<=0;col_tile_count<=128;sram_entry_base<=0;
            bias_req_count<=0;bias_resp_count<=0;bias_outstanding<=0;issue_group_count<=0;release_group_count<=0;issue_tile_count<=0;
            read_group<=0;read_req_count<=0;read_resp_count<=0;core_accept_count<=0;spill_outstanding<=0;response_rd_ptr<=0;
            response_wr_ptr<=0;response_count<=0;unpack_valid<=0;unpack_data<=0;unpack_group<=0;unpack_col_base<=0;
            unpack_row_valid<=0;unpack_last<=0;unpack_index<=0;g_entry_pending<=0;g_entry_index<=0;g_entry_data<=0;
            g_entry_scale<=0;g_entry_last<=0;g_write_beat<=0;
            acc_fifo_rd_ptr<=0;acc_fifo_wr_ptr<=0;acc_fifo_count<=0;outstanding_tiles<=0;
            write_grant_valid<=0;write_grant_g<=0;
            for(index=0;index<50;index=index+1)begin group_write_count[index]<=0;spill_row_valid[index]<=0;end
            for(index=0;index<4;index=index+1)begin unpack_col_valid[index]<=0;unpack_error[index]<=0;end
            dbg_tile_drops<=0;dbg_output_count<=0;
        end else begin
            done_valid<=0;if(chain_numeric_error)error_valid<=1;
            if(start_valid&&start_ready)begin
                active<=1;busy<=1;error_valid<=0;bias_base<=cfg_bias_base;spill_base<=cfg_spill_base;g_sram_mode<=cfg_g_sram_mode;
                acc_direct_mode<=cfg_acc_direct_mode;
                g_sram_base<=cfg_g_sram_base;row_group_base<=cfg_row_group_base;dst_bank<=cfg_dst_bank;dst_entry<=cfg_dst_entry;
                expected_entries<=cfg_entry_count;col_tile_count<=cfg_col_tile_count;sram_entry_base<=cfg_sram_entry_base;
                if(!bias_loaded||(bias_base!=cfg_bias_base))begin bias_loaded<=0;bias_req_count<=0;bias_resp_count<=0;bias_outstanding<=0;end
                else begin bias_req_count<=16;bias_resp_count<=16;bias_outstanding<=0;end
                issue_group_count<=0;release_group_count<=0;issue_tile_count<=0;read_group<=0;read_req_count<=0;read_resp_count<=0;
                core_accept_count<=0;spill_outstanding<=0;response_rd_ptr<=0;response_wr_ptr<=0;response_count<=0;unpack_valid<=0;unpack_index<=0;
                g_entry_pending<=0;g_entry_index<=0;g_entry_data<=0;g_entry_scale<=0;g_entry_last<=0;g_write_beat<=0;
                acc_fifo_rd_ptr<=0;acc_fifo_wr_ptr<=0;acc_fifo_count<=0;outstanding_tiles<=0;
                write_grant_valid<=0;write_grant_g<=0;
                for(index=0;index<50;index=index+1)begin group_write_count[index]<=0;spill_row_valid[index]<=0;end
                dbg_tile_drops<=0;dbg_output_count<=0;
            end else if(active)begin
                if(bias_req_fire)bias_req_count<=bias_req_count+1'b1;
                case({bias_req_fire,bias_response})2'b10:bias_outstanding<=bias_outstanding+1'b1;2'b01:bias_outstanding<=bias_outstanding-1'b1;default:begin end endcase
                if(bias_response)begin bias_mem[bias_resp_count[3:0]]<=mem_rd_resp_data;bias_resp_count<=bias_resp_count+1'b1;if(bias_resp_count==15)bias_loaded<=1;end
                if(issue_tile_accept)begin
                    if(issue_tile_count==col_tile_count-1'b1)begin issue_tile_count<=0;issue_group_count<=issue_group_count+1'b1;end
                    else issue_tile_count<=issue_tile_count+1'b1;
                end
                if(acc_push)begin
                    if(!acc_push_accept)begin error_valid<=1;dbg_tile_drops<=dbg_tile_drops+1'b1;end
                    else begin
                        acc_fifo_data[acc_fifo_wr_ptr]<=converted_acc;acc_fifo_error[acc_fifo_wr_ptr]<=converted_acc_error;
                        acc_fifo_group[acc_fifo_wr_ptr]<=acc_row_group-row_group_base;acc_fifo_col[acc_fifo_wr_ptr]<=acc_col_tile;
                        acc_fifo_row_valid[acc_fifo_wr_ptr]<=acc_row_valid[1:0];acc_fifo_col_valid[acc_fifo_wr_ptr]<=acc_col_valid[1:0];
                        acc_fifo_last[acc_fifo_wr_ptr]<=acc_last;acc_fifo_wr_ptr<=acc_fifo_wr_ptr+1'b1;
                    end
                end
                case({acc_push_accept,acc_fifo_pop})2'b10:acc_fifo_count<=acc_fifo_count+1'b1;
                    2'b01:acc_fifo_count<=acc_fifo_count-1'b1;default:begin end endcase
                if(acc_fifo_pop)acc_fifo_rd_ptr<=acc_fifo_rd_ptr+1'b1;
                case({issue_tile_accept,acc_push})2'b10:outstanding_tiles<=outstanding_tiles+1'b1;
                    2'b01:outstanding_tiles<=outstanding_tiles-1'b1;default:begin end endcase
                if(mem_wr_fire)write_grant_valid<=0;
                else if(mem_wr_req_valid&&!write_grant_valid)begin write_grant_valid<=1;write_grant_g<=write_select_g;end
                if(acc_write_fire)begin
                    if(spill_head_group>=50||group_write_count[spill_head_group]>=col_tile_count||
                        acc_fifo_col[acc_fifo_rd_ptr]!=group_write_count[spill_head_group][6:0])begin
                        error_valid<=1;dbg_tile_drops<=dbg_tile_drops+1'b1;
                    end else begin
                        if(!g_sram_mode)begin
                            spill_error[acc_fifo_col[acc_fifo_rd_ptr]]<=acc_fifo_error[acc_fifo_rd_ptr];
                            spill_col_valid[acc_fifo_col[acc_fifo_rd_ptr]]<=acc_fifo_col_valid[acc_fifo_rd_ptr];
                        end else if(|acc_fifo_error[acc_fifo_rd_ptr])error_valid<=1;
                        spill_row_valid[spill_head_group]<=acc_fifo_row_valid[acc_fifo_rd_ptr];
                        group_write_count[spill_head_group]<=group_write_count[spill_head_group]+1'b1;
                    end
                end
                if(direct_acc_pop)begin
                    if(acc_fifo_group[acc_fifo_rd_ptr]!=read_group||
                        acc_fifo_col[acc_fifo_rd_ptr]!=core_accept_count)begin
                        error_valid<=1;dbg_tile_drops<=dbg_tile_drops+1'b1;
                    end
                    if(|acc_fifo_error[acc_fifo_rd_ptr])error_valid<=1;
                end
                if(spill_req_fire)read_req_count<=read_req_count+1'b1;
                case({spill_req_fire,spill_response})2'b10:spill_outstanding<=spill_outstanding+1'b1;2'b01:spill_outstanding<=spill_outstanding-1'b1;default:begin end endcase
                if(spill_response)begin
                    if(read_resp_count>=spill_line_count||unpack_valid)begin error_valid<=1;dbg_tile_drops<=dbg_tile_drops+1'b1;end
                    else begin
                        unpack_valid<=1;unpack_data<=mem_rd_resp_data;unpack_group<=row_group_base+read_group;unpack_col_base<={read_resp_count[4:0],2'b00};
                        unpack_row_valid<=spill_row_valid[read_group];unpack_last<=read_resp_count==spill_line_count-1'b1;unpack_index<=0;
                        for(index=0;index<4;index=index+1)begin
                            unpack_error[index]<=g_sram_mode?0:spill_error[{read_resp_count[4:0],2'b00}+index];
                            unpack_col_valid[index]<=g_sram_mode?2'b11:spill_col_valid[{read_resp_count[4:0],2'b00}+index];
                        end
                    end
                    read_resp_count<=read_resp_count+1'b1;
                end
                if(response_push)begin
                    response_data[response_wr_ptr]<=unpack_data[unpack_index*64+:64];response_error[response_wr_ptr]<=unpack_error[unpack_index];
                    response_group[response_wr_ptr]<=unpack_group;response_col[response_wr_ptr]<=unpack_col_base+unpack_index;
                    response_row_valid[response_wr_ptr]<=unpack_row_valid;response_col_valid[response_wr_ptr]<=unpack_col_valid[unpack_index];
                    response_last[response_wr_ptr]<=unpack_last&&(unpack_index==3);response_wr_ptr<=response_wr_ptr+1'b1;
                    if(unpack_index==3)begin unpack_valid<=0;unpack_index<=0;end else unpack_index<=unpack_index+1'b1;
                end
                if(response_pop)response_rd_ptr<=response_rd_ptr+1'b1;
                case({response_push,response_pop})2'b10:response_count<=response_count+1'b1;2'b01:response_count<=response_count-1'b1;default:begin end endcase
                if(response_pop||direct_acc_pop)begin
                    if(core_accept_count==col_tile_count-1'b1)begin
                        core_accept_count<=0;read_req_count<=0;read_resp_count<=0;
                        if(!acc_direct_mode)group_write_count[read_group]<=0;
                        read_group<=read_group+1'b1;release_group_count<=release_group_count+1'b1;
                    end else core_accept_count<=core_accept_count+1'b1;
                end
                if(mem_rd_resp_valid&&!((!mem_rd_resp_tag[4]&&!bias_loaded&&bias_resp_count<16)||
                    (!acc_direct_mode&&mem_rd_resp_tag[4]&&bias_loaded)))error_valid<=1;
                if(g_sram_mode)begin
                    if(shared_fill_accept)begin
                        g_entry_pending<=1;g_entry_index<=sram_entry_base+shared_fill_entry;g_entry_data<=shared_fill_data;g_entry_scale<=shared_fill_scale;
                        g_entry_last<=shared_fill_last;g_write_beat<=0;
                        if(shared_output_ordinal>=expected_entries||shared_output_ordinal!=dbg_output_count[8:0]||
                            shared_fill_last!=(shared_output_ordinal[1:0]==3))error_valid<=1;
                    end
                    if(g_write_fire)begin
                        if(g_write_beat==3)begin
                            g_entry_pending<=0;g_write_beat<=0;dbg_output_count<=dbg_output_count+1'b1;
                            if(dbg_output_count+1'b1==expected_entries)begin active<=0;busy<=0;done_valid<=1;end
                        end else g_write_beat<=g_write_beat+1'b1;
                    end
                end else if(fill_fire)begin
                    dbg_output_count<=dbg_output_count+1'b1;if(shared_fill_entry>=expected_entries)error_valid<=1;
                    if(dbg_output_count+1'b1==expected_entries)begin active<=0;busy<=0;done_valid<=1;end
                end
            end
        end
    end
    assign dbg_stream_status={mem_rd_resp_valid,mem_rd_req_valid,current_group_has_data,response_count,spill_outstanding,
        release_group_count[3:0],issue_group_count[3:0],bias_resp_count,bias_req_count,mxe_issue_ready,bias_loaded,busy,active};
    assign dbg_chain_error={chain_numeric_error,1'b0};
    wire unused_status=&{1'b0,mem_rd_resp_last,mxe_issue_row_group,dbg_hidden_valid,dbg_hidden_data,dbg_hidden_error,chain_busy,shared_fill_bank};
endmodule
