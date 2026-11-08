// Complete local QK ACC65 -> FX16 -> Softmax -> MXFP8 Entry datapath.
// The Activation reuse buffer itself remains in mxfp8_4mxe_top; this module
// emits entries into the system-level three-way fill arbiter.
module attention_softmax_s4_datapath (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          cmd_valid,
    output wire          cmd_ready,
    input  wire          cfg_result_fmt,
    input  wire          group_cmd_valid,
    output wire          group_cmd_ready,
    input  wire [4:0]    group_cmd_row_group,
    input  wire          acc_valid,
    input  wire [16*65-1:0] acc_sum,
    input  wire [15:0]   acc_is_nan,
    input  wire [15:0]   acc_is_overflow,
    input  wire [4:0]    acc_row_group,
    input  wire [4:0]    acc_col_tile,
    input  wire [3:0]    acc_row_valid,
    input  wire [3:0]    acc_col_valid,
    input  wire          acc_last,
    input  wire          fp32_valid,
    input  wire [511:0]  fp32_data,
    input  wire [4:0]    fp32_row_group,
    input  wire [4:0]    fp32_col_tile,
    input  wire [3:0]    fp32_row_valid,
    input  wire [3:0]    fp32_col_valid,
    input  wire          fp32_last,
    input  wire          dst_bank,
    input  wire          active_bank,
    output wire          fill_valid,
    input  wire          fill_ready,
    output wire          fill_bank,
    output wire [6:0]    fill_entry,
    output wire [1023:0] fill_data,
    output wire [31:0]   fill_scale,
    output wire          fill_last,
    output wire          fx_result_valid,
    output wire [255:0]  fx_result_data,
    output wire [4:0]    fx_result_row_group,
    output wire [4:0]    fx_result_col_tile,
    output wire [3:0]    fx_result_row_valid,
    output wire [3:0]    fx_result_col_valid,
    output wire [15:0]   fx_result_error_mask,
    output wire [7:0]    credit_available,
    output wire [8:0]    exp_fifo_occupancy,
    output wire          softmax_busy,
    output wire          error_valid,
    output wire [15:0]   debug_error_flags,
    output wire [15:0]   debug_pipeline_events
`ifdef ENCODER_GELU_RTL
    , input  wire        ffn1_acc_mode,
    input  wire          ffn_s_valid,
    output wire          ffn_s_ready,
    input  wire [255:0]  ffn_s_data,
    input  wire [15:0]   ffn_s_convert_error,
    input  wire [4:0]    ffn_s_row_group,
    input  wire [5:0]    ffn_s_col_tile,
    input  wire [3:0]    ffn_s_row_valid,
    input  wire [3:0]    ffn_s_col_valid,
    input  wire          ffn_s_last,
    output wire          ffn_s_out_valid,
    input  wire          ffn_s_out_ready,
    output wire [127:0]  ffn_s_out_data,
    output wire [7:0]    ffn_s_out_valid_mask,
    output wire [4:0]    ffn_s_out_row_group,
    output wire [6:0]    ffn_s_out_pair_index,
    output wire          ffn_s_out_last
`endif
`ifdef ENCODER_N6
    ,
    input  wire          n6_ln_mode,
    input  wire          n6_ln_wr_valid,
    output wire          n6_ln_wr_ready,
    input  wire [6:0]    n6_ln_wr_addr,
    input  wire [127:0]  n6_ln_wr_data,
    input  wire          n6_ln_rd_valid,
    output wire          n6_ln_rd_ready,
    input  wire [6:0]    n6_ln_rd_addr,
    output wire          n6_ln_rd_data_valid,
    output wire [127:0]  n6_ln_rd_data,
    output wire          n6_ln_protocol_error
`endif
);
    wire result_valid, result_fmt, result_last, result_error;
    wire [511:0] result_data;
    wire [4:0] result_row_group, result_col_tile;
    wire [3:0] result_row_valid, result_col_valid;
    wire [15:0] result_error_mask;
    wire [1:0] result_error_code;
    wire output_select_busy, output_drain_done;
    wire error_format_switch, error_result_format;

    mxe_result_output_select u_output_select (
        .clk(clk), .rst_n(rst_n),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready), .cfg_result_fmt(cfg_result_fmt),
        .acc_valid_in(acc_valid), .acc_sum_in(acc_sum),
        .acc_is_nan(acc_is_nan), .acc_is_overflow(acc_is_overflow),
        .acc_row_group_in(acc_row_group), .acc_col_tile_in(acc_col_tile),
        .acc_row_valid_in(acc_row_valid), .acc_col_valid_in(acc_col_valid),
        .acc_last_in(acc_last),
        .fp32_valid_in(fp32_valid), .fp32_data_in(fp32_data),
        .fp32_row_group_in(fp32_row_group), .fp32_col_tile_in(fp32_col_tile),
        .fp32_row_valid_in(fp32_row_valid), .fp32_col_valid_in(fp32_col_valid),
        .fp32_last_in(fp32_last),
        .result_valid(result_valid), .result_fmt(result_fmt), .result_data(result_data),
        .result_row_group(result_row_group), .result_col_tile(result_col_tile),
        .result_row_valid(result_row_valid), .result_col_valid(result_col_valid),
        .result_last(result_last), .result_error(result_error),
        .result_error_mask(result_error_mask), .result_error_code(result_error_code),
        .busy(output_select_busy), .output_drain_done(output_drain_done),
        .error_format_switch(error_format_switch),
        .error_result_format(error_result_format)
    );

    // N6 and the FFN1 post-processor consume raw ACC65 directly.  Keep the
    // command/output selector running, but do not inject their tiles into QK Softmax.
    wire fx_result_blocked =
