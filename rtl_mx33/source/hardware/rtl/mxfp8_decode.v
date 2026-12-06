module mxfp8_decode (
    input [7:0] mxfp8_in,
    output sign_calc,
    output [3:0] exp_calc, // Calculated exponent for internal use
    output [3:0] mant_calc, // Extended mantissa for internal calculations
    output is_nan,
    output is_zero,
    output is_inf
);

wire is_subnormal;
wire [3:0] exp;
wire [2:0] mant;

assign sign_calc = mxfp8_in[7];
assign exp = mxfp8_in[6:3];
assign mant = mxfp8_in[2:0];

assign is_inf = 1'b0; // No infinity in E4M3
assign is_nan = &{exp, mant}; // NaN if all exponent and mantissa bits are 1
assign is_zero = ~|{exp, mant}; // Zero if all exponent and mantissa bits are 0
assign is_subnormal = ~|{exp} && |{mant}; // Subnormal if exponent is 0 and mantissa is not 0

assign mant_calc = is_subnormal ? {1'b0, mant} : {1'b1, mant}; // Add implicit leading 1 for normalized numbers
assign exp_calc = is_subnormal ? 4'b1 : exp;

endmodule
