module fp32_pack (
    input  wire        is_nan,
    input  wire signed [21:0] mant_acc_sum,
    input  wire signed [10:0] acc_sum_exp,
    output reg  [31:0] fp32_out
);

wire        acc_sign;
wire [21:0] acc_abs;
wire        acc_zero;
wire [4:0]  msb_pos;

reg  signed [10:0] fp32_exp_unbiased;
reg  [23:0] sig24;
reg  [23:0] sub_sig24;
reg  [7:0]  fp32_exp_field;
reg  [22:0] fp32_frac_field;
reg  [5:0]  sub_shift;

function [23:0] rshift_rne_24;
    input [23:0] value;
    input [5:0]  shamt;
    reg   [23:0] shifted;
    reg          guard_bit;
    reg          sticky_bit;
    reg          lsb_bit;
    integer      idx;
begin
    if (shamt == 0) begin
        rshift_rne_24 = value;
    end else if (shamt > 24) begin
        rshift_rne_24 = 24'd0;
    end else if (shamt == 24) begin
        rshift_rne_24 = (value > 24'h800000) ? 24'd1 : 24'd0;
    end else begin
        shifted = value >> shamt;
        guard_bit = value[shamt-1];
        sticky_bit = 1'b0;
        for (idx = 0; idx < 24; idx = idx + 1) begin
            if (idx < (shamt - 1))
                sticky_bit = sticky_bit | value[idx];
        end
        lsb_bit = shifted[0];

        if (guard_bit && (sticky_bit || lsb_bit))
            rshift_rne_24 = shifted + 24'd1;
        else
            rshift_rne_24 = shifted;
    end
end
endfunction

assign acc_sign = mant_acc_sum[21];
assign acc_abs  = acc_sign ? (~mant_acc_sum + 22'd1) : mant_acc_sum;

lzd u_lzd (
    .data_in(acc_abs),
    .all_zero(acc_zero),
    .msb_pos(msb_pos)
);

always @(*) begin
    fp32_exp_unbiased = acc_sum_exp + $signed({6'b0, msb_pos});
    sig24             = 24'd0;
    sub_sig24         = 24'd0;
    fp32_exp_field    = 8'd0;
    fp32_frac_field   = 23'd0;
    sub_shift         = 6'd0;

    if (is_nan) begin
        fp32_out = 32'h7FC00000;
    end else if (acc_zero) begin
        fp32_out = {acc_sign, 31'd0};
    end else begin
        sig24 = {2'b0, acc_abs} << (5'd23 - {1'b0, msb_pos});

        if (fp32_exp_unbiased > 11'sd127) begin
            fp32_out = {acc_sign, 8'hFF, 23'd0};
        end else if (fp32_exp_unbiased >= -11'sd126) begin
            fp32_exp_field  = fp32_exp_unbiased + 11'sd127;
            fp32_frac_field = sig24[22:0];
            fp32_out = {acc_sign, fp32_exp_field, fp32_frac_field};
        end else begin
            sub_shift = -11'sd126 - fp32_exp_unbiased;

            if (sub_shift > 6'd24) begin
                sub_sig24 = 24'd0;
            end else begin
                sub_sig24 = rshift_rne_24(sig24, sub_shift);
            end

            if (sub_sig24 == 24'd0) begin
                fp32_out = {acc_sign, 31'd0};
            end else if (sub_sig24[23]) begin
                fp32_out = {acc_sign, 8'd1, 23'd0};
            end else begin
                fp32_out = {acc_sign, 8'd0, sub_sig24[22:0]};
            end
        end
    end
end

endmodule

module lzd (
    input  wire [21:0] data_in,
    output wire        all_zero,
    output wire [4:0]  msb_pos
);

assign all_zero = ~|data_in;

wire [10:0] s1_data;
wire [5:0]  s2_data;
wire [2:0]  s3_data;

wire [4:0] s1_pos;
wire [4:0] s2_pos;
wire [4:0] s3_pos;

wire s0_sel;
wire s1_sel;
wire s2_sel;

assign s0_sel  = |data_in[21:11];
assign s1_data = s0_sel ? data_in[21:11] : data_in[10:0];
assign s1_pos  = s0_sel ? 5'd11 : 5'd0;

assign s1_sel  = |s1_data[10:5];
assign s2_data = s1_sel ? s1_data[10:5] : {1'b0, s1_data[4:0]};
assign s2_pos  = s1_sel ? (s1_pos + 5'd5) : s1_pos;

assign s2_sel  = |s2_data[5:3];
assign s3_data = s2_sel ? s2_data[5:3] : s2_data[2:0];
assign s3_pos  = s2_sel ? (s2_pos + 5'd3) : s2_pos;

assign msb_pos = all_zero ? 5'd0 :
                 s3_data[2] ? (s3_pos + 5'd2) :
                 s3_data[1] ? (s3_pos + 5'd1) :
                              s3_pos;

endmodule
