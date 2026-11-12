// Cross-block accumulation scope.
// Converts each block partial sum into a fixed common-exponent domain and
// accumulates a valid/last-delimited stream in carry-save form.
module mxfp8_stream_accum #(
    parameter STREAM_ACC_W = 64,
    parameter signed [10:0] STREAM_COMMON_EXP = -11'sd32
) (
    input  wire                         clk,
    input  wire                         rst_n,
    input  wire [22:0]                  block_sum_in,
    input  wire [22:0]                  block_carry_in,
    input  wire signed [10:0]           block_exp_in,
    input  wire                         block_is_nan,
    input  wire                         block_is_overflow,
    input  wire                         block_valid_in,
    input  wire                         block_last_in,
    output wire [STREAM_ACC_W-1:0]      acc_sum_out,
    output wire [STREAM_ACC_W-1:0]      acc_carry_out,
    output wire                         acc_is_nan,
    output wire                         acc_is_overflow,
    output wire                         acc_valid_out
);

wire [STREAM_ACC_W-1:0] shift_sum;
wire [STREAM_ACC_W-1:0] shift_carry;
wire shift_overflow;
wire shift_underflow;
wire stream_acc_overflow;

reg block_valid_d1;
reg block_last_d1;
reg block_nan_d1;
reg block_overflow_d1;
reg nan_sticky;
reg shift_overflow_sticky;
reg nan_out;
reg shift_overflow_out;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        block_valid_d1 <= 1'b0;
        block_last_d1 <= 1'b0;
        block_nan_d1 <= 1'b0;
        block_overflow_d1 <= 1'b0;
    end else begin
        block_valid_d1 <= block_valid_in;
        block_last_d1 <= block_last_in;
        block_nan_d1 <= block_is_nan;
        block_overflow_d1 <= block_is_overflow;
    end
end

wire shifter_clk;
encoder_module_clk_gate #(.HOLD_CYCLES(0)) u_shifter_clk_gate (
    .clk(clk),.rst_n(rst_n),.test_en(1'b0),.wake(block_valid_in),
    .gclk(shifter_clk),.clock_enabled());

wallace_variable_shifter #(
    .IN_W(23),
    .OUT_W(STREAM_ACC_W),
    .COMMON_EXP(STREAM_COMMON_EXP)
) shifter (
    .clk(shifter_clk),
    .rst_n(rst_n),
    .sum_in(block_sum_in),
    .carry_in(block_carry_in),
    .acc_sum_exp(block_exp_in),
    .sum_out(shift_sum),
    .carry_out(shift_carry),
    .overflow_out(shift_overflow),
    .underflow_out(shift_underflow)
);

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        nan_sticky <= 1'b0;
        shift_overflow_sticky <= 1'b0;
        nan_out <= 1'b0;
        shift_overflow_out <= 1'b0;
    end else if (block_valid_d1) begin
        nan_sticky <= nan_sticky | block_nan_d1;
        shift_overflow_sticky <= shift_overflow_sticky
                               | shift_overflow
                               | block_overflow_d1;
        if (block_last_d1) begin
            nan_out <= nan_sticky | block_nan_d1;
            shift_overflow_out <= shift_overflow_sticky
                                | shift_overflow
                                | block_overflow_d1;
            nan_sticky <= 1'b0;
            shift_overflow_sticky <= 1'b0;
        end
    end
end

csa5_3_stream_acc #(
    .WIDTH(STREAM_ACC_W),
    .OVF_GUARD(2)
) stream_acc (
    .clk(clk),
    .rst_n(rst_n),
    .valid_in(block_valid_d1),
    .last_in(block_last_d1),
    .sum_in(shift_sum),
    .carry_in(shift_carry),
    .valid_out(acc_valid_out),
    .sum_out(acc_sum_out),
    .carry_out(acc_carry_out),
    .overflow_out(stream_acc_overflow)
);

assign acc_is_nan = nan_out;
assign acc_is_overflow = shift_overflow_out | stream_acc_overflow;

endmodule