`ifdef ENCODER_N6
        n6_ln_mode
`else
        1'b0
`endif
`ifdef ENCODER_GELU_RTL
        || ffn1_acc_mode
`endif
        ;
    assign fx_result_valid = result_valid && result_fmt && !fx_result_blocked;
    assign fx_result_data = result_data[255:0];
    assign fx_result_row_group = result_row_group;
    assign fx_result_col_tile = result_col_tile;
    assign fx_result_row_valid = result_row_valid;
    assign fx_result_col_valid = result_col_valid;
    assign fx_result_error_mask = result_error_mask;

    wire s_out_valid, s_out_ready, s_out_last;
    wire [127:0] s_out_data;
    wire [7:0] s_out_valid_mask;
    wire [4:0] s_out_row_group;
    wire [6:0] s_out_pair_index;
    wire [7:0] s_fifo_occupancy;
    wire s_fifo_overflow, s_fifo_underflow, s_protocol_error;
    wire s_convert_error_sticky, s_fifo_busy;
    wire shared_group_cmd_ready, shared_s_ready;

`ifdef ENCODER_GELU_RTL
    reg [24:0] ffn_group_open;
    wire ffn_group_needed = ffn_s_valid && !ffn_group_open[ffn_s_row_group];
    wire shared_group_cmd_valid = ffn1_acc_mode ? ffn_group_needed : group_cmd_valid;
    wire [4:0] shared_group_cmd_row_group = ffn1_acc_mode ? ffn_s_row_group : group_cmd_row_group;
    wire shared_s_valid = ffn1_acc_mode ? (ffn_s_valid && ffn_s_ready) : fx_result_valid;
    wire [255:0] shared_s_data = ffn1_acc_mode ? ffn_s_data : fx_result_data;
    wire [4:0] shared_s_row_group = ffn1_acc_mode ? ffn_s_row_group : result_row_group;
    wire [5:0] shared_s_col_tile = ffn1_acc_mode ? ffn_s_col_tile : {1'b0,result_col_tile};
    wire [3:0] shared_s_row_valid = ffn1_acc_mode ? ffn_s_row_valid : result_row_valid;
    wire [3:0] shared_s_col_valid = ffn1_acc_mode ? ffn_s_col_valid : result_col_valid;
    wire shared_s_last = ffn1_acc_mode ? ffn_s_last : (result_col_tile == 5'd24);
    wire [15:0] shared_s_convert_error = ffn1_acc_mode ? ffn_s_convert_error : result_error_mask;
    assign group_cmd_ready = ffn1_acc_mode ? 1'b0 : shared_group_cmd_ready;
    assign ffn_s_ready = ffn1_acc_mode && shared_s_ready &&
                         (!ffn_group_needed || shared_group_cmd_ready);
    assign ffn_s_out_valid = s_out_valid && ffn1_acc_mode;
    assign ffn_s_out_data = s_out_data;
    assign ffn_s_out_valid_mask = s_out_valid_mask;
    assign ffn_s_out_row_group = s_out_row_group;
    assign ffn_s_out_pair_index = s_out_pair_index;
    assign ffn_s_out_last = s_out_last;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            ffn_group_open <= 25'd0;
        else if (!ffn1_acc_mode)
            ffn_group_open <= 25'd0;
        else begin
            if (ffn_s_valid && ffn_s_ready && ffn_s_last)
                ffn_group_open[ffn_s_row_group] <= 1'b0;
            if (ffn_group_needed && shared_group_cmd_ready)
                ffn_group_open[ffn_s_row_group] <= 1'b1;
        end
    end
`else
    wire shared_group_cmd_valid = group_cmd_valid;
    wire [4:0] shared_group_cmd_row_group = group_cmd_row_group;
    wire shared_s_valid = fx_result_valid;
    wire [255:0] shared_s_data = fx_result_data;
    wire [4:0] shared_s_row_group = result_row_group;
    wire [5:0] shared_s_col_tile = {1'b0,result_col_tile};
    wire [3:0] shared_s_row_valid = result_row_valid;
    wire [3:0] shared_s_col_valid = result_col_valid;
    wire shared_s_last = result_col_tile == 5'd24;
    wire [15:0] shared_s_convert_error = result_error_mask;
    assign group_cmd_ready = shared_group_cmd_ready;
`endif

    softmax_s_vector_fifo #(
        .COL_TILE_W(6), .PAIR_W(7), .GROUP_PAIRS(50),
        .LAST_COL_TILE(24), .CHECK_GROUP_CREDIT(1)
    ) u_s_vector_fifo (
        .clk(clk), .rst_n(rst_n),
`ifdef ENCODER_GELU_RTL
        .ffn_mode(ffn1_acc_mode),
`else
        .ffn_mode(1'b0),
`endif
        .group_cmd_valid(shared_group_cmd_valid), .group_cmd_ready(shared_group_cmd_ready),
        .group_cmd_row_group(shared_group_cmd_row_group),
        .s_valid(shared_s_valid), .s_ready(shared_s_ready), .s_data(shared_s_data),
        .s_row_group(shared_s_row_group), .s_col_tile(shared_s_col_tile),
        .s_row_valid(shared_s_row_valid), .s_col_valid(shared_s_col_valid),
        .s_last(shared_s_last), .s_convert_error(shared_s_convert_error),
        .s_out_valid(s_out_valid), .s_out_ready(s_out_ready),
        .s_out_data(s_out_data), .s_out_valid_mask(s_out_valid_mask),
        .s_out_row_group(s_out_row_group), .s_out_pair_index(s_out_pair_index),
        .s_out_last(s_out_last), .credit_available(credit_available),
        .fifo_occupancy(s_fifo_occupancy), .busy(s_fifo_busy),
        .s_fifo_overflow(s_fifo_overflow), .s_fifo_underflow(s_fifo_underflow),
        .s_protocol_error(s_protocol_error),
        .s_convert_error_sticky(s_convert_error_sticky),
`ifdef ENCODER_N6
        .ln_mode(n6_ln_mode), .ln_wr_valid(n6_ln_wr_valid), .ln_wr_ready(n6_ln_wr_ready),
        .ln_wr_addr(n6_ln_wr_addr), .ln_wr_data(n6_ln_wr_data),
        .ln_rd_valid(n6_ln_rd_valid), .ln_rd_ready(n6_ln_rd_ready), .ln_rd_addr(n6_ln_rd_addr),
        .ln_rd_data_valid(n6_ln_rd_data_valid), .ln_rd_data(n6_ln_rd_data),
        .ln_protocol_error(n6_ln_protocol_error)
`else
        .ln_mode(1'b0), .ln_wr_valid(1'b0), .ln_wr_ready(),
        .ln_wr_addr(7'd0), .ln_wr_data(128'd0),
        .ln_rd_valid(1'b0), .ln_rd_ready(), .ln_rd_addr(7'd0),
        .ln_rd_data_valid(), .ln_rd_data(), .ln_protocol_error()
`endif
    );

    wire [63:0] group_max_values;
    wire group_max_valid, tile_max_protocol_error;
    softmax_s_tile_max4 u_tile_max (
        .clk(clk), .rst_n(rst_n),
        .group_cmd_valid(group_cmd_valid), .group_cmd_ready(group_cmd_ready),
        .group_cmd_row_group(group_cmd_row_group),
        .tile_valid(fx_result_valid), .tile_data(fx_result_data),
        .tile_row_group(result_row_group), .tile_col_tile(result_col_tile),
        .tile_row_valid(result_row_valid), .tile_col_valid(result_col_valid),
        .read_row_group(s_out_row_group), .read_max_values(group_max_values),
        .read_max_valid(group_max_valid), .protocol_error(tile_max_protocol_error)
    );

    wire s2_s_ready;
`ifdef ENCODER_GELU_RTL
    wire s2_s_valid = s_out_valid && group_max_valid && !ffn1_acc_mode;
    assign s_out_ready = ffn1_acc_mode ? ffn_s_out_ready : (s2_s_ready && group_max_valid);
`else
    wire s2_s_valid = s_out_valid && group_max_valid;
    assign s_out_ready = s2_s_ready && group_max_valid;
`endif
    wire block_valid, block_ready, block_last;
    wire [2047:0] block_probabilities;
    wire [2047:0] block_packer_probabilities;
    wire [63:0] block_maxima;
    wire [4:0] block_row_group;
    wire [1:0] block_index;
    wire [3:0] block_row_valid;
    wire s2_busy, exp_error_sticky, normalize_error_sticky, reciprocal_error_sticky;
    wire exp_fifo_overflow, exp_fifo_underflow, exp_fifo_protocol_error;
    wire block_protocol_error;
    wire [4:0] s2_debug_events;

    attention_softmax_s2_core u_s2 (
        .clk(clk), .rst_n(rst_n), .normalize_allow(1'b1),
        .s_valid(s2_s_valid), .s_ready(s2_s_ready), .s_data(s_out_data),
        .s_valid_mask(s_out_valid_mask), .s_row_group(s_out_row_group),
        .s_pair_index(s_out_pair_index[5:0]), .s_last(s_out_last),
        .s_row_max(group_max_values),
        .block_valid(block_valid), .block_ready(block_ready),
        .block_probabilities(block_probabilities),
        .block_packer_probabilities(block_packer_probabilities), .block_maxima(block_maxima),
        .block_row_group(block_row_group), .block_index(block_index),
        .block_row_valid(block_row_valid), .block_last(block_last),
        .exp_fifo_occupancy(exp_fifo_occupancy), .busy(s2_busy),
        .exp_error_sticky(exp_error_sticky),
        .normalize_error_sticky(normalize_error_sticky),
        .reciprocal_error_sticky(reciprocal_error_sticky),
        .exp_fifo_overflow(exp_fifo_overflow), .exp_fifo_underflow(exp_fifo_underflow),
        .exp_fifo_protocol_error(exp_fifo_protocol_error),
        .block_protocol_error(block_protocol_error),
        .debug_stall_events(s2_debug_events)
    );

    wire entry_protocol_error;
    softmax_mxfp8_entry_packer u_entry_packer (
        .clk(clk), .rst_n(rst_n),
        .block_valid(block_valid), .block_ready(block_ready),
        .block_probabilities(block_packer_probabilities), .block_maxima(block_maxima),
        .block_row_group(block_row_group), .block_index(block_index),
        .block_row_valid(block_row_valid), .block_last(block_last), .dst_bank(dst_bank),
        .fill_valid(fill_valid), .fill_ready(fill_ready), .fill_bank(fill_bank),
        .fill_entry(fill_entry), .fill_data(fill_data), .fill_scale(fill_scale),
        .fill_last(fill_last), .protocol_error(entry_protocol_error)
    );

    assign softmax_busy = output_select_busy || s_fifo_busy || s2_busy || fill_valid;
    wire shared_ln_error =
`ifdef ENCODER_N6
        n6_ln_protocol_error;
`else
        1'b0;
`endif
    assign error_valid = error_format_switch || error_result_format ||
        s_fifo_overflow || s_fifo_underflow || s_protocol_error ||
        s_convert_error_sticky || tile_max_protocol_error ||
        exp_error_sticky || normalize_error_sticky || reciprocal_error_sticky ||
        exp_fifo_overflow || exp_fifo_underflow || exp_fifo_protocol_error ||
        block_protocol_error || entry_protocol_error || shared_ln_error ||
        (fill_valid && fill_bank == active_bank);
    assign debug_error_flags = {
        (fill_valid && fill_bank == active_bank), entry_protocol_error,
        block_protocol_error, exp_fifo_protocol_error, exp_fifo_underflow,
        exp_fifo_overflow, reciprocal_error_sticky, normalize_error_sticky,
        exp_error_sticky, tile_max_protocol_error, s_convert_error_sticky,
        s_protocol_error, s_fifo_underflow, s_fifo_overflow,
        error_result_format, error_format_switch
    };
    // Non-intrusive pipeline observation for system-level throughput analysis.
    assign debug_pipeline_events = {
        3'd0, fx_result_valid,
        group_cmd_valid && !group_cmd_ready,
        block_valid && block_ready,
        s2_debug_events[4],
        fill_valid && !fill_ready,
        block_valid && !block_ready,
        s2_debug_events[3:0],
        s_out_valid && !group_max_valid,
        s_out_valid && !s2_s_ready,
        s2_s_valid && s2_s_ready
    };
endmodule
