// Four-level PPA scope wrappers for the 32x16 MXFP8 array.

module mxfp8_array_blockdot #(
    parameter LANES = 16
) (
    input  wire                         clk,
    input  wire                         rst_n,
    input  wire                         valid_in,
    input  wire                         last_in,
    input  wire [32*8-1:0]              data_in,
    input  wire [7:0]                   scale_data_in,
    input  wire [LANES*32*8-1:0]        weight_in,
    input  wire [LANES*8-1:0]           scale_weight_in,
    output wire [LANES*23-1:0]          block_sum_out,
    output wire [LANES*23-1:0]          block_carry_out,
    output wire [LANES*11-1:0]          block_exp_out,
    output wire [LANES-1:0]             block_is_nan,
    output wire [LANES-1:0]             block_is_overflow,
    output wire [LANES-1:0]             block_valid_out,
    output wire [LANES-1:0]             block_last_out
);

genvar lane;
generate
    for (lane = 0; lane < LANES; lane = lane + 1) begin : lanes
        mxfp8_block_dot_core u_block_dot_core (
            .clk(clk),
            .rst_n(rst_n),
            .valid_in(valid_in),
            .last_in(last_in),
            .data_in_a(data_in),
            .shared_scale_a(scale_data_in),
            .data_in_b(weight_in[lane*256 +: 256]),
            .shared_scale_b(scale_weight_in[lane*8 +: 8]),
            .block_sum_out(block_sum_out[lane*23 +: 23]),
            .block_carry_out(block_carry_out[lane*23 +: 23]),
            .block_exp_out(block_exp_out[lane*11 +: 11]),
            .block_is_nan(block_is_nan[lane]),
            .block_is_overflow(block_is_overflow[lane]),
            .block_valid_out(block_valid_out[lane]),
            .block_last_out(block_last_out[lane])
        );
    end
endgenerate

endmodule

module mxfp8_array_accum #(
    parameter LANES = 16
) (
    input  wire                         clk,
    input  wire                         rst_n,
    input  wire                         valid_in,
    input  wire                         last_in,
    input  wire [32*8-1:0]              data_in,
    input  wire [7:0]                   scale_data_in,
    input  wire [LANES*32*8-1:0]        weight_in,
    input  wire [LANES*8-1:0]           scale_weight_in,
    output wire [LANES*64-1:0]          acc_sum_out,
    output wire [LANES*64-1:0]          acc_carry_out,
    output wire [LANES-1:0]             acc_is_nan,
    output wire [LANES-1:0]             acc_is_overflow,
    output wire [LANES-1:0]             acc_valid_out
);

wire [LANES*23-1:0] block_sum;
wire [LANES*23-1:0] block_carry;
wire [LANES*11-1:0] block_exp;
wire [LANES-1:0] block_nan;
wire [LANES-1:0] block_overflow;
wire [LANES-1:0] block_valid;
wire [LANES-1:0] block_last;

mxfp8_array_blockdot #(.LANES(LANES)) u_array_blockdot (
    .clk(clk),
    .rst_n(rst_n),
    .valid_in(valid_in),
    .last_in(last_in),
    .data_in(data_in),
    .scale_data_in(scale_data_in),
    .weight_in(weight_in),
    .scale_weight_in(scale_weight_in),
    .block_sum_out(block_sum),
    .block_carry_out(block_carry),
    .block_exp_out(block_exp),
    .block_is_nan(block_nan),
    .block_is_overflow(block_overflow),
    .block_valid_out(block_valid),
    .block_last_out(block_last)
);

genvar lane;
generate
    for (lane = 0; lane < LANES; lane = lane + 1) begin : lanes
        mxfp8_stream_accum u_stream_accum (
            .clk(clk),
            .rst_n(rst_n),
            .block_sum_in(block_sum[lane*23 +: 23]),
            .block_carry_in(block_carry[lane*23 +: 23]),
            .block_exp_in(block_exp[lane*11 +: 11]),
            .block_is_nan(block_nan[lane]),
            .block_is_overflow(block_overflow[lane]),
            .block_valid_in(block_valid[lane]),
            .block_last_in(block_last[lane]),
            .acc_sum_out(acc_sum_out[lane*64 +: 64]),
            .acc_carry_out(acc_carry_out[lane*64 +: 64]),
            .acc_is_nan(acc_is_nan[lane]),
            .acc_is_overflow(acc_is_overflow[lane]),
            .acc_valid_out(acc_valid_out[lane])
        );
    end
endgenerate

endmodule

module mxfp8_array_fp32 #(
    parameter LANES = 16
) (
    input  wire                         clk,
    input  wire                         rst_n,
    input  wire                         valid_in,
    input  wire                         last_in,
    input  wire                         result_fmt,
    input  wire [32*8-1:0]              data_in,
    input  wire [7:0]                   scale_data_in,
    input  wire [LANES*32*8-1:0]        weight_in,
    input  wire [LANES*8-1:0]           scale_weight_in,
    output wire [LANES*32-1:0]          data_out,
    output wire [LANES-1:0]             lane_valid_out,
    output wire                         valid_out,
    output wire [LANES*65-1:0]          acc65_sum_out,
    output wire [LANES-1:0]             acc65_is_nan,
    output wire [LANES-1:0]             acc65_is_overflow,
    output wire                         acc65_valid_out
);

wire [LANES*64-1:0] acc_sum;
wire [LANES*64-1:0] acc_carry;
wire [LANES-1:0] acc_nan;
wire [LANES-1:0] acc_overflow;
wire [LANES-1:0] acc_valid;

mxfp8_array_accum #(.LANES(LANES)) u_array_accum (
    .clk(clk),
    .rst_n(rst_n),
    .valid_in(valid_in),
    .last_in(last_in),
    .data_in(data_in),
    .scale_data_in(scale_data_in),
    .weight_in(weight_in),
    .scale_weight_in(scale_weight_in),
    .acc_sum_out(acc_sum),
    .acc_carry_out(acc_carry),
    .acc_is_nan(acc_nan),
    .acc_is_overflow(acc_overflow),
    .acc_valid_out(acc_valid)
);

genvar lane;
generate
    for (lane = 0; lane < LANES; lane = lane + 1) begin : lanes
        wire signed [64:0] acc65_sum = $signed({acc_sum[lane*64+63], acc_sum[lane*64 +: 64]})
                                     + $signed({acc_carry[lane*64+63], acc_carry[lane*64 +: 64]});
        assign acc65_sum_out[lane*65 +: 65] = acc65_sum;
        mxfp8_fp32_finalizer u_fp32_finalizer (
            .clk(clk),
            .rst_n(rst_n),
            .acc_sum_in(acc_sum[lane*64 +: 64]),
            .acc_carry_in(acc_carry[lane*64 +: 64]),
            .acc_is_nan(acc_nan[lane]),
            .acc_is_overflow(acc_overflow[lane]),
            .acc_valid_in(acc_valid[lane] && !result_fmt),
            .fp32_out(data_out[lane*32 +: 32]),
            .valid_out(lane_valid_out[lane])
        );
    end
endgenerate

assign valid_out = &lane_valid_out;
assign acc65_is_nan = acc_nan;
assign acc65_is_overflow = acc_overflow;
assign acc65_valid_out = (&acc_valid) && result_fmt;

endmodule
