`timescale 1ns/1ps
// LN64-Q88-RSQRT-NORM2-LUT-Q17-RNE-v1, A6/F12, three-stage II=1 pipeline.
module ln_q88_rsqrt_lut (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,
    input  wire [43:0] variance,
    input  wire        constant_row,
    output reg         done,
    output reg  [17:0] reciprocal,
    output reg         range_error
);
    // The ROM is a synthesizable case table shared by simulation and DC.

    reg [5:0] leading_one;
    reg [43:0] normalized;
    reg signed [7:0] exponent;
    reg signed [7:0] even_exponent;
    reg parity;
    integer bit_index;
    always @* begin
        leading_one = 0;
        for (bit_index = 0; bit_index < 44; bit_index = bit_index + 1)
            if (variance[bit_index])
                leading_one = bit_index[5:0];
        normalized = variance << (6'd43 - leading_one);
        exponent = $signed({2'b00, leading_one}) - 8'sd28;
        parity = exponent[0];
        even_exponent = exponent - $signed({7'd0, parity});
    end

    reg valid_s0, valid_s1;
    reg constant_s0, constant_s1;
    reg zero_s0, zero_s1;
    reg [5:0] index_s0;
    reg [11:0] fraction_s0, fraction_s1;
    reg parity_s0;
    reg signed [7:0] shift_s0, shift_s1;
    reg [17:0] y0_s1, y1_s1;
    wire [17:0] rom_y0, rom_y1;
    ln_q88_rsqrt_lut_rom rom (
        .parity(parity_s0),
        .addr0({1'b0, index_s0}),
        .addr1({1'b0, index_s0} + 7'd1),
        .data0(rom_y0), .data1(rom_y1)
    );

    wire signed [18:0] node_delta = $signed({1'b0, y1_s1}) - $signed({1'b0, y0_s1});
    wire signed [12:0] fraction_ext = {1'b0, fraction_s1};
    wire signed [31:0] interpolation_product = node_delta * fraction_ext;
    wire [31:0] product_magnitude = interpolation_product[31]
                                  ? (~interpolation_product + 1'b1)
                                  : interpolation_product;
    wire [31:0] product_quotient = product_magnitude >> 12;
    wire [11:0] product_remainder = product_magnitude[11:0];
    wire product_round_up = (product_remainder > 12'd2048) ||
                            ((product_remainder == 12'd2048) && product_quotient[0]);
    wire [31:0] rounded_product_magnitude = product_quotient + product_round_up;
    wire signed [31:0] signed_rounded_product = interpolation_product[31]
                                             ? -$signed(rounded_product_magnitude)
                                             : $signed(rounded_product_magnitude);
    wire signed [31:0] y0_ext = {14'd0, y0_s1};
    wire signed [31:0] interpolated = y0_ext + signed_rounded_product;

    reg [63:0] final_quotient;
    reg [63:0] final_remainder;
    reg [63:0] final_rounded;
    reg [63:0] shift_mask;
    reg final_round_up;
    always @* begin
        final_quotient = 0;
        final_remainder = 0;
        final_rounded = 0;
        shift_mask = 0;
        final_round_up = 0;
        if (shift_s1 < 0) begin
            final_rounded = {32'd0, interpolated} << (-shift_s1);
        end else if (shift_s1 == 0) begin
            final_rounded = {32'd0, interpolated};
        end else begin
            final_quotient = {32'd0, interpolated} >> shift_s1;
            shift_mask = (64'd1 << shift_s1) - 1'b1;
            final_remainder = {32'd0, interpolated} & shift_mask;
            final_round_up = (final_remainder > (64'd1 << (shift_s1-1))) ||
                             ((final_remainder == (64'd1 << (shift_s1-1))) && final_quotient[0]);
            final_rounded = final_quotient + final_round_up;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            valid_s0 <= 0;
            valid_s1 <= 0;
            constant_s0 <= 0;
            constant_s1 <= 0;
            zero_s0 <= 0;
            zero_s1 <= 0;
            index_s0 <= 0;
            fraction_s0 <= 0;
            fraction_s1 <= 0;
            parity_s0 <= 0;
            shift_s0 <= 0;
            shift_s1 <= 0;
            y0_s1 <= 0;
            y1_s1 <= 0;
            done <= 0;
            reciprocal <= 0;
            range_error <= 0;
        end else begin
            valid_s0 <= start;
            constant_s0 <= constant_row;
            zero_s0 <= (variance == 0);
            index_s0 <= normalized[42:37];
            fraction_s0 <= normalized[36:25];
            parity_s0 <= parity;
            shift_s0 <= 8'sd6 + (even_exponent >>> 1);

            valid_s1 <= valid_s0;
            constant_s1 <= constant_s0;
            zero_s1 <= zero_s0;
            fraction_s1 <= fraction_s0;
            shift_s1 <= shift_s0;
            y0_s1 <= rom_y0;
            y1_s1 <= rom_y1;

            done <= valid_s1;
            if (constant_s1) begin
                reciprocal <= 0;
                range_error <= 0;
            end else if (zero_s1 || interpolated <= 0 ||
                         final_rounded == 0 || final_rounded > 64'd262143) begin
                reciprocal <= 0;
                range_error <= 1;
            end else begin
                reciprocal <= final_rounded[17:0];
                range_error <= 0;
            end
        end
    end
endmodule
