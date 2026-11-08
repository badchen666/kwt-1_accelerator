// ACC65 signed Q33.32 -> signed Q8.8, with no FP32 intermediate.
// Unlike the QK Softmax converter, AWc has no extra divide-by-eight: SHIFT=24.
module acc65_to_q88 (
    input  wire [64:0] acc_sum,
    input  wire        acc_is_nan,
    input  wire        acc_is_overflow,
    output reg  [15:0] q88,
    output reg  [1:0]  convert_error
);
    localparam integer SHIFT = 24;
    localparam [64:0] RANGE_LIMIT = 65'h0000_0080_0000_0000; // 32768 << 24 = 2^39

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
        rounded      = truncated +
                       ((guard_bit && (sticky_bit || truncated[0])) ? 16'd1 : 16'd0);
        range_error  = sign ? (magnitude > RANGE_LIMIT) : (magnitude >= RANGE_LIMIT);
        q88           = 16'd0;
        convert_error = 2'd0;
        if (acc_is_nan || acc_is_overflow) begin
            convert_error = 2'd1;
        end else if (range_error) begin
            convert_error = 2'd2;
        end else if (magnitude == 0) begin
            q88 = 16'd0;
        end else if (sign) begin
            q88 = -rounded;
        end else if (rounded == 16'h8000) begin
            q88 = 16'h7fff;
        end else begin
            q88 = rounded;
        end
    end
endmodule
