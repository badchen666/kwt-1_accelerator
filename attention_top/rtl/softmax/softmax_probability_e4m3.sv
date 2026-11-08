// UQ1.15 probability to signed-zero E4M3 encoding with exact RNE.
module softmax_probability_e4m3 (
    input  wire [15:0] probability,
    input  wire [7:0]  scale,
    output reg  [7:0]  code
);
    integer bit_index;
    integer leading;
    integer shift;
    integer exponent;
    reg [33:0] normalized;
    reg [33:0] quotient;
    reg [33:0] remainder;
    reg [33:0] half;
    reg [33:0] rounded;
    reg [4:0] exponent_code;
    always @* begin
        code = 8'h80;
        bit_index = 0;
        leading = 0;
        shift = 0;
        exponent = 0;
        normalized = 34'd0;
        quotient = 34'd0;
        remainder = 34'd0;
        half = 34'd0;
        rounded = 34'd0;
        exponent_code = 5'd0;
        if (probability != 0 && scale >= 8'd103 && scale <= 8'd119) begin
            normalized = {18'd0, probability} << (8'd121 - scale);
            for (bit_index = 0; bit_index < 34; bit_index = bit_index + 1)
                if (normalized[bit_index]) leading = bit_index;
            if (leading < 3) begin
                code = normalized[7:0];
            end else begin
                shift = leading - 3;
                quotient = normalized >> shift;
                if (shift != 0) begin
                    remainder = normalized & ((34'd1 << shift) - 34'd1);
                    half = 34'd1 << (shift - 1);
                end
                rounded = quotient;
                if (shift != 0 && ((remainder > half) ||
                    (remainder == half && quotient[0])))
                    rounded = quotient + 34'd1;
                exponent = leading - 2;
                if (rounded == 34'd16) begin
                    rounded = 34'd8;
                    exponent = exponent + 1;
                end
                exponent_code = exponent[4:0];
                code = {exponent_code[4:0], 3'b000} +
                       {3'b000, rounded[4:0]} - 8'd8;
            end
        end
    end
endmodule
