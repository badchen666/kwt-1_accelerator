// ACC65 (signed Q33.32) to Softmax SQ8.8, including the QK / 8 scaling.
// One RNE on the magnitude; no FP32 intermediate value is formed.
module acc65_to_softmax_fx16 (
    input  wire [64:0] acc_sum,
    input  wire        acc_is_nan,
    input  wire        acc_is_overflow,
    output reg  [15:0] fx16,
    output reg  [1:0]  convert_error
);
    localparam integer SHIFT = 27;
    localparam [64:0] RANGE_LIMIT = 65'h0000_0400_0000_0000; // 32768 << 27 = 2^42

    reg        sign;
    reg [64:0] magnitude;
    reg [15:0] truncated;
    reg [15:0] rounded;
    reg        guard_bit;
    reg        sticky_bit;
    reg        range_error;

    always @* begin
        sign         = acc_sum[64];
        magnitude    = sign ? (~acc_sum + 65'd1) : acc_sum;
        truncated    = magnitude[SHIFT+15:SHIFT];
        guard_bit    = magnitude[SHIFT-1];
        sticky_bit   = |magnitude[SHIFT-2:0];
        rounded      = truncated[15:0]
                     + ((guard_bit && (sticky_bit || truncated[0])) ? 16'd1 : 16'd0);
        range_error  = sign ? (magnitude > RANGE_LIMIT)
                            : (magnitude >= RANGE_LIMIT);
        fx16          = 16'd0;
        convert_error = 2'd0;

        if (acc_is_nan || acc_is_overflow) begin
            convert_error = 2'd1;
        end else if (range_error) begin
            convert_error = 2'd2;
        end else if (magnitude == 0) begin
            fx16 = 16'd0;
        end else if (sign) begin
            fx16 = -rounded[15:0];
        end else if (rounded[15:0] == 16'h8000) begin
            // Legal values just below +128 can round to +128.  Saturate only
            // this in-range positive rounding case; +128 itself errors above.
            fx16 = 16'h7fff;
        end else begin
            fx16 = rounded[15:0];
        end
    end
endmodule
