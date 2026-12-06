module mxfp8_mul (
    // Operand A
    input sign_a,
    input [3:0] exp_a,
    input [3:0] mant_a,
    input is_nan_a,
    input is_zero_a,

    // Operand B
    input sign_b,
    input [3:0] exp_b,
    input [3:0] mant_b,
    input is_nan_b,
    input is_zero_b,

    // Output
    output sign_out,
    output [4:0] exp_out,
    output [7:0] mant_out,
    output is_nan_out,
    output is_zero_out
);

assign sign_out = sign_a ^ sign_b;
assign is_nan_out = is_nan_a | is_nan_b;
assign is_zero_out = is_zero_a | is_zero_b;
assign exp_out = exp_a + exp_b;
assign mant_out = is_zero_out ? 8'd0 : (mant_a * mant_b);

endmodule
