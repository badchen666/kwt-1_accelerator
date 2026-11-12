// Final carry-propagate collapse, LZA, normalization, and FP32 RNE pack.
module mxfp8_fp32_finalizer #(
    parameter STREAM_ACC_W = 64,
    parameter signed [10:0] STREAM_COMMON_EXP = -11'sd32
) (
    input  wire                         clk,
    input  wire                         rst_n,
    input  wire [STREAM_ACC_W-1:0]      acc_sum_in,
    input  wire [STREAM_ACC_W-1:0]      acc_carry_in,
    input  wire                         acc_is_nan,
    input  wire                         acc_is_overflow,
    input  wire                         acc_valid_in,
    output wire [31:0]                  fp32_out,
    output wire                         valid_out
);

wire signed [STREAM_ACC_W:0] acc_sum_ext;
wire [6:0] leading_zero_count;
wire [31:0] fp32_pack_out;

reg signed [STREAM_ACC_W:0] acc_sum_ext_d1;
reg is_nan_d1;
reg is_overflow_d1;
reg valid_d1;
reg valid_d2;

assign acc_sum_ext = $signed({acc_sum_in[STREAM_ACC_W-1], acc_sum_in})
                   + $signed({acc_carry_in[STREAM_ACC_W-1], acc_carry_in});

wire lza_clk;
encoder_module_clk_gate #(.HOLD_CYCLES(0)) u_lza_clk_gate (
    .clk(clk),.rst_n(rst_n),.test_en(1'b0),.wake(acc_valid_in),
    .gclk(lza_clk),.clock_enabled());
wire pack_clk;
encoder_module_clk_gate #(.HOLD_CYCLES(0)) u_pack_clk_gate (
    .clk(clk),.rst_n(rst_n),.test_en(1'b0),.wake(valid_d1),
    .gclk(pack_clk),.clock_enabled());

lza #(
    .WIDTH(STREAM_ACC_W),
    .COUNT_W(7)
) lza_u (
    .clk(lza_clk),
    .rst_n(rst_n),
    .S(acc_sum_in),
    .C(acc_carry_in),
    .acc_sum(acc_sum_ext),
    .count_out(leading_zero_count)
);

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        acc_sum_ext_d1 <= {(STREAM_ACC_W+1){1'b0}};
        is_nan_d1 <= 1'b0;
        is_overflow_d1 <= 1'b0;
        valid_d1 <= 1'b0;
        valid_d2 <= 1'b0;
    end else begin
        valid_d1 <= acc_valid_in;
        valid_d2 <= valid_d1;
        if (acc_valid_in) begin
            acc_sum_ext_d1 <= acc_sum_ext;
            is_nan_d1 <= acc_is_nan;
            is_overflow_d1 <= acc_is_overflow;
        end
    end
end

mxfp8_fp32_pack #(
    .INT_W(STREAM_ACC_W),
    .COUNT_W(7),
    .COMMON_EXP(STREAM_COMMON_EXP)
) u_mxfp8_fp32_pack (
    .clk(pack_clk),
    .rst_n(rst_n),
    .is_nan(is_nan_d1),
    .is_overflow(is_overflow_d1),
    .acc_sum(acc_sum_ext_d1),
    .leading_zero_count(leading_zero_count),
    .fp32_out(fp32_pack_out)
);

assign fp32_out = fp32_pack_out;
assign valid_out = valid_d2;

endmodule
