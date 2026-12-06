// Two-stage integer-to-binary32 packer. The register boundary separates
// sign/exponent preparation from normalization and round-to-nearest-even.
module mxfp8_fp32_pack #(
    parameter INT_W = 64,
    parameter COUNT_W = 7,
    parameter signed [10:0] COMMON_EXP = -11'sd32
) (
    input  wire                    clk,
    input  wire                    rst_n,
    input  wire                    is_nan,
    input  wire                    is_overflow,
    input  wire signed [INT_W:0]   acc_sum,
    input  wire [COUNT_W-1:0]      leading_zero_count,
    output reg  [31:0]             fp32_out
);

localparam EXT_W = INT_W + 1;
localparam [COUNT_W-1:0] EXT_W_COUNT = EXT_W;
localparam [COUNT_W-1:0] DATA_MSB_POS = INT_W - 1;

// Stage 1 prepares magnitude, exponent and shift controls.
wire                  s1_acc_sign;
wire [EXT_W-1:0]      s1_acc_abs;
wire                  s1_acc_zero;
reg  [COUNT_W-1:0]    s1_lzc_clamped;
reg                   s1_lzc_at_max;
reg  [COUNT_W-1:0]    s1_msb_pos;
reg  signed [11:0]    s1_fp32_exp_unbiased;
reg  signed [11:0]    s1_norm_shift;
reg  signed [11:0]    s1_sub_shift;

