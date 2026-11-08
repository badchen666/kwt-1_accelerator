// Real AWc ACC65 -> Q8.8 -> +bias +X stream for the shared N5 LayerNorm.
// gamma/beta/bias are preloaded through one 32-byte read client.  X is stored
// offline as 400 lines in row-group/column-pair order (two 128-bit beats/line).
module encoder_n6_stream (
    input wire clk,input wire rst_n,
    input wire start_valid,output wire start_ready,
    input wire [31:0] cfg_param_base,input wire [31:0] cfg_x_base,
    output reg busy,output reg done_valid,output reg error_valid,
    output wire params_ready,output wire ln_mode,output wire mxe_issue_ready,
    input wire mxe_issue_valid,input wire mxe_issue_last,
    input wire acc_valid,input wire [16*65-1:0] acc_sum,
    input wire [15:0] acc_is_nan,input wire [15:0] acc_is_overflow,
    input wire [4:0] acc_row_group,input wire [4:0] acc_col_tile,
    input wire [3:0] acc_row_valid,input wire [3:0] acc_col_valid,input wire acc_last,
    output wire mem_rd_req_valid,input wire mem_rd_req_ready,output wire [31:0] mem_rd_req_addr,
    output wire [7:0] mem_rd_req_tag,output wire mem_rd_req_last,output wire [1:0] mem_rd_req_priority,
    output wire mem_rd_req_credit,input wire mem_rd_resp_valid,input wire [255:0] mem_rd_resp_data,
    input wire [7:0] mem_rd_resp_tag,input wire mem_rd_resp_last,
    output wire group_valid,input wire group_ready,output wire [4:0] group_row_group,
    output wire [3:0] group_row_valid,output wire [1:0] group_slot,
    output wire ln_x_valid,input wire ln_x_ready,output reg [127:0] ln_x_data,
    output wire [1023:0] gamma_flat,output wire [1023:0] beta_flat,
    input wire result_done,
    output wire dbg_acc_q88_valid,output wire [255:0] dbg_acc_q88_data,
    output wire [4:0] dbg_acc_q88_row_group,output wire [4:0] dbg_acc_q88_col_tile,
    output wire [31:0] dbg_acc_q88_error,
    output wire dbg_residual_valid,output wire [127:0] dbg_residual_data,
    output wire [9:0] dbg_residual_tag,output wire [7:0] dbg_residual_error,
    output wire [31:0] dbg_acc_received,output wire [31:0] dbg_x_lines,
    output wire [31:0] dbg_residual_beats,output wire [31:0] dbg_tile_drops,
    output wire [5:0] dbg_max_credit_used,output wire [5:0] dbg_credit_used
);
    localparam integer ACC_DEPTH=16,X_DEPTH=8;
    reg active;
    reg [31:0] param_base,x_base;
    reg [3:0] param_req_count,param_resp_count;
    reg [2:0] param_outstanding;
    reg [8:0] x_req_count;
    reg [2:0] x_outstanding;
    reg [255:0] x_fifo[0:X_DEPTH-1];
    reg [2:0] x_rd_ptr,x_wr_ptr;
    reg [3:0] x_fifo_count;
    reg params_loaded;
    reg [15:0] gamma_mem[0:63],beta_mem[0:63],bias_mem[0:63];

    assign start_ready=!active;
    assign params_ready=params_loaded;
    assign ln_mode=active&&params_loaded;
    wire param_request=active&&!params_loaded&&(param_req_count<12)&&(param_outstanding<4);
    wire x_request=active&&params_loaded&&(x_req_count<400)&&(x_outstanding<4)&&
        (({1'b0,x_fifo_count}+{2'd0,x_outstanding})<X_DEPTH);
    assign mem_rd_req_valid=param_request||x_request;
    assign mem_rd_req_addr=param_request?param_base+{24'd0,param_req_count,5'd0}:
        x_base+{18'd0,x_req_count,5'd0};
    assign mem_rd_req_tag={3'd0,x_request,4'd0};
    assign mem_rd_req_last=x_request&&(x_req_count==399);
    assign mem_rd_req_priority=2'd3;
    assign mem_rd_req_credit=1'b1;
    wire mem_req_fire=mem_rd_req_valid&&mem_rd_req_ready;
    wire param_req_fire=mem_req_fire&&param_request;
    wire x_req_fire=mem_req_fire&&x_request;
    wire param_response=mem_rd_resp_valid&&!mem_rd_resp_tag[4];
    wire x_response=mem_rd_resp_valid&&mem_rd_resp_tag[4];

    genvar parameter_index;
    generate for(parameter_index=0;parameter_index<64;parameter_index=parameter_index+1)begin:g_params
        assign gamma_flat[parameter_index*16+:16]=gamma_mem[parameter_index];
        assign beta_flat[parameter_index*16+:16]=beta_mem[parameter_index];
    end endgenerate

    // Convert all sixteen lanes before storing a compact 256-bit Q8.8 tile.
    wire [255:0] converted_tile;
    wire [31:0] converted_error;
    generate for(parameter_index=0;parameter_index<16;parameter_index=parameter_index+1)begin:g_acc_q88
        acc65_to_q88 converter(
            .acc_sum(acc_sum[parameter_index*65+:65]),.acc_is_nan(acc_is_nan[parameter_index]),
            .acc_is_overflow(acc_is_overflow[parameter_index]),.q88(converted_tile[parameter_index*16+:16]),
            .convert_error(converted_error[parameter_index*2+:2]));
    end endgenerate
    assign dbg_acc_q88_valid=acc_valid&&active;
    assign dbg_acc_q88_data=converted_tile;
    assign dbg_acc_q88_row_group=acc_row_group;
    assign dbg_acc_q88_col_tile=acc_col_tile;
    assign dbg_acc_q88_error=converted_error;

    reg [255:0] acc_fifo_data[0:ACC_DEPTH-1];
    reg [4:0] acc_fifo_rg[0:ACC_DEPTH-1],acc_fifo_nt[0:ACC_DEPTH-1];
    reg [3:0] acc_fifo_row_valid[0:ACC_DEPTH-1];
    reg acc_fifo_last[0:ACC_DEPTH-1];
    reg [3:0] acc_rd_ptr,acc_wr_ptr;
    reg [4:0] acc_fifo_count,outstanding_tiles;
    reg pair_have_even,pair_valid,pair_last;
    reg [255:0] pair_pending_even,pair_even,pair_odd;
    reg [4:0] pair_pending_rg,pair_pending_nt,pair_rg,pair_nt;
    reg [3:0] pair_pending_row_valid,pair_row_valid;
    reg [1:0] pair_beat;
    wire [4:0] pair_index={pair_nt[3:1],pair_beat};
    wire [255:0] x_head=x_fifo[x_rd_ptr];
    wire x_available=x_fifo_count!=0;
    reg group_active;
    reg [4:0] accepted_group;
    wire x_fire;
    wire pair_output_final=x_fire&&(pair_beat==3);
    wire pair_capture=active&&(acc_fifo_count!=0)&&
        (pair_have_even?(!pair_valid||pair_output_final):(!pair_valid||x_fire));
    wire acc_pop=pair_capture;
    wire acc_push=acc_valid&&active;
    wire acc_push_accept=acc_push&&(acc_fifo_count<ACC_DEPTH);
    wire [5:0] credit_used={1'b0,acc_fifo_count}+{1'b0,outstanding_tiles}+
        (pair_valid?6'd2:6'd0)+(pair_have_even?6'd1:6'd0);
    assign mxe_issue_ready=active&&params_loaded&&(credit_used<ACC_DEPTH);
    assign dbg_credit_used=credit_used;

    // Offer the next group on the previous group's final input beat.  This is
    // the four-slot schedule's zero-bubble command boundary.
    wire final_group_beat=pair_output_final&&(pair_index==31);
    wire next_group_offer=group_active&&final_group_beat&&(pair_rg<24);
    assign group_valid=active&&params_loaded&&pair_valid&&(!group_active||next_group_offer);
    assign group_row_group=group_active?(pair_rg+1'b1):pair_rg;
    assign group_row_valid=(group_row_group==24)?4'b0111:4'hf;
    assign group_slot=group_row_group[1:0];
    wire group_accept=group_valid&&group_ready;
    assign ln_x_valid=active&&params_loaded&&pair_valid&&group_active&&x_available;
    assign x_fire=ln_x_valid&&ln_x_ready;
    wire x_pop=x_fire&&pair_index[0];

    reg [7:0] residual_error;
    reg signed [18:0] residual_sum;
    reg signed [15:0] awc_value,x_value,bias_value;
    integer lane,row,column,awc_offset;
    always @*begin
        ln_x_data=128'd0;
        residual_error=8'd0;
        residual_sum=0;awc_value=0;x_value=0;bias_value=0;row=0;column=0;awc_offset=0;
        for(lane=0;lane<8;lane=lane+1)begin
            row=lane>>1;
            column=pair_index*2+(lane&1);
            // Beats 0/1 consume adjacent columns from the even ACC tile;
            // beats 2/3 consume adjacent columns from the odd ACC tile.
            awc_offset=row*4+(pair_beat<2?pair_beat:pair_beat-2)*2+(lane&1);
            if(pair_beat<2)awc_value=$signed(pair_even[awc_offset*16+:16]);
            else awc_value=$signed(pair_odd[awc_offset*16+:16]);
            x_value=$signed(x_head[(pair_index[0]?128:0)+lane*16+:16]);
            bias_value=$signed(bias_mem[column]);
            residual_sum={{3{awc_value[15]}},awc_value}+{{3{x_value[15]}},x_value}+
                {{3{bias_value[15]}},bias_value};
            if((residual_sum>19'sd32767)||(residual_sum < -19'sd32768))begin
                residual_error[lane]=1'b1;
                ln_x_data[lane*16+:16]=16'd0;
            end else ln_x_data[lane*16+:16]=residual_sum[15:0];
        end
    end
    assign dbg_residual_valid=x_fire;
    assign dbg_residual_data=ln_x_data;
    assign dbg_residual_tag={pair_rg,pair_index};
    assign dbg_residual_error=residual_error;

    reg [31:0] acc_received,x_lines,residual_beats,tile_drops;
    reg [5:0] max_credit_used;
    assign dbg_acc_received=acc_received;assign dbg_x_lines=x_lines;
    assign dbg_residual_beats=residual_beats;assign dbg_tile_drops=tile_drops;
    assign dbg_max_credit_used=max_credit_used;

    integer i;
    always @(posedge clk or negedge rst_n)begin
        if(!rst_n)begin
            active<=0;busy<=0;done_valid<=0;error_valid<=0;param_base<=0;x_base<=0;
            param_req_count<=0;param_resp_count<=0;param_outstanding<=0;x_req_count<=0;
            x_outstanding<=0;x_rd_ptr<=0;x_wr_ptr<=0;x_fifo_count<=0;params_loaded<=0;
            acc_rd_ptr<=0;acc_wr_ptr<=0;acc_fifo_count<=0;outstanding_tiles<=0;
            pair_have_even<=0;pair_valid<=0;pair_last<=0;pair_pending_rg<=0;pair_pending_nt<=0;
            pair_rg<=0;pair_nt<=0;pair_pending_row_valid<=0;pair_row_valid<=0;pair_beat<=0;
            group_active<=0;accepted_group<=0;acc_received<=0;x_lines<=0;residual_beats<=0;
            tile_drops<=0;max_credit_used<=0;
        end else begin
            done_valid<=0;
            if(start_valid&&start_ready)begin
                active<=1;busy<=1;error_valid<=0;param_base<=cfg_param_base;x_base<=cfg_x_base;
                param_req_count<=0;param_resp_count<=0;param_outstanding<=0;x_req_count<=0;
                x_outstanding<=0;x_rd_ptr<=0;x_wr_ptr<=0;x_fifo_count<=0;params_loaded<=0;
                acc_rd_ptr<=0;acc_wr_ptr<=0;acc_fifo_count<=0;outstanding_tiles<=0;
                pair_have_even<=0;pair_valid<=0;pair_beat<=0;group_active<=0;
                acc_received<=0;x_lines<=0;residual_beats<=0;tile_drops<=0;max_credit_used<=0;
            end else if(active)begin
                if(credit_used>max_credit_used)max_credit_used<=credit_used;
                if(param_req_fire)param_req_count<=param_req_count+1'b1;
                if(x_req_fire)x_req_count<=x_req_count+1'b1;
                case({param_req_fire,param_response})
                    2'b10:param_outstanding<=param_outstanding+1'b1;
                    2'b01:param_outstanding<=param_outstanding-1'b1;
                    default:begin end
                endcase
                case({x_req_fire,x_response})
                    2'b10:x_outstanding<=x_outstanding+1'b1;
                    2'b01:x_outstanding<=x_outstanding-1'b1;
                    default:begin end
                endcase
                if(param_response)begin
                    if(param_resp_count>=12)error_valid<=1;
                    else begin
                        for(i=0;i<16;i=i+1)begin
                            if(param_resp_count<4)gamma_mem[param_resp_count*16+i]<=mem_rd_resp_data[i*16+:16];
                            else if(param_resp_count<8)beta_mem[(param_resp_count-4)*16+i]<=mem_rd_resp_data[i*16+:16];
                            else bias_mem[(param_resp_count-8)*16+i]<=mem_rd_resp_data[i*16+:16];
                        end
                        param_resp_count<=param_resp_count+1'b1;
                        if(param_resp_count==11)params_loaded<=1;
                    end
                end
                if(x_response)begin
                    if(x_fifo_count==X_DEPTH)begin error_valid<=1;end
                    else begin x_fifo[x_wr_ptr]<=mem_rd_resp_data;x_wr_ptr<=x_wr_ptr+1'b1;end
                    x_lines<=x_lines+1'b1;
                end
                case({x_response&&(x_fifo_count<X_DEPTH),x_pop})
                    2'b10:x_fifo_count<=x_fifo_count+1'b1;
                    2'b01:x_fifo_count<=x_fifo_count-1'b1;
                    default:begin end
                endcase
                if(x_pop)x_rd_ptr<=x_rd_ptr+1'b1;

                if(mxe_issue_valid&&mxe_issue_last&&!mxe_issue_ready)begin
                    // The middle/last beat of an already reserved tile is legal.
                    if(credit_used>=ACC_DEPTH+1)error_valid<=1;
                end
                case({mxe_issue_valid&&mxe_issue_last,acc_push})
                    2'b10:outstanding_tiles<=outstanding_tiles+1'b1;
                    2'b01:outstanding_tiles<=outstanding_tiles-1'b1;
                    default:begin end
                endcase
                if(acc_push)begin
                    acc_received<=acc_received+1'b1;
                    if(|converted_error)error_valid<=1;
                    if(acc_fifo_count==ACC_DEPTH)begin error_valid<=1;tile_drops<=tile_drops+1'b1;end
                    else begin
                        acc_fifo_data[acc_wr_ptr]<=converted_tile;acc_fifo_rg[acc_wr_ptr]<=acc_row_group;
                        acc_fifo_nt[acc_wr_ptr]<=acc_col_tile;acc_fifo_row_valid[acc_wr_ptr]<=acc_row_valid;
                        acc_fifo_last[acc_wr_ptr]<=acc_last;acc_wr_ptr<=acc_wr_ptr+1'b1;
                    end
                end
                case({acc_push_accept,acc_pop})
                    2'b10:acc_fifo_count<=acc_fifo_count+1'b1;
                    2'b01:acc_fifo_count<=acc_fifo_count-1'b1;
                    default:begin end
                endcase
                if(acc_pop)acc_rd_ptr<=acc_rd_ptr+1'b1;

                if(x_fire)begin
                    residual_beats<=residual_beats+1'b1;
                    if(|residual_error)error_valid<=1;
                    if(pair_beat==3)begin pair_valid<=0;pair_beat<=0;end
                    else pair_beat<=pair_beat+1'b1;
                end
                if(acc_pop)begin
                    if(!pair_have_even)begin
                        if(acc_fifo_nt[acc_rd_ptr][0])error_valid<=1;
                        pair_pending_even<=acc_fifo_data[acc_rd_ptr];pair_pending_rg<=acc_fifo_rg[acc_rd_ptr];
                        pair_pending_nt<=acc_fifo_nt[acc_rd_ptr];pair_pending_row_valid<=acc_fifo_row_valid[acc_rd_ptr];
                        pair_have_even<=1;
                    end else begin
                        if(!acc_fifo_nt[acc_rd_ptr][0]||(acc_fifo_rg[acc_rd_ptr]!=pair_pending_rg))error_valid<=1;
                        pair_even<=pair_pending_even;pair_odd<=acc_fifo_data[acc_rd_ptr];
                        pair_rg<=pair_pending_rg;pair_nt<=pair_pending_nt;pair_row_valid<=pair_pending_row_valid;
                        pair_last<=acc_fifo_last[acc_rd_ptr];pair_valid<=1;pair_have_even<=0;pair_beat<=0;
                    end
                end
                if(final_group_beat)group_active<=0;
                if(group_accept)begin group_active<=1;accepted_group<=group_row_group;end
                if(result_done)begin active<=0;busy<=0;done_valid<=1;end
            end
        end
    end
endmodule
