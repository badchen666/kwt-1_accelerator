// N4 integration: four-slot Buffer, online statistics, shared rsqrt LUT,
// and eight-lane normalization/affine. Softmax-side pins remain unused here.
module ln_q88_n4_top (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          ln_mode,
    input  wire          dual_slot_mode,

    input  wire          group_valid,
    output wire          group_ready,
    input  wire [4:0]    group_row_group,
    input  wire [3:0]    group_row_valid,
    input  wire [1:0]    group_slot,
    input  wire          x_valid,
    output wire          x_ready,
    input  wire [127:0]  x_data,

    input  wire [1023:0] gamma_flat,
    input  wire [1023:0] beta_flat,
    output wire          y_valid,
    input  wire          y_ready,
    output wire [127:0]  y_data,
    output wire [143:0]  y_n_data,
    output wire [4:0]    y_row_group,
    output wire [3:0]    y_row_valid,
    output wire [4:0]    y_pair_index,
    output wire          y_last,
    output wire [7:0]    y_error,

    output wire          r_done_valid,
    output wire [1:0]    r_done_slot,
    output wire [71:0]   r_context,
    output wire [31:0]   rsqrt_request_count,
    output wire [31:0]   rsqrt_queued_cycle_count,
    output wire          protocol_error,
    output wire          busy,

    // Unused Softmax interface of the shared physical Buffer.
    input  wire          group_cmd_valid,
    output wire          group_cmd_ready,
    input  wire [4:0]    group_cmd_row_group,
    input  wire          s_valid,
    input  wire [255:0]  s_data,
    input  wire [4:0]    s_row_group,
    input  wire [4:0]    s_col_tile,
    input  wire [3:0]    s_row_valid,
    input  wire [3:0]    s_col_valid,
    input  wire          s_last,
    input  wire [15:0]   s_convert_error,
    output wire          s_out_valid,
    input  wire          s_out_ready,
    output wire [127:0]  s_out_data,
    output wire [7:0]    s_out_valid_mask,
    output wire [4:0]    s_out_row_group,
    output wire [5:0]    s_out_pair_index,
    output wire          s_out_last,
    output wire [7:0]    credit_available,
    output wire [7:0]    fifo_occupancy,
    output wire          fifo_busy,
    output wire          s_fifo_overflow,
    output wire          s_fifo_underflow,
    output wire          s_protocol_error,
    output wire          s_convert_error_sticky,
    output wire          ln_protocol_error
);
    wire stat_req_valid, stat_req_ready;
    wire [4:0] stat_req_row_group;
    wire [3:0] stat_req_row_valid;
    wire [1:0] stat_req_slot;
    wire stat_done_valid;
    wire [1:0] stat_done_slot;
    wire [87:0] stat_context_s;
    wire [147:0] stat_context_q;
    wire [171:0] stat_context_d;
    wire [175:0] stat_context_v;
    wire [3:0] stat_context_constant;
    wire [11:0] stat_context_error;
    wire stats_protocol_error, stats_busy;

    wire ln_wr_valid, ln_wr_ready;
    wire [6:0] ln_wr_addr;
    wire [127:0] ln_wr_data;
    wire ln_rd_valid, ln_rd_ready;
    wire [6:0] ln_rd_addr;
    wire ln_rd_data_valid;
    wire [127:0] ln_rd_data;

    wire raw_valid, raw_ready;
    wire [127:0] raw_data;
    wire [4:0] raw_row_group;
    wire [3:0] raw_row_valid;
    wire [4:0] raw_pair_index;
    wire raw_last;
    wire [1:0] raw_slot;
    wire scheduler_protocol_error, scheduler_busy;

    wire [87:0] norm_context_s;
    wire [3:0] norm_context_constant;
    wire [11:0] norm_context_error;
    wire rsqrt_protocol_error, rsqrt_busy, normalize_busy;
    wire scheduler_x_valid,scheduler_x_ready,stats4_x_ready;
`ifdef LN_Q88_LANE4
    assign scheduler_x_valid=x_valid&&stats4_x_ready;
    assign x_ready=scheduler_x_ready&&stats4_x_ready;
`else
    assign scheduler_x_valid=x_valid;
    assign x_ready=scheduler_x_ready;
