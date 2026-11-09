// Two-row LN arithmetic using the externally owned shared S Vector Buffer.
module ln_q88_n4_external_top (
    input wire clk,input wire rst_n,input wire ln_mode,input wire dual_slot_mode,
    input wire group_valid,output wire group_ready,input wire [5:0] group_row_group,
    input wire [1:0] group_row_valid,input wire [1:0] group_slot,
    input wire x_valid,output wire x_ready,input wire [63:0] x_data,
    input wire [1023:0] gamma_flat,input wire [1023:0] beta_flat,
    output wire y_valid,input wire y_ready,output wire [63:0] y_data,output wire [35:0] y_n_data,
    output wire [5:0] y_row_group,output wire [1:0] y_row_valid,output wire [4:0] y_pair_index,
    output wire y_last,output wire [3:0] y_error,output wire r_done_valid,output wire [1:0] r_done_slot,
    output wire [35:0] r_context,output wire [31:0] rsqrt_request_count,output wire [31:0] rsqrt_queued_cycle_count,
    output wire protocol_error,output wire busy,
    output wire ln_wr_valid,input wire ln_wr_ready,output wire [6:0] ln_wr_addr,output wire [63:0] ln_wr_data,
    output wire ln_rd_valid,input wire ln_rd_ready,output wire [6:0] ln_rd_addr,
    input wire ln_rd_data_valid,input wire [63:0] ln_rd_data,input wire ln_protocol_error
);
    wire stat_req_valid,stat_req_ready,stat_done_valid;wire [5:0] stat_req_row_group;
    wire [1:0] stat_req_row_valid,stat_req_slot,stat_done_slot;
    wire [43:0] stat_context_s,norm_context_s;wire [73:0] stat_context_q;wire [85:0] stat_context_d;wire [87:0] stat_context_v;
    wire [1:0] stat_context_constant,norm_context_constant;wire [5:0] stat_context_error,norm_context_error;
    wire stats_protocol_error,stats_busy,rsqrt_protocol_error,rsqrt_busy,normalize_busy;
    wire raw_valid,raw_ready,raw_last;wire [63:0] raw_data;wire [5:0] raw_row_group;wire [1:0] raw_row_valid,raw_slot;
    wire [4:0] raw_pair_index;wire scheduler_protocol_error,scheduler_busy;
    ln_q88_n4_slot_scheduler scheduler(
        .clk(clk),.rst_n(rst_n),.ln_mode(ln_mode),.dual_slot_mode(dual_slot_mode),.group_valid(group_valid),
        .group_ready(group_ready),.group_row_group(group_row_group),.group_row_valid(group_row_valid),.group_slot(group_slot),
        .x_valid(x_valid),.x_ready(x_ready),.x_data(x_data),.stat_req_valid(stat_req_valid),.stat_req_ready(stat_req_ready),
        .stat_req_row_group(stat_req_row_group),.stat_req_row_valid(stat_req_row_valid),.stat_req_slot(stat_req_slot),
        .stat_done_valid(r_done_valid),.stat_done_slot(r_done_slot),.ln_wr_valid(ln_wr_valid),.ln_wr_ready(ln_wr_ready),
        .ln_wr_addr(ln_wr_addr),.ln_wr_data(ln_wr_data),.ln_rd_valid(ln_rd_valid),.ln_rd_ready(ln_rd_ready),
        .ln_rd_addr(ln_rd_addr),.ln_rd_data_valid(ln_rd_data_valid),.ln_rd_data(ln_rd_data),.y_valid(raw_valid),
        .y_ready(raw_ready),.y_data(raw_data),.y_row_group(raw_row_group),.y_row_valid(raw_row_valid),
        .y_pair_index(raw_pair_index),.y_last(raw_last),.y_slot(raw_slot),.protocol_error(scheduler_protocol_error),.busy(scheduler_busy));
    ln_q88_online_stats stats(
        .clk(clk),.rst_n(rst_n),.x_accept(ln_wr_valid&&ln_wr_ready),.x_addr(ln_wr_addr),.x_data(ln_wr_data),
        .stat_req_valid(stat_req_valid),.stat_req_ready(stat_req_ready),.stat_req_slot(stat_req_slot),
        .stat_done_valid(stat_done_valid),.stat_done_slot(stat_done_slot),.stat_context_slot(stat_done_slot),
        .stat_context_s(stat_context_s),.stat_context_q(stat_context_q),.stat_context_d(stat_context_d),.stat_context_v(stat_context_v),
        .stat_context_constant(stat_context_constant),.stat_context_error(stat_context_error),.protocol_error(stats_protocol_error),.busy(stats_busy));
    ln_q88_rsqrt_scheduler rsqrt_scheduler(
        .clk(clk),.rst_n(rst_n),.stat_done_valid(stat_done_valid),.stat_done_slot(stat_done_slot),.stat_context_s(stat_context_s),
        .stat_context_v(stat_context_v),.stat_context_constant(stat_context_constant),.stat_context_error(stat_context_error),
        .group_r_done_valid(r_done_valid),.group_r_done_slot(r_done_slot),.norm_context_slot(raw_slot),.norm_context_s(norm_context_s),
        .norm_context_r(r_context),.norm_context_constant(norm_context_constant),.norm_context_error(norm_context_error),
        .protocol_error(rsqrt_protocol_error),.busy(rsqrt_busy),.request_count(rsqrt_request_count),.queued_cycle_count(rsqrt_queued_cycle_count));
    ln_q88_normalize8 normalize(
        .clk(clk),.rst_n(rst_n),.x_valid(raw_valid),.x_ready(raw_ready),.x_data(raw_data),.x_row_group(raw_row_group),
        .x_row_valid(raw_row_valid),.x_pair_index(raw_pair_index),.x_last(raw_last),.x_slot(raw_slot),.context_s(norm_context_s),
        .context_r(r_context),.context_constant(norm_context_constant),.context_error(norm_context_error),
        .gamma_flat(gamma_flat),.beta_flat(beta_flat),.y_valid(y_valid),.y_ready(y_ready),.y_data(y_data),.y_n_data(y_n_data),
        .y_row_group(y_row_group),.y_row_valid(y_row_valid),.y_pair_index(y_pair_index),.y_last(y_last),.y_error(y_error),.busy(normalize_busy));
    assign protocol_error=scheduler_protocol_error||stats_protocol_error||rsqrt_protocol_error||ln_protocol_error;
    assign busy=scheduler_busy||stats_busy||rsqrt_busy||normalize_busy;
    wire unused_context=&{1'b0,stat_req_row_group,stat_req_row_valid,stat_context_q,stat_context_d};
endmodule
