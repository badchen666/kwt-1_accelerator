// N7 synthesis boundary for the complete N6 LN1 stream.
// Functional simulations continue to use dma_parallel_top; this wrapper only
// exposes the real N6 arithmetic, parameter storage, LN and SRAM as one PPA top.
module ln_q88_n6_ppa_top (
    input wire clk,input wire rst_n,
    input wire start_valid,output wire start_ready,
    input wire [31:0] cfg_param_base,input wire [31:0] cfg_x_base,
    output wire busy,output wire done_valid,output wire error_valid,
    output wire params_ready,output wire mxe_issue_ready,
    input wire mxe_issue_valid,input wire mxe_issue_last,
    input wire acc_valid,input wire [16*65-1:0] acc_sum,
    input wire [15:0] acc_is_nan,input wire [15:0] acc_is_overflow,
    input wire [4:0] acc_row_group,input wire [4:0] acc_col_tile,
    input wire [3:0] acc_row_valid,input wire [3:0] acc_col_valid,input wire acc_last,
    output wire mem_rd_req_valid,input wire mem_rd_req_ready,output wire [31:0] mem_rd_req_addr,
    output wire [7:0] mem_rd_req_tag,output wire mem_rd_req_last,output wire [1:0] mem_rd_req_priority,
    output wire mem_rd_req_credit,input wire mem_rd_resp_valid,input wire [255:0] mem_rd_resp_data,
    input wire [7:0] mem_rd_resp_tag,input wire mem_rd_resp_last,
    input wire dst_bank,output wire fill_valid,input wire fill_ready,output wire fill_bank,
    output wire [6:0] fill_entry,output wire [1023:0] fill_data,
    output wire [31:0] fill_scale,output wire fill_last,
    output wire protocol_error,
    output wire [31:0] dbg_acc_received,output wire [31:0] dbg_x_lines,
    output wire [31:0] dbg_residual_beats,output wire [31:0] dbg_tile_drops,
    output wire [5:0] dbg_max_credit_used,output wire [5:0] dbg_credit_used
);
    wire ln_mode;
    wire group_valid,group_ready;
    wire [4:0] group_row_group;
    wire [3:0] group_row_valid;
    wire [1:0] group_slot;
    wire ln_x_valid,ln_x_ready;
    wire [127:0] ln_x_data;
    wire [1023:0] gamma_flat,beta_flat;
    wire result_done;

    wire y_valid,y_last;
    wire [127:0] y_data;
    wire [143:0] y_n_data;
    wire [4:0] y_row_group,y_pair_index;
    wire [3:0] y_row_valid;
    wire [7:0] y_error;
    wire r_done_valid;
    wire [1:0] r_done_slot;
    wire [71:0] r_context;
    wire [31:0] rsqrt_request_count,rsqrt_queued_cycle_count;
    wire ln_protocol_error;
    wire ln_wr_valid,ln_wr_ready,ln_rd_valid,ln_rd_ready,ln_rd_data_valid;
    wire [6:0] ln_wr_addr,ln_rd_addr;
    wire [127:0] ln_wr_data,ln_rd_data;
    wire core_protocol_error,core_busy;

    wire unused_group_cmd_ready,unused_s_out_valid,unused_s_out_last;
    wire [127:0] unused_s_out_data;
    wire [7:0] unused_s_out_valid_mask,unused_credit_available,unused_fifo_occupancy;
    wire [4:0] unused_s_out_row_group;
    wire [5:0] unused_s_out_pair_index;
    wire unused_fifo_busy,unused_s_fifo_overflow,unused_s_fifo_underflow;
    wire unused_s_protocol_error,unused_s_convert_error_sticky;

    wire [255:0] dbg_acc_q88_data;
    wire [4:0] dbg_acc_q88_row_group,dbg_acc_q88_col_tile;
    wire [31:0] dbg_acc_q88_error;
    wire dbg_acc_q88_valid,dbg_residual_valid;
    wire [127:0] dbg_residual_data;
    wire [9:0] dbg_residual_tag;
    wire [7:0] dbg_residual_error;

    assign result_done=fill_valid&&fill_ready&&fill_last&&(fill_entry==7'd49);
    assign protocol_error=error_valid||core_protocol_error||ln_protocol_error;

    encoder_n6_stream stream (
        .clk(clk),.rst_n(rst_n),.start_valid(start_valid),.start_ready(start_ready),
        .cfg_param_base(cfg_param_base),.cfg_x_base(cfg_x_base),.busy(busy),
        .done_valid(done_valid),.error_valid(error_valid),.params_ready(params_ready),
        .ln_mode(ln_mode),.mxe_issue_ready(mxe_issue_ready),
        .mxe_issue_valid(mxe_issue_valid),.mxe_issue_last(mxe_issue_last),
        .acc_valid(acc_valid),.acc_sum(acc_sum),.acc_is_nan(acc_is_nan),
        .acc_is_overflow(acc_is_overflow),.acc_row_group(acc_row_group),
        .acc_col_tile(acc_col_tile),.acc_row_valid(acc_row_valid),
        .acc_col_valid(acc_col_valid),.acc_last(acc_last),
        .mem_rd_req_valid(mem_rd_req_valid),.mem_rd_req_ready(mem_rd_req_ready),
        .mem_rd_req_addr(mem_rd_req_addr),.mem_rd_req_tag(mem_rd_req_tag),
        .mem_rd_req_last(mem_rd_req_last),.mem_rd_req_priority(mem_rd_req_priority),
        .mem_rd_req_credit(mem_rd_req_credit),.mem_rd_resp_valid(mem_rd_resp_valid),
        .mem_rd_resp_data(mem_rd_resp_data),.mem_rd_resp_tag(mem_rd_resp_tag),
        .mem_rd_resp_last(mem_rd_resp_last),.group_valid(group_valid),
        .group_ready(group_ready),.group_row_group(group_row_group),
        .group_row_valid(group_row_valid),.group_slot(group_slot),
        .ln_x_valid(ln_x_valid),.ln_x_ready(ln_x_ready),.ln_x_data(ln_x_data),
        .gamma_flat(gamma_flat),.beta_flat(beta_flat),.result_done(result_done),
        .dbg_acc_q88_valid(dbg_acc_q88_valid),.dbg_acc_q88_data(dbg_acc_q88_data),
        .dbg_acc_q88_row_group(dbg_acc_q88_row_group),.dbg_acc_q88_col_tile(dbg_acc_q88_col_tile),
        .dbg_acc_q88_error(dbg_acc_q88_error),.dbg_residual_valid(dbg_residual_valid),
        .dbg_residual_data(dbg_residual_data),.dbg_residual_tag(dbg_residual_tag),
        .dbg_residual_error(dbg_residual_error),.dbg_acc_received(dbg_acc_received),
        .dbg_x_lines(dbg_x_lines),.dbg_residual_beats(dbg_residual_beats),
        .dbg_tile_drops(dbg_tile_drops),.dbg_max_credit_used(dbg_max_credit_used),
        .dbg_credit_used(dbg_credit_used));

    ln_q88_n5_shared_top core (
        .clk(clk),.rst_n(rst_n),.ln_mode(ln_mode),.dual_slot_mode(1'b0),
        .group_valid(group_valid),.group_ready(group_ready),.group_row_group(group_row_group),
        .group_row_valid(group_row_valid),.group_slot(group_slot),.x_valid(ln_x_valid),
        .x_ready(ln_x_ready),.x_data(ln_x_data),.gamma_flat(gamma_flat),.beta_flat(beta_flat),
        .y_valid(y_valid),.y_ready(1'b1),.y_data(y_data),.y_n_data(y_n_data),
        .y_row_group(y_row_group),.y_row_valid(y_row_valid),.y_pair_index(y_pair_index),
        .y_last(y_last),.y_error(y_error),.r_done_valid(r_done_valid),
        .r_done_slot(r_done_slot),.r_context(r_context),.rsqrt_request_count(rsqrt_request_count),
        .rsqrt_queued_cycle_count(rsqrt_queued_cycle_count),.dst_bank(dst_bank),
        .fill_valid(fill_valid),.fill_ready(fill_ready),.fill_bank(fill_bank),
        .fill_entry(fill_entry),.fill_data(fill_data),.fill_scale(fill_scale),
        .fill_last(fill_last),.protocol_error(core_protocol_error),.busy(core_busy),
        .ln_wr_valid(ln_wr_valid),.ln_wr_ready(ln_wr_ready),.ln_wr_addr(ln_wr_addr),
        .ln_wr_data(ln_wr_data),.ln_rd_valid(ln_rd_valid),.ln_rd_ready(ln_rd_ready),
        .ln_rd_addr(ln_rd_addr),.ln_rd_data_valid(ln_rd_data_valid),.ln_rd_data(ln_rd_data),
        .ln_protocol_error(ln_protocol_error));

    softmax_s_vector_fifo buffer_inst (
        .clk(clk),.rst_n(rst_n),.ffn_mode(1'b0),.group_cmd_valid(1'b0),.group_cmd_ready(unused_group_cmd_ready),
        .group_cmd_row_group(5'd0),.s_valid(1'b0),.s_data(256'd0),.s_row_group(5'd0),
        .s_col_tile(5'd0),.s_row_valid(4'd0),.s_col_valid(4'd0),.s_last(1'b0),
        .s_convert_error(16'd0),.s_out_valid(unused_s_out_valid),.s_out_ready(1'b0),
        .s_out_data(unused_s_out_data),.s_out_valid_mask(unused_s_out_valid_mask),
        .s_out_row_group(unused_s_out_row_group),.s_out_pair_index(unused_s_out_pair_index),
        .s_out_last(unused_s_out_last),.credit_available(unused_credit_available),
        .fifo_occupancy(unused_fifo_occupancy),.busy(unused_fifo_busy),
        .s_fifo_overflow(unused_s_fifo_overflow),.s_fifo_underflow(unused_s_fifo_underflow),
        .s_protocol_error(unused_s_protocol_error),
        .s_convert_error_sticky(unused_s_convert_error_sticky),.ln_mode(ln_mode),
        .ln_wr_valid(ln_wr_valid),.ln_wr_ready(ln_wr_ready),.ln_wr_addr(ln_wr_addr),
        .ln_wr_data(ln_wr_data),.ln_rd_valid(ln_rd_valid),.ln_rd_ready(ln_rd_ready),
        .ln_rd_addr(ln_rd_addr),.ln_rd_data_valid(ln_rd_data_valid),.ln_rd_data(ln_rd_data),
        .ln_protocol_error(ln_protocol_error));
endmodule
