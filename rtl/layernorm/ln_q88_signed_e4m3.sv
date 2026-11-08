// Signed S16.F8 to E4M3 with exact magnitude RNE.
// Zero, invalid scales and invalid rows use the project zero code 0x80.
module ln_q88_signed_e4m3 (
    input  wire signed [15:0] value,
    input  wire        [7:0]  scale,
    output reg         [7:0]  code
);
    integer bit_index;
    integer leading;
    integer shift;
    integer exponent;
    reg [16:0] magnitude;
    reg [41:0] normalized;
    reg [41:0] quotient;
    reg [41:0] remainder;
    reg [41:0] half;
    reg [41:0] rounded;
    reg [4:0] exponent_code;
    always @* begin
        code = 8'h80;
        bit_index = 0;
        leading = 0;
        shift = 0;
        exponent = 0;
        magnitude = value[15] ? ({1'b0, ~value} + 17'd1) : {1'b0, value};
        normalized = 42'd0;
        quotient = 42'd0;
        remainder = 42'd0;
        half = 42'd0;
        rounded = 42'd0;
        exponent_code = 5'd0;
        if (value != 0 && scale >= 8'd103 && scale <= 8'd127) begin
            normalized = {25'd0, magnitude} << (8'd128 - scale);
            for (bit_index = 0; bit_index < 42; bit_index = bit_index + 1)
                if (normalized[bit_index]) leading = bit_index;
            if (leading < 3) begin
                code = {value[15], normalized[6:0]};
            end else begin
                shift = leading - 3;
                quotient = normalized >> shift;
                if (shift != 0) begin
                    remainder = normalized & ((42'd1 << shift) - 42'd1);
                    half = 42'd1 << (shift - 1);
                end
                rounded = quotient;
                if (shift != 0 && ((remainder > half) ||
                    (remainder == half && quotient[0])))
                    rounded = quotient + 42'd1;
                exponent = leading - 2;
                if (rounded == 42'd16) begin
                    rounded = 42'd8;
                    exponent = exponent + 1;
                end
                exponent_code = exponent[4:0];
                code = {value[15], 7'd0} |
                       ({exponent_code[4:0], 3'b000} +
                        {3'b000, rounded[4:0]} - 8'd8);
            end
        end
    end
endmodule
