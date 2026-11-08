// FP32 -> E4M3 encoder for one element, aligned by an E8M0 scale byte.
//
// Given x and S, the real value presented to the E4M3 grid is
//   y = x / 2^(S-127)
// The RTL never divides: for a normal FP32 operand the scaled exponent is
// simply exp - S, and for a subnormal FP32 operand the significand is first
// normalised (leading-one count) and the exponent becomes -lz - S.
//
// Rounding is RNE (ties-to-even) on the 3-bit E4M3 mantissa, with the 2^-9
// subnormal grid below 2^-6.  Policy for values outside the finite grid:
//   NaN input      -> 0x00 (NaN is not a number in the source matrix)
//   +/-Inf input   -> +/-448 (0x7E/0xFE), the format has no Inf
//   |y| > 448      -> +/-448 (defensive; spec v1.1 rules never produce it
//                     for a finite block, only the defensive Inf scale-254)
//   +/-0           -> +/-0 (sign preserved)
// Exponent field 15 / mantissa 7 is never emitted (that encoding is NaN).
module quant_fp32_to_e4m3 (
    input  wire [31:0] x,
    input  wire [7:0]  scale,
    output reg  [7:0]  code
);

    reg        sign;
    reg [7:0]  exp;
    reg [22:0] mant;
    reg [23:0] sig;
    reg signed [10:0] e2;
    reg signed [10:0] e2n;
    reg [2:0]  kept;
    reg        rbit;
    reg        sticky;
    reg [3:0]  m3;
    reg [4:0]  exp_field;
    reg [5:0]  shift;
    reg [23:0] q;
    reg [31:0] mask32;
    reg [31:0] rem32;
    reg [31:0] half32;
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
        sign      = 1'b0;
        exp       = 8'd0;
        mant      = 23'd0;
        sig       = 24'd0;
        e2        = 11'sd0;
        e2n       = 11'sd0;
        kept      = 3'd0;
        rbit      = 1'b0;
        sticky    = 1'b0;
        m3        = 4'd0;
        exp_field = 5'd0;
        shift     = 6'd0;
        q         = 24'd0;
        mask32    = 32'd0;
        rem32     = 32'd0;
        half32    = 32'd0;
        lz        = 0;
        code      = 8'h00;

        sign = x[31];
        exp  = x[30:23];
        mant = x[22:0];

        if (exp == 8'hFF) begin
            if (mant != 23'd0)
                code = 8'h00;                    // NaN -> zero
            else
                code = {sign, 7'h7E};            // +/-Inf -> +/-448
        end else if (exp == 8'h00 && mant == 23'd0) begin
            code = {sign, 7'h00};                // +/-0, sign preserved
        end else begin
            if (exp != 8'h00) begin
                sig = {1'b1, mant};
                e2  = $signed({1'b0, exp}) - $signed({1'b0, scale});
            end else begin
                lz  = clz23(mant);
                sig = {1'b0, mant} << (lz + 1);
                e2  = -$signed(lz) - $signed({1'b0, scale});
            end

            if (e2 > 11'sd8) begin
                code = {sign, 7'h7E};
            end else if (e2 >= -11'sd6) begin
                kept   = sig[22:20];
                rbit   = sig[19];
                sticky = |sig[18:0];
                m3     = {1'b0, kept} +
                         ((rbit && (sticky || kept[0])) ? 4'd1 : 4'd0);
                e2n    = e2;
                if (m3 == 4'd8) begin
                    m3  = 4'd0;
                    e2n = e2 + 11'sd1;
                end
                if (e2n > 11'sd8 || (e2n == 11'sd8 && m3 > 4'd6)) begin
                    code = {sign, 7'h7E};        // 512 or 480 -> finite max
                end else begin
                    exp_field = e2n + 11'sd7;
                    code = {sign, exp_field[3:0], m3[2:0]};
                end
            end else if (e2 >= -11'sd10) begin
                shift  = 14 - e2;
                q      = sig >> shift;
                mask32 = (32'd1 << shift) - 32'd1;
                rem32  = {8'd0, sig} & mask32;
                half32 = 32'd1 << (shift - 1'b1);
                if (rem32 > half32 || (rem32 == half32 && q[0]))
                    q = q + 24'd1;
                code = {sign, 3'h0, q[3:0]};     // q==8 -> 0x08 (2^-6)
            end else begin
                code = {sign, 7'h00};            // below 2^-10 -> signed zero
            end
        end
    end

endmodule
