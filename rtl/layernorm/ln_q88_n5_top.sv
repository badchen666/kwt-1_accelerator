// N5 wrapper: N4 LayerNorm plus joint Q8.8 residual and signed MXFP8 outputs.
// N4 advances only when both destinations accept the same Y Entry.
module ln_q88_n5_top (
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
    input  wire          dst_bank,
    output wire          fill_valid,
    input  wire          fill_ready,
    output wire          fill_bank,
    output wire [6:0]    fill_entry,
    output wire [1023:0] fill_data,
    output wire [31:0]   fill_scale,
    output wire          fill_last,
    output wire          protocol_error,
    output wire          busy,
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
    wire core_y_valid, core_y_ready;
    wire [127:0] core_y_data;
    wire [143:0] core_y_n_data;
    wire [4:0] core_y_row_group;
    wire [3:0] core_y_row_valid;
    wire [4:0] core_y_pair_index;
    wire core_y_last;
    wire [7:0] core_y_error;
    wire core_protocol_error, core_busy;

    wire quant_in_valid, quant_in_ready;
    wire block_valid, block_ready;
    wire [2047:0] block_values, block_packer_values;
    wire [67:0] block_maxima;
    wire [4:0] block_row_group;
    wire [2:0] block_index;
    wire [3:0] block_row_valid;
    wire block_last;
    wire block_buffer_busy, block_protocol_error;
    wire packer_busy, entry_protocol_error;
    wire [7:0] common_fill_entry;
    assign fill_entry = common_fill_entry[6:0];

    ln_q88_n4_top core (
        .clk(clk), .rst_n(rst_n), .ln_mode(ln_mode), .dual_slot_mode(dual_slot_mode),
        .group_valid(group_valid), .group_ready(group_ready),
        .group_row_group(group_row_group), .group_row_valid(group_row_valid),
        .group_slot(group_slot), .x_valid(x_valid), .x_ready(x_ready), .x_data(x_data),
        .gamma_flat(gamma_flat), .beta_flat(beta_flat),
        .y_valid(core_y_valid), .y_ready(core_y_ready), .y_data(core_y_data),
        .y_n_data(core_y_n_data), .y_row_group(core_y_row_group),
        .y_row_valid(core_y_row_valid), .y_pair_index(core_y_pair_index),
        .y_last(core_y_last), .y_error(core_y_error),
        .r_done_valid(r_done_valid), .r_done_slot(r_done_slot), .r_context(r_context),
        .rsqrt_request_count(rsqrt_request_count),
        .rsqrt_queued_cycle_count(rsqrt_queued_cycle_count),
        .protocol_error(core_protocol_error), .busy(core_busy),
        .group_cmd_valid(group_cmd_valid), .group_cmd_ready(group_cmd_ready),
        .group_cmd_row_group(group_cmd_row_group),
        .s_valid(s_valid), .s_data(s_data), .s_row_group(s_row_group),
        .s_col_tile(s_col_tile), .s_row_valid(s_row_valid), .s_col_valid(s_col_valid),
        .s_last(s_last), .s_convert_error(s_convert_error),
        .s_out_valid(s_out_valid), .s_out_ready(s_out_ready), .s_out_data(s_out_data),
        .s_out_valid_mask(s_out_valid_mask), .s_out_row_group(s_out_row_group),
        .s_out_pair_index(s_out_pair_index), .s_out_last(s_out_last),
        .credit_available(credit_available), .fifo_occupancy(fifo_occupancy),
        .fifo_busy(fifo_busy), .s_fifo_overflow(s_fifo_overflow),
        .s_fifo_underflow(s_fifo_underflow), .s_protocol_error(s_protocol_error),
        .s_convert_error_sticky(s_convert_error_sticky), .ln_protocol_error(ln_protocol_error)
    );

    assign core_y_ready = y_ready && quant_in_ready;
    assign y_valid = core_y_valid && quant_in_ready;
    assign quant_in_valid = core_y_valid && y_ready;
    assign y_data = core_y_data;
    assign y_n_data = core_y_n_data;
    assign y_row_group = core_y_row_group;
    assign y_row_valid = core_y_row_valid;
    assign y_pair_index = core_y_pair_index;
    assign y_last = core_y_last;
    assign y_error = core_y_error;

    ln_gelu_q88_signed_block_buffer block_buffer (
        .clk(clk), .rst_n(rst_n), .ffn_mode(1'b0),
        .in_valid(quant_in_valid), .in_ready(quant_in_ready),
        .in_values(core_y_data), .in_row_group(core_y_row_group),
        .in_pair_index({2'b00,core_y_pair_index}), .in_row_valid(core_y_row_valid),
        .in_last(core_y_last), .out_valid(block_valid), .out_ready(block_ready),
        .out_values(block_values), .out_packer_values(block_packer_values),
        .out_maxima(block_maxima), .out_row_group(block_row_group),
        .out_block_index(block_index), .out_row_valid(block_row_valid),
        .out_last(block_last), .busy(block_buffer_busy), .protocol_error(block_protocol_error)
    );

    ln_gelu_q88_mxfp8_entry_packer entry_packer (
        .clk(clk), .rst_n(rst_n), .ffn_mode(1'b0),
        .block_valid(block_valid), .block_ready(block_ready),
        .block_values(block_packer_values), .block_maxima(block_maxima),
        .block_row_group(block_row_group), .block_index(block_index),
        .block_row_valid(block_row_valid), .block_last(block_last), .dst_bank(dst_bank),
        .fill_valid(fill_valid), .fill_ready(fill_ready), .fill_bank(fill_bank),
        .fill_entry(common_fill_entry), .fill_data(fill_data), .fill_scale(fill_scale),
        .fill_last(fill_last), .busy(packer_busy), .protocol_error(entry_protocol_error)
    );

    assign protocol_error = core_protocol_error || block_protocol_error || entry_protocol_error;
    assign busy = core_busy || block_buffer_busy || packer_busy;
endmodule
