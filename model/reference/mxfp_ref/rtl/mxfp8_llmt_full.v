// Function-complete one-lane LLMT composed from explicit PPA scopes.
module mxfp8_llmt_full (
    input  wire                    clk,
    input  wire                    rst_n,
    input  wire                    valid_in,
    input  wire                    last_in,
    input  wire [32*8-1:0]         data_in_a,
    input  wire [7:0]              shared_scale_a,
    input  wire [32*8-1:0]         data_in_b,
    input  wire [7:0]              shared_scale_b,
    output wire [31:0]             acc_fp32_out,
    output wire                    valid_out
);

wire [22:0] block_sum;
wire [22:0] block_carry;
wire signed [10:0] block_exp;
wire block_nan;
wire block_overflow;
wire block_valid;
wire block_last;

wire [63:0] acc_sum;
wire [63:0] acc_carry;
wire acc_nan;
wire acc_overflow;
wire acc_valid;

mxfp8_block_dot_core u_block_dot_core (
    .clk(clk),
    .rst_n(rst_n),
    .valid_in(valid_in),
    .last_in(last_in),
    .data_in_a(data_in_a),
    .shared_scale_a(shared_scale_a),
    .data_in_b(data_in_b),
    .shared_scale_b(shared_scale_b),
    .block_sum_out(block_sum),
    .block_carry_out(block_carry),
    .block_exp_out(block_exp),
    .block_is_nan(block_nan),
    .block_is_overflow(block_overflow),
    .block_valid_out(block_valid),
    .block_last_out(block_last)
);

mxfp8_stream_accum u_stream_accum (
    .clk(clk),
    .rst_n(rst_n),
    .block_sum_in(block_sum),
    .block_carry_in(block_carry),
    .block_exp_in(block_exp),
    .block_is_nan(block_nan),
    .block_is_overflow(block_overflow),
    .block_valid_in(block_valid),
    .block_last_in(block_last),
    .acc_sum_out(acc_sum),
    .acc_carry_out(acc_carry),
    .acc_is_nan(acc_nan),
    .acc_is_overflow(acc_overflow),
    .acc_valid_out(acc_valid)
);

mxfp8_fp32_finalizer u_fp32_finalizer (
    .clk(clk),
    .rst_n(rst_n),
    .acc_sum_in(acc_sum),
    .acc_carry_in(acc_carry),
    .acc_is_nan(acc_nan),
    .acc_is_overflow(acc_overflow),
    .acc_valid_in(acc_valid),
    .fp32_out(acc_fp32_out),
    .valid_out(valid_out)
);

endmodule