`endif

    ln_q88_n4_slot_scheduler scheduler (
        .clk(clk), .rst_n(rst_n), .ln_mode(ln_mode), .dual_slot_mode(dual_slot_mode),
        .group_valid(group_valid), .group_ready(group_ready),
        .group_row_group(group_row_group), .group_row_valid(group_row_valid),
        .group_slot(group_slot), .x_valid(scheduler_x_valid), .x_ready(scheduler_x_ready), .x_data(x_data),
        .stat_req_valid(stat_req_valid), .stat_req_ready(stat_req_ready),
        .stat_req_row_group(stat_req_row_group), .stat_req_row_valid(stat_req_row_valid),
        .stat_req_slot(stat_req_slot), .stat_done_valid(r_done_valid),
        .stat_done_slot(r_done_slot), .ln_wr_valid(ln_wr_valid),
        .ln_wr_ready(ln_wr_ready), .ln_wr_addr(ln_wr_addr), .ln_wr_data(ln_wr_data),
        .ln_rd_valid(ln_rd_valid), .ln_rd_ready(ln_rd_ready), .ln_rd_addr(ln_rd_addr),
        .ln_rd_data_valid(ln_rd_data_valid), .ln_rd_data(ln_rd_data),
        .y_valid(raw_valid), .y_ready(raw_ready), .y_data(raw_data),
        .y_row_group(raw_row_group), .y_row_valid(raw_row_valid),
        .y_pair_index(raw_pair_index), .y_last(raw_last), .y_slot(raw_slot),
        .protocol_error(scheduler_protocol_error), .busy(scheduler_busy)
    );

    softmax_s_vector_fifo buffer_inst (
        .clk(clk), .rst_n(rst_n), .ffn_mode(1'b0),
        .group_cmd_valid(group_cmd_valid), .group_cmd_ready(group_cmd_ready),
        .group_cmd_row_group(group_cmd_row_group),
        .s_valid(s_valid), .s_data(s_data), .s_row_group(s_row_group),
        .s_col_tile(s_col_tile), .s_row_valid(s_row_valid),
        .s_col_valid(s_col_valid), .s_last(s_last),
        .s_convert_error(s_convert_error), .s_out_valid(s_out_valid),
        .s_out_ready(s_out_ready), .s_out_data(s_out_data),
        .s_out_valid_mask(s_out_valid_mask), .s_out_row_group(s_out_row_group),
        .s_out_pair_index(s_out_pair_index), .s_out_last(s_out_last),
        .credit_available(credit_available), .fifo_occupancy(fifo_occupancy),
        .busy(fifo_busy), .s_fifo_overflow(s_fifo_overflow),
        .s_fifo_underflow(s_fifo_underflow), .s_protocol_error(s_protocol_error),
        .s_convert_error_sticky(s_convert_error_sticky),
        .ln_mode(ln_mode), .ln_wr_valid(ln_wr_valid), .ln_wr_ready(ln_wr_ready),
        .ln_wr_addr(ln_wr_addr), .ln_wr_data(ln_wr_data),
        .ln_rd_valid(ln_rd_valid), .ln_rd_ready(ln_rd_ready),
        .ln_rd_addr(ln_rd_addr), .ln_rd_data_valid(ln_rd_data_valid),
        .ln_rd_data(ln_rd_data), .ln_protocol_error(ln_protocol_error)
    );

`ifdef LN_Q88_LANE4
    ln_q88_online_stats4 stats (
        .clk(clk), .rst_n(rst_n),
        .x_valid(ln_wr_valid && ln_wr_ready),.x_ready(stats4_x_ready),
        .x_addr(ln_wr_addr), .x_data(ln_wr_data),
`else
    ln_q88_online_stats stats (
        .clk(clk), .rst_n(rst_n),
        .x_accept(ln_wr_valid && ln_wr_ready),
        .x_addr(ln_wr_addr), .x_data(ln_wr_data),
`endif
        .stat_req_valid(stat_req_valid), .stat_req_ready(stat_req_ready),
        .stat_req_slot(stat_req_slot),
        .stat_done_valid(stat_done_valid), .stat_done_slot(stat_done_slot),
        .stat_context_slot(stat_done_slot),
        .stat_context_s(stat_context_s), .stat_context_q(stat_context_q),
        .stat_context_d(stat_context_d), .stat_context_v(stat_context_v),
        .stat_context_constant(stat_context_constant),
        .stat_context_error(stat_context_error),
        .protocol_error(stats_protocol_error), .busy(stats_busy)
    );

`ifdef LN_Q88_RSQRT_X4
    ln_q88_rsqrt_scheduler_x4 rsqrt_scheduler (
`elsif LN_Q88_RSQRT_II8
    ln_q88_rsqrt_scheduler_ii8 rsqrt_scheduler (
`else
    ln_q88_rsqrt_scheduler rsqrt_scheduler (
`endif
        .clk(clk), .rst_n(rst_n),
        .stat_done_valid(stat_done_valid), .stat_done_slot(stat_done_slot),
        .stat_context_s(stat_context_s), .stat_context_v(stat_context_v),
        .stat_context_constant(stat_context_constant),
        .stat_context_error(stat_context_error),
        .group_r_done_valid(r_done_valid), .group_r_done_slot(r_done_slot),
        .norm_context_slot(raw_slot), .norm_context_s(norm_context_s),
        .norm_context_r(r_context), .norm_context_constant(norm_context_constant),
        .norm_context_error(norm_context_error),
        .protocol_error(rsqrt_protocol_error), .busy(rsqrt_busy),
        .request_count(rsqrt_request_count), .queued_cycle_count(rsqrt_queued_cycle_count)
    );

`ifdef LN_Q88_LANE4
    ln_q88_normalize4 normalize (
`else
    ln_q88_normalize8 normalize (
`endif
        .clk(clk), .rst_n(rst_n),
        .x_valid(raw_valid), .x_ready(raw_ready), .x_data(raw_data),
        .x_row_group(raw_row_group), .x_row_valid(raw_row_valid),
        .x_pair_index(raw_pair_index), .x_last(raw_last), .x_slot(raw_slot),
        .context_s(norm_context_s), .context_r(r_context),
        .context_constant(norm_context_constant), .context_error(norm_context_error),
        .gamma_flat(gamma_flat), .beta_flat(beta_flat),
        .y_valid(y_valid), .y_ready(y_ready), .y_data(y_data), .y_n_data(y_n_data),
        .y_row_group(y_row_group), .y_row_valid(y_row_valid),
        .y_pair_index(y_pair_index), .y_last(y_last), .y_error(y_error),
        .busy(normalize_busy)
    );

    assign protocol_error = scheduler_protocol_error || stats_protocol_error ||
                            rsqrt_protocol_error || ln_protocol_error;
    assign busy = scheduler_busy || stats_busy || rsqrt_busy || normalize_busy;
endmodule
