// Exact E8M0 scale derivation from a float32 absmax.
//
// Spec v1.1 section 7.2:
//   e = ceil(log2(m/448));  S = clamp(e+127, 0, 254)
// 448 = 1.75 * 2^8, so with m = f * 2^E (f in [0.5,1), exact frexp) the ceil
// is -1 when f <= 0.875 and 0 otherwise:
//   e = E - 9 + (f > 0.875)
// For a normal FP32 m this collapses to S = exp - 8 + (mant > 0x600000).
// Every FP32 subnormal has S < 0 before clamping, hence S = 0.
// Inf -> 254 (defensive); NaN -> 0 (NaN is filtered by the absmax tree).
module quant_scale_e8m0 (
    input  wire [31:0] absmax,
    output reg  [7:0]  scale
);

    reg [7:0]  exp;
    reg [22:0] mant;
    reg [23:0] sig;
    reg        inc;
    reg signed [9:0] s;
    integer    msb;
    integer    lz;

    function integer clz23;
        input [22:0] v;
        integer i;
        begin
            clz23 = 23;
            for (i = 0; i < 23; i = i + 1)
                if (v[i])
                    clz23 = 22 - i;
        end
    endfunction

    always @* begin
        exp   = absmax[30:23];
        mant  = absmax[22:0];
        sig   = 24'd0;
        inc   = 1'b0;
        s     = 10'sd0;
        msb   = 0;
        lz    = 0;
        scale = 8'd0;
        if (exp == 8'hFF) begin
            scale = (mant == 23'd0) ? 8'd254 : 8'd0;
        end else if (exp == 8'h00 && mant == 23'd0) begin
            scale = 8'd0;
        end else if (exp != 8'h00) begin
            inc = (mant > 23'h600000) ? 1'b1 : 1'b0;
            s   = $signed({1'b0, exp}) - 10'sd8 + {{9{1'b0}}, inc};
            scale = (s < 10'sd0) ? 8'd0 :
                    (s > 10'sd254) ? 8'd254 : s[7:0];
        end else begin
            msb = 22 - clz23(mant);
            lz  = 22 - msb;
            sig = {1'b0, mant} << (lz + 1);
            inc = ((sig & 24'h7FFFFF) > 24'h600000) ? 1'b1 : 1'b0;
            s   = $signed(msb) - 10'sd30 + {{9{1'b0}}, inc};
            scale = (s < 10'sd0) ? 8'd0 :
                    (s > 10'sd254) ? 8'd254 : s[7:0];
        end
    end

endmodule
