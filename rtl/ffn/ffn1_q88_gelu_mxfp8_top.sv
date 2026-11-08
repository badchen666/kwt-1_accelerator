// Standalone FFN1 Q8.8 + GELU + MXFP8 wrapper.
// The full Encoder uses ffn1_q88_gelu_core with system-shared storage instead.
module ffn1_q88_gelu_mxfp8_top (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          acc_valid,
    output wire          acc_ready,
    input  wire [16*65-1:0] acc_sum,
    input  wire [15:0]   acc_is_nan,
    input  wire [15:0]   acc_is_overflow,
    input  wire [4:0]    acc_row_group,
    input  wire [5:0]    acc_col_tile,
    input  wire [3:0]    acc_row_valid,
    input  wire [3:0]    acc_col_valid,
    input  wire          acc_last,
    input  wire [4095:0] bias_flat,
    input  wire          dst_bank,
    output wire          fill_valid,
    input  wire          fill_ready,
    output wire          fill_bank,
    output wire [7:0]    fill_entry,
    output wire [1023:0] fill_data,
    output wire [31:0]   fill_scale,
    output wire          fill_last,
    output wire          protocol_error,
    output wire          numeric_error,
    output wire          busy,
    output wire          dbg_hidden_valid,
    output wire [255:0]  dbg_hidden_data,
    output wire [31:0]   dbg_hidden_error,
    output wire          dbg_gelu_valid,
    output wire          dbg_gelu_accept,
    output wire [127:0]  dbg_gelu_data,
    output wire [4:0]    dbg_gelu_row_group,
    output wire [6:0]    dbg_gelu_pair_index
);
    wire hidden_valid, hidden_ready, hidden_last;
    wire [255:0] hidden_data;
    wire [15:0] hidden_error_mask;
    wire [4:0] hidden_row_group;
    wire [5:0] hidden_col_tile;
    wire [3:0] hidden_row_valid, hidden_col_valid;
    wire s_valid, s_ready, s_last;
    wire [127:0] s_data;
    wire [7:0] s_valid_mask;
    wire [4:0] s_row_group;
    wire [6:0] s_pair_index;
    wire quant_valid, quant_ready, quant_last;
    wire [127:0] quant_data;
    wire [4:0] quant_row_group;
    wire [3:0] quant_row_valid;
    wire [6:0] quant_pair_index;
    wire core_busy;

    ffn1_q88_gelu_core core (
        .clk(clk), .rst_n(rst_n),
        .acc_valid(acc_valid), .acc_ready(acc_ready), .acc_sum(acc_sum),
        .acc_is_nan(acc_is_nan), .acc_is_overflow(acc_is_overflow),
        .acc_row_group(acc_row_group), .acc_col_tile(acc_col_tile),
        .acc_row_valid(acc_row_valid), .acc_col_valid(acc_col_valid), .acc_last(acc_last),
        .acc_q88_mode(1'b0), .bias_flat(bias_flat),
        .hidden_valid(hidden_valid), .hidden_ready(hidden_ready), .hidden_data(hidden_data),
        .hidden_error_mask(hidden_error_mask), .hidden_row_group(hidden_row_group),
        .hidden_col_tile(hidden_col_tile), .hidden_row_valid(hidden_row_valid),
        .hidden_col_valid(hidden_col_valid), .hidden_last(hidden_last),
        .s_valid(s_valid), .s_ready(s_ready), .s_data(s_data),
        .s_valid_mask(s_valid_mask), .s_row_group(s_row_group),
        .s_pair_index(s_pair_index), .s_last(s_last),
        .quant_valid(quant_valid), .quant_ready(quant_ready), .quant_data(quant_data),
        .quant_row_group(quant_row_group), .quant_row_valid(quant_row_valid),
        .quant_pair_index(quant_pair_index), .quant_last(quant_last),
        .numeric_error(numeric_error), .busy(core_busy),
        .dbg_hidden_valid(dbg_hidden_valid), .dbg_hidden_data(dbg_hidden_data),
        .dbg_hidden_error(dbg_hidden_error), .dbg_gelu_valid(dbg_gelu_valid),
        .dbg_gelu_accept(dbg_gelu_accept), .dbg_gelu_data(dbg_gelu_data),
        .dbg_gelu_row_group(dbg_gelu_row_group), .dbg_gelu_pair_index(dbg_gelu_pair_index)
    );

    wire [7:0] credit_available, fifo_occupancy;
    wire buffer_busy, fifo_overflow, fifo_underflow, fifo_protocol_error;
    wire fifo_convert_error, ln_protocol_error;
    softmax_s_vector_fifo #(
        .COL_TILE_W(6), .PAIR_W(7), .GROUP_PAIRS(128),
        .LAST_COL_TILE(63), .CHECK_GROUP_CREDIT(0)
    ) s_vector (
        .clk(clk), .rst_n(rst_n), .ffn_mode(1'b1),
        .group_cmd_valid(1'b0), .group_cmd_ready(), .group_cmd_row_group(5'd0),
        .s_valid(hidden_valid && hidden_ready), .s_ready(hidden_ready), .s_data(hidden_data),
        .s_row_group(hidden_row_group), .s_col_tile(hidden_col_tile),
        .s_row_valid(hidden_row_valid), .s_col_valid(hidden_col_valid),
        .s_last(hidden_last), .s_convert_error(hidden_error_mask),
        .s_out_valid(s_valid), .s_out_ready(s_ready), .s_out_data(s_data),
        .s_out_valid_mask(s_valid_mask), .s_out_row_group(s_row_group),
        .s_out_pair_index(s_pair_index), .s_out_last(s_last),
        .credit_available(credit_available), .fifo_occupancy(fifo_occupancy),
        .busy(buffer_busy), .s_fifo_overflow(fifo_overflow),
        .s_fifo_underflow(fifo_underflow), .s_protocol_error(fifo_protocol_error),
        .s_convert_error_sticky(fifo_convert_error),
        .ln_mode(1'b0), .ln_wr_valid(1'b0), .ln_wr_ready(), .ln_wr_addr(7'd0),
        .ln_wr_data(128'd0), .ln_rd_valid(1'b0), .ln_rd_ready(), .ln_rd_addr(7'd0),
        .ln_rd_data_valid(), .ln_rd_data(), .ln_protocol_error(ln_protocol_error)
    );

    wire block_valid, block_ready, block_last, block_busy, block_protocol_error;
    wire [2047:0] block_values;
    wire [67:0] block_maxima;
    wire [4:0] block_group;
    wire [2:0] block_index;
    wire [3:0] block_row_valid;
    ln_gelu_q88_signed_block_buffer block_buffer (
        .clk(clk), .rst_n(rst_n), .ffn_mode(1'b1),
        .in_valid(quant_valid), .in_ready(quant_ready), .in_values(quant_data),
        .in_row_group(quant_row_group), .in_pair_index(quant_pair_index),
        .in_row_valid(quant_row_valid), .in_last(quant_last),
        .out_valid(block_valid), .out_ready(block_ready), .out_values(block_values),
        .out_packer_values(), .out_maxima(block_maxima), .out_row_group(block_group),
        .out_block_index(block_index), .out_row_valid(block_row_valid), .out_last(block_last),
        .busy(block_busy), .protocol_error(block_protocol_error)
    );

    wire packer_busy, packer_protocol_error;
    ln_gelu_q88_mxfp8_entry_packer packer (
        .clk(clk), .rst_n(rst_n), .ffn_mode(1'b1),
        .block_valid(block_valid), .block_ready(block_ready), .block_values(block_values),
        .block_maxima(block_maxima), .block_row_group(block_group), .block_index(block_index),
        .block_row_valid(block_row_valid), .block_last(block_last), .dst_bank(dst_bank),
        .fill_valid(fill_valid), .fill_ready(fill_ready), .fill_bank(fill_bank),
        .fill_entry(fill_entry), .fill_data(fill_data), .fill_scale(fill_scale),
        .fill_last(fill_last), .busy(packer_busy), .protocol_error(packer_protocol_error)
    );

    assign protocol_error = fifo_overflow || fifo_underflow || fifo_protocol_error ||
                            fifo_convert_error || ln_protocol_error ||
                            block_protocol_error || packer_protocol_error;
    assign busy = core_busy || buffer_busy || block_busy || packer_busy;
endmodule
