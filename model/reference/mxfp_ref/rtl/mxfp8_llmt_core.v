module mxfp8_llmt_core (
    input                   clk,
    input                   rst_n,
    input                   valid_in,
    input                   last_in,
    input  [32*8-1:0]       data_in,
    input  [7:0]            scale_data_in,
    input  [32*8-1:0]       weight_in,
    input  [7:0]            scale_weight_in,
    output signed [64:0]    final_acc_sum,
    output [6:0]            final_lzc,
    output                  final_is_nan,
    output                  final_is_overflow,
    output                  final_valid
);

wire [31:0] unused_fp32;
wire        unused_valid;

mxfp8_block_acc #(
    .EXTERNAL_FINALIZER(1)
) u_block_acc_core (
    .clk(clk),
    .rst_n(rst_n),
    .valid_in(valid_in),
    .last_in(last_in),
    .data_in_a(data_in),
    .shared_scale_a(scale_data_in),
    .data_in_b(weight_in),
    .shared_scale_b(scale_weight_in),
    .acc_fp32_out(unused_fp32),
    .valid_out(unused_valid),
    .final_acc_sum(final_acc_sum),
    .final_lzc(final_lzc),
    .final_is_nan(final_is_nan),
    .final_is_overflow(final_is_overflow),
    .final_valid(final_valid)
);

endmodule
