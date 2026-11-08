// Eight parallel SQ8.8 exp lanes, one registered pair per cycle.
module softmax_exp8_pipe (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         s_valid,
    output wire         s_ready,
    input  wire [127:0] s_data,
    input  wire [7:0]   s_valid_mask,
    input  wire [4:0]   s_row_group,
    input  wire [5:0]   s_pair_index,
    input  wire         s_last,
    input  wire [63:0]  s_row_max,
    output reg          exp_valid,
    input  wire         exp_ready,
    output reg  [127:0] exp_data,
    output reg  [7:0]   exp_valid_mask,
    output reg  [4:0]   exp_row_group,
    output reg  [5:0]   exp_pair_index,
    output reg          exp_last,
    output reg  [7:0]   exp_error_mask
);
    `include "softmax_exp_uq15_lut.svh"
    wire [127:0] exp_comb;
    wire [7:0] error_comb;
    genvar lane;
    generate
        for (lane = 0; lane < 8; lane = lane + 1) begin : g_exp
            wire signed [16:0] difference =
                $signed({s_data[lane*16+15], s_data[lane*16 +: 16]}) -
                $signed({s_row_max[(lane/2)*16+15], s_row_max[(lane/2)*16 +: 16]});
            reg [11:0] magnitude;
            reg [7:0] index;
            reg [3:0] fraction;
            reg [15:0] table_current, table_next, delta;
            reg [19:0] product;
            reg [15:0] rounded;
            reg [15:0] value;
            reg error;
            always @* begin
                magnitude = ~difference[11:0] + 12'd1;
                index = magnitude[11:4];
                fraction = magnitude[3:0];
                table_current = softmax_exp_uq15_lut({1'b0, index});
                table_next = softmax_exp_uq15_lut({1'b0, index} + 9'd1);
                delta = table_current - table_next;
                product = delta * fraction;
                rounded = product[19:4] +
                    ((product[3] && ((|product[2:0]) || product[4])) ? 16'd1 : 16'd0);
                value = 16'd0;
                error = 1'b0;
                if (s_valid_mask[lane]) begin
                    if (difference > 0) begin
                        error = 1'b1;
                    end else if (difference > -17'sd4096) begin
                        value = table_current - rounded[15:0];
                    end
                end
            end
            assign exp_comb[lane*16 +: 16] = value;
            assign error_comb[lane] = error;
        end
    endgenerate

    assign s_ready = !exp_valid || exp_ready;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            exp_valid <= 1'b0;
            exp_data <= 128'd0;
            exp_valid_mask <= 8'd0;
            exp_row_group <= 5'd0;
            exp_pair_index <= 6'd0;
            exp_last <= 1'b0;
            exp_error_mask <= 8'd0;
        end else begin
            if (s_ready) begin
                exp_valid <= s_valid;
                if (s_valid) begin
                    exp_data <= exp_comb;
                    exp_valid_mask <= s_valid_mask;
                    exp_row_group <= s_row_group;
                    exp_pair_index <= s_pair_index;
                    exp_last <= s_last;
                    exp_error_mask <= error_comb;
                end
            end
        end
    end
endmodule