assign s1_acc_sign = acc_sum[INT_W];
assign s1_acc_abs  = s1_acc_sign ? (~acc_sum[EXT_W-1:0] + {{INT_W{1'b0}}, 1'b1})
                                 : acc_sum[EXT_W-1:0];
assign s1_acc_zero = ~|s1_acc_abs;

always @(*) begin
    s1_lzc_clamped       = leading_zero_count;
    if (s1_lzc_clamped > EXT_W_COUNT)
        s1_lzc_clamped = EXT_W_COUNT;
    s1_lzc_at_max        = (s1_lzc_clamped == EXT_W_COUNT);
    s1_msb_pos           = DATA_MSB_POS - s1_lzc_clamped;
    s1_fp32_exp_unbiased = COMMON_EXP + $signed({1'b0, s1_msb_pos});
    s1_norm_shift        = $signed({1'b0, s1_msb_pos}) - 12'sd23;
    s1_sub_shift         = -($signed(COMMON_EXP) + 12'sd149);
end

// Pipeline boundary.
reg                   s2_is_nan;
reg                   s2_is_overflow_in;
reg                   s2_lzc_at_max;
reg                   s2_acc_sign;
reg  [EXT_W-1:0]      s2_acc_abs;
reg                   s2_acc_zero;
reg  signed [11:0]    s2_fp32_exp_unbiased;
reg  signed [11:0]    s2_norm_shift;
reg  signed [11:0]    s2_sub_shift;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        s2_is_nan            <= 1'b0;
        s2_is_overflow_in    <= 1'b0;
        s2_lzc_at_max        <= 1'b0;
        s2_acc_sign          <= 1'b0;
        s2_acc_abs           <= {EXT_W{1'b0}};
        s2_acc_zero          <= 1'b0;
        s2_fp32_exp_unbiased <= 12'sd0;
        s2_norm_shift        <= 12'sd0;
        s2_sub_shift         <= 12'sd0;
    end else begin
        s2_is_nan            <= is_nan;
        s2_is_overflow_in    <= is_overflow;
        s2_lzc_at_max        <= s1_lzc_at_max;
        s2_acc_sign          <= s1_acc_sign;
        s2_acc_abs           <= s1_acc_abs;
        s2_acc_zero          <= s1_acc_zero;
        s2_fp32_exp_unbiased <= s1_fp32_exp_unbiased;
        s2_norm_shift        <= s1_norm_shift;
        s2_sub_shift         <= s1_sub_shift;
    end
end

// Stage 2 normalizes, rounds and assembles binary32.

function [24:0] round_to_24;
    input [EXT_W-1:0] value;
    input signed [11:0] rshift_signed;
    reg   [EXT_W-1:0] shifted_ext;
    reg   [24:0]      rounded;
    reg               guard_bit;
    reg               sticky_bit;
    integer           idx;
    integer           lshift;
    integer           rshift;
begin
    shifted_ext = {EXT_W{1'b0}};
    rounded     = 25'd0;
    guard_bit   = 1'b0;
    sticky_bit  = 1'b0;
    lshift      = 0;
    rshift      = rshift_signed;

    if (rshift <= 0) begin
        lshift = -rshift;
        shifted_ext = value << lshift;
        rounded = shifted_ext[24:0];
    end else begin
        if (rshift < EXT_W)
            shifted_ext = value >> rshift;
        else
            shifted_ext = {EXT_W{1'b0}};

        rounded = shifted_ext[24:0];

        if (rshift <= EXT_W)
            guard_bit = value[rshift-1];
        else
            guard_bit = 1'b0;

        sticky_bit = 1'b0;
        for (idx = 0; idx < EXT_W; idx = idx + 1) begin
            if (idx < (rshift - 1))
                sticky_bit = sticky_bit | value[idx];
        end

        if (guard_bit && (sticky_bit || rounded[0]))
            rounded = rounded + 25'd1;
    end

    round_to_24 = rounded;
end
endfunction

reg [24:0]  s2_sig25;
reg [24:0]  s2_sub_sig25;
reg signed [11:0] s2_fp32_exp_rounded;
reg [7:0]   s2_fp32_exp_field;
reg [22:0]  s2_fp32_frac_field;
reg [31:0]  s2_fp32_out;

always @(*) begin
    s2_sig25            = 25'd0;
    s2_sub_sig25        = 25'd0;
    s2_fp32_exp_rounded = 12'sd0;
    s2_fp32_exp_field   = 8'd0;
    s2_fp32_frac_field  = 23'd0;
    s2_fp32_out         = 32'd0;

    // Special-case priority is part of the bit-exact contract.
    if (s2_is_nan) begin
        s2_fp32_out = 32'h7FC0_0000;
    end else if (s2_acc_zero || s2_lzc_at_max) begin
        s2_fp32_out = {s2_acc_sign, 31'd0};
    end else if (s2_is_overflow_in) begin
        s2_fp32_out = {s2_acc_sign, 8'hFF, 23'd0};
    end else if (s2_fp32_exp_unbiased > 12'sd127) begin
        s2_fp32_out = {s2_acc_sign, 8'hFF, 23'd0};
    end else if (s2_fp32_exp_unbiased >= -12'sd126) begin
        s2_sig25 = round_to_24(s2_acc_abs, s2_norm_shift);
        if (s2_sig25[24]) begin
            s2_fp32_exp_rounded = s2_fp32_exp_unbiased + 12'sd1;
            s2_fp32_frac_field  = s2_sig25[23:1];
        end else begin
            s2_fp32_exp_rounded = s2_fp32_exp_unbiased;
            s2_fp32_frac_field  = s2_sig25[22:0];
        end
        if (s2_fp32_exp_rounded > 12'sd127) begin
            s2_fp32_out = {s2_acc_sign, 8'hFF, 23'd0};
        end else begin
            s2_fp32_exp_field = s2_fp32_exp_rounded + 12'sd127;
            s2_fp32_out = {s2_acc_sign, s2_fp32_exp_field, s2_fp32_frac_field};
        end
    end else begin
        s2_sub_sig25 = round_to_24(s2_acc_abs, s2_sub_shift);
        if (s2_sub_sig25[23]) begin
            s2_fp32_out = {s2_acc_sign, 8'd1, 23'd0};
        end else if (s2_sub_sig25[22:0] == 23'd0) begin
            s2_fp32_out = {s2_acc_sign, 31'd0};
        end else begin
            s2_fp32_out = {s2_acc_sign, 8'd0, s2_sub_sig25[22:0]};
        end
    end

    fp32_out = s2_fp32_out;
end

endmodule
