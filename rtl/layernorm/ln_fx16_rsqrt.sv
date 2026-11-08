`timescale 1ns/1ps
// Exact U16.F10 reciprocal square root for LN64-FX16-S11-G13-R10-v1.
// D/rem are formed once; a 24-iteration bitwise integer square root avoids
// floating-point arithmetic.  RNE includes the exact rational tie case.
module ln_fx16_rsqrt (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,
    input  wire [35:0] variance,
    input  wire        constant_row,
    output reg         busy,
    output reg         done,
    output reg  [15:0] reciprocal,
    output reg         range_error
);
    reg [46:0] dividend;
    reg [35:0] division_remainder;
    reg [46:0] remainder;
    reg [46:0] root;
    reg [46:0] bit_value;

    wire [46:0] variance_divisor = {11'd0, variance};
    wire [46:0] exact_dividend = (47'd1 << 46) / variance_divisor;
    // The remainder is strictly less than 36-bit variance, so upper bits are 0.
    /* verilator lint_off UNUSEDSIGNAL */
    wire [46:0] exact_modulo = (47'd1 << 46) % variance_divisor;
    /* verilator lint_on UNUSEDSIGNAL */
    wire [46:0] trial = root + bit_value;
    wire        take_trial = remainder >= trial;
    wire [46:0] next_remainder = take_trial ? remainder - trial : remainder;
    wire [46:0] next_root = take_trial ? ((root >> 1) + bit_value) : (root >> 1);
    wire [47:0] root_square = next_root * next_root;
    wire [47:0] square_remainder = {1'b0, dividend} - root_square;
    wire        round_up_gt = square_remainder > {1'b0, next_root};
    wire        tie_case = square_remainder == {1'b0, next_root};
    // 4*division_remainder compared with variance, with explicit 38-bit terms.
    wire [37:0] rem_times_four = {division_remainder, 2'b00};
    wire [37:0] variance_ext = {2'b00, variance};
    wire        round_up = round_up_gt ||
                           (tie_case && ((rem_times_four > variance_ext) ||
                           ((rem_times_four == variance_ext) && next_root[0])));
    wire [47:0] rounded_root = {1'b0, next_root} + {{47{1'b0}}, round_up};
    wire        rounded_range_error = rounded_root == 0 || rounded_root > 48'd65535;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            busy <= 1'b0;
            done <= 1'b0;
            reciprocal <= 16'd0;
            range_error <= 1'b0;
            dividend <= 47'd0;
            division_remainder <= 36'd0;
            remainder <= 47'd0;
            root <= 47'd0;
            bit_value <= 47'd0;
        end else begin
            done <= 1'b0;
            if (start && !busy) begin
                if (constant_row) begin
                    reciprocal <= 16'd0;
                    range_error <= 1'b0;
                    done <= 1'b1;
                end else if (variance < 36'd16385) begin
                    reciprocal <= 16'd0;
                    range_error <= 1'b1;
                    done <= 1'b1;
                end else begin
                    busy <= 1'b1;
                    range_error <= 1'b0;
                    dividend <= exact_dividend;
                    division_remainder <= exact_modulo[35:0];
                    remainder <= exact_dividend;
                    root <= 47'd0;
                    bit_value <= 47'd1 << 46;
                end
            end else if (busy) begin
                remainder <= next_remainder;
                root <= next_root;
                bit_value <= bit_value >> 2;
                if (bit_value == 47'd1) begin
                    busy <= 1'b0;
                    done <= 1'b1;
                    reciprocal <= rounded_range_error ? 16'd0 : rounded_root[15:0];
                    range_error <= rounded_range_error;
                end
            end
        end
    end

endmodule
