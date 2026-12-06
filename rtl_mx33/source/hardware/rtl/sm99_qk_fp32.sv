`timescale 1ns/1ps
// IEEE FP32 raw QK -> /8 -> signed 24-bit fixed with 16 fractional bits.
// Error 1: NaN/Inf. Error 2: unrepresentable finite value. No saturation.
module sm99_qk_fp32(input wire [31:0] qk, output reg signed [23:0] code, output reg [1:0] error);
    reg [7:0] exponent;
    reg [23:0] mantissa;
    reg [24:0] magnitude,quotient;
    reg [24:0] remainder,half;
    integer shift;
    always @* begin
        exponent=qk[30:23];mantissa={1'b1,qk[22:0]};
        magnitude=0;quotient=0;remainder=0;half=0;shift=0;code=0;error=0;
        if(exponent==255)error=1;
        else if(exponent>137)error=2;
        else if(exponent!=0)begin
            shift=137-exponent;
            if(shift<=24)begin
                quotient={1'b0,mantissa} >> shift;
                if(shift!=0)begin
                    remainder={1'b0,mantissa} & ((25'd1 << shift)-1'b1);
                    half=25'd1 << (shift-1);
                    magnitude=quotient+((remainder>half)||((remainder==half)&&quotient[0]));
                end else magnitude=quotient;
            end
            if(magnitude>25'd8388608 || (magnitude==25'd8388608 && !qk[31]))error=2;
            else if(qk[31])code=-$signed(magnitude[23:0]);
            else code=magnitude[23:0];
        end
    end
endmodule
