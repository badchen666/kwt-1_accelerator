`timescale 1ns/1ps
// Eight-lane, II=1 bias + residual epilogue.
// Contract: RNE_FP32(RNE_FP32(Y + bias) + residual) -> signed S16.F11 RNE.
// Errors per lane: 0=OK, 1=non-finite FP32 operand, 2=FP32 overflow,
// 3=S16.F11 range overflow.  A global output stall freezes every stage.
module encoder_bias_residual8 #(
    parameter CHECK_FX16 = 1
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         s_valid,
    output wire         s_ready,
    input  wire [255:0] s_y,
    input  wire [255:0] s_bias,
    input  wire [255:0] s_residual,
    input  wire [7:0]   s_lane_valid,
    input  wire [31:0]  s_tag,
    input  wire         s_last,
    output wire         m_valid,
    input  wire         m_ready,
    output wire [255:0] m_bias_sum,
    output wire [255:0] m_fp32,
    output wire [127:0] m_fx16,
    output wire [15:0]  m_error,
    output wire [7:0]   m_lane_valid,
    output wire [31:0]  m_tag,
    output wire         m_last
);
    function automatic [26:0] jam27(input [26:0] value, input [8:0] shift);
        reg [26:0] mask;
        begin
            if (shift == 0) jam27 = value;
            else if (shift >= 27) jam27 = {26'd0, |value};
            else begin
                mask = (27'd1 << shift) - 1'b1;
                jam27 = (value >> shift) | {26'd0, |(value & mask)};
            end
        end
    endfunction

    function automatic [4:0] normalize_left(input [27:0] value, input [8:0] exponent);
        integer bit_index;
        integer msb;
        integer amount;
        begin
            msb = 0;
            for (bit_index = 0; bit_index < 27; bit_index = bit_index + 1)
                if (value[bit_index]) msb = bit_index;
            amount = 26 - msb;
            if (amount > exponent - 1) amount = exponent - 1;
            normalize_left = amount[4:0];
        end
    endfunction

    // Return {error[1:0], data[31:0]}.  This is the combinational arithmetic
    // of FADD-F32-RNE-GRS3-v0, including subnormals and canonical +0.
    function automatic [33:0] fadd32(input [31:0] a, input [31:0] b);
        reg swap;
        reg [31:0] large_operand, small_operand;
        reg [7:0] large_exponent, small_exponent;
        reg [8:0] difference, exponent, carry_exponent, final_exponent;
        reg [26:0] large_significand, small_significand, aligned;
        reg [27:0] total, carried, normalized;
        reg [4:0] left_shift;
        reg sign, same_sign, invalid, round_up;
        reg [24:0] rounded;
        reg [23:0] final_significand;
        reg [7:0] encoded_exponent;
        reg [1:0] error;
        reg [31:0] data;
        begin
            swap = a[30:0] < b[30:0];
            large_operand = swap ? b : a;
            small_operand = swap ? a : b;
            large_exponent = large_operand[30:23] == 0 ? 8'd1 : large_operand[30:23];
            small_exponent = small_operand[30:23] == 0 ? 8'd1 : small_operand[30:23];
            difference = {1'b0, large_exponent} - {1'b0, small_exponent};
            large_significand = {large_operand[30:23] != 0, large_operand[22:0], 3'b000};
            small_significand = {small_operand[30:23] != 0, small_operand[22:0], 3'b000};
            aligned = jam27(small_significand, difference);
            sign = large_operand[31];
            same_sign = large_operand[31] == small_operand[31];
            invalid = a[30:23] == 255 || b[30:23] == 255;
            total = same_sign ? {1'b0, large_significand} + {1'b0, aligned}
                              : {1'b0, large_significand} - {1'b0, aligned};
            exponent = {1'b0, large_exponent};
            carried = total[27] ? (total >> 1) | {27'd0, total[0]} : total;
            carry_exponent = exponent + total[27];
            left_shift = normalize_left(carried, carry_exponent);
            normalized = carried << left_shift;
            exponent = carry_exponent - left_shift;
            round_up = normalized[2:0] > 4 || (normalized[2:0] == 4 && normalized[3]);
            rounded = normalized[27:3] + round_up;
            final_significand = rounded[24] ? rounded[24:1] : rounded[23:0];
            final_exponent = exponent + rounded[24];
            encoded_exponent = final_exponent == 1 && !final_significand[23]
                             ? 8'd0 : final_exponent[7:0];
            error = invalid ? 2'd1 : final_exponent >= 255 ? 2'd2 : 2'd0;
            data = invalid || final_exponent >= 255 || final_significand == 0
                 ? 32'd0 : {sign, encoded_exponent, final_significand[22:0]};
            fadd32 = {error, data};
        end
    endfunction

    // Return {range_error, S16.F11 bits}; conversion uses magnitude RNE.
    function automatic [16:0] fp32_to_fx16(input [31:0] value);
        reg [7:0] encoded_exponent, effective_exponent;
        reg [23:0] significand;
        reg [63:0] magnitude, quotient, remainder, halfway;
        integer shift;
        reg range_error;
        reg [15:0] code;
        begin
            encoded_exponent = value[30:23];
            effective_exponent = encoded_exponent == 0 ? 8'd1 : encoded_exponent;
            significand = {encoded_exponent != 0, value[22:0]};
            magnitude = {40'd0, significand};
            shift = effective_exponent - 139;
            quotient = 0;
            if (shift >= 0) begin
                if (shift < 40) quotient = magnitude << shift;
                else quotient = {64{1'b1}};
            end else if (-shift < 63) begin
                quotient = magnitude >> (-shift);
                remainder = magnitude & ((64'd1 << (-shift)) - 1'b1);
                halfway = 64'd1 << (-shift - 1);
                if (remainder > halfway || (remainder == halfway && quotient[0]))
                    quotient = quotient + 1'b1;
            end
            range_error = encoded_exponent == 255 || quotient > 32768 ||
                          (quotient == 32768 && !value[31]);
            if (range_error || quotient == 0) code = 16'd0;
            else code = value[31] ? (~quotient[15:0] + 1'b1) : quotient[15:0];
            fp32_to_fx16 = {range_error, code};
        end
    endfunction

    reg [7:0] valid;
    reg [255:0] y [0:7];
    reg [255:0] bias_sum [0:7];
    reg [255:0] residual [0:7];
    reg [15:0] error [0:7];
    reg [7:0] lane_valid [0:7];
    reg [31:0] tag [0:7];
    reg last [0:7];
    reg output_valid;
    reg [255:0] output_bias_sum, output_fp32;
    reg [127:0] output_fx16;
    reg [15:0] output_error;
    reg [7:0] output_lane_valid;
    reg [31:0] output_tag;
    reg output_last;

    wire advance = !output_valid || m_ready;
    assign s_ready = advance;
    assign m_valid = output_valid;
    assign m_bias_sum = output_bias_sum;
    assign m_fp32 = output_fp32;
    assign m_fx16 = output_fx16;
    assign m_error = output_error;
    assign m_lane_valid = output_lane_valid;
    assign m_tag = output_tag;
    assign m_last = output_last;

    integer stage;
    integer lane;
    reg [33:0] add_result;
    reg [16:0] fx_result;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            valid <= 0;
            output_valid <= 0;
            output_bias_sum <= 0;
            output_fp32 <= 0;
            output_fx16 <= 0;
            output_error <= 0;
            output_lane_valid <= 0;
            output_tag <= 0;
            output_last <= 0;
            for (stage = 0; stage < 8; stage = stage + 1) begin
                y[stage] <= 0;
                bias_sum[stage] <= 0;
                residual[stage] <= 0;
                error[stage] <= 0;
                lane_valid[stage] <= 0;
                tag[stage] <= 0;
                last[stage] <= 0;
            end
        end else if (advance) begin
            output_valid <= valid[7];
            output_bias_sum <= bias_sum[7];
            output_fp32 <= y[7];
            output_lane_valid <= lane_valid[7];
            output_tag <= tag[7];
            output_last <= last[7];
            for (lane = 0; lane < 8; lane = lane + 1) begin
                fx_result = fp32_to_fx16(y[7][lane*32 +: 32]);
                output_fx16[lane*16 +: 16] <=
                    (error[7][lane*2 +: 2] != 0 || fx_result[16]) ? 16'd0 : fx_result[15:0];
                output_error[lane*2 +: 2] <= !lane_valid[7][lane] ? 2'd0 :
                    error[7][lane*2 +: 2] != 0 ? error[7][lane*2 +: 2] :
                    (CHECK_FX16 && fx_result[16]) ? 2'd3 : 2'd0;
                if (error[7][lane*2 +: 2] != 0 || (CHECK_FX16 && fx_result[16]))
                    output_fp32[lane*32 +: 32] <= 32'd0;
            end

            valid[0] <= s_valid;
            residual[0] <= s_residual;
            lane_valid[0] <= s_lane_valid;
            tag[0] <= s_tag;
            last[0] <= s_last;
            for (lane = 0; lane < 8; lane = lane + 1) begin
                add_result = fadd32(s_y[lane*32 +: 32], s_bias[lane*32 +: 32]);
                y[0][lane*32 +: 32] <= add_result[31:0];
                bias_sum[0][lane*32 +: 32] <= add_result[31:0];
                error[0][lane*2 +: 2] <= add_result[33:32];
            end
            for (stage = 1; stage < 4; stage = stage + 1) begin
                valid[stage] <= valid[stage-1];
                y[stage] <= y[stage-1];
                bias_sum[stage] <= bias_sum[stage-1];
                residual[stage] <= residual[stage-1];
                error[stage] <= error[stage-1];
                lane_valid[stage] <= lane_valid[stage-1];
                tag[stage] <= tag[stage-1];
                last[stage] <= last[stage-1];
            end
            valid[4] <= valid[3];
            bias_sum[4] <= bias_sum[3];
            lane_valid[4] <= lane_valid[3];
            tag[4] <= tag[3];
            last[4] <= last[3];
            for (lane = 0; lane < 8; lane = lane + 1) begin
                add_result = fadd32(y[3][lane*32 +: 32], residual[3][lane*32 +: 32]);
                y[4][lane*32 +: 32] <= add_result[31:0];
                residual[4][lane*32 +: 32] <= 0;
                error[4][lane*2 +: 2] <= error[3][lane*2 +: 2] != 0
                                       ? error[3][lane*2 +: 2] : add_result[33:32];
            end
            for (stage = 5; stage < 8; stage = stage + 1) begin
                valid[stage] <= valid[stage-1];
                y[stage] <= y[stage-1];
                bias_sum[stage] <= bias_sum[stage-1];
                residual[stage] <= residual[stage-1];
                error[stage] <= error[stage-1];
                lane_valid[stage] <= lane_valid[stage-1];
                tag[stage] <= tag[stage-1];
                last[stage] <= last[stage-1];
            end
        end
    end
endmodule
