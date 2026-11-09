// Eight UQ1.15 normalizers: RNE(exp * reciprocal / 2^38).
module softmax_normalize8_pipe (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         in_valid,
    output wire         in_ready,
    input  wire [127:0] in_exp,
    input  wire [155:0] in_reciprocals,
    input  wire [7:0]   in_valid_mask,
    input  wire [4:0]   in_row_group,
    input  wire [5:0]   in_pair_index,
    input  wire         in_last,
    output reg          out_valid,
    input  wire         out_ready,
    output reg  [127:0] out_probabilities,
    output reg  [7:0]   out_valid_mask,
    output reg  [4:0]   out_row_group,
    output reg  [5:0]   out_pair_index,
    output reg          out_last,
    output reg  [7:0]   out_error_mask
);
    wire [127:0] probability_comb;
    wire [7:0] error_comb;
    genvar lane;
    generate
        for (lane = 0; lane < 8; lane = lane + 1) begin : g_norm
            wire [54:0] product = in_exp[lane*16 +: 16] * in_reciprocals[(lane/2)*39 +: 39];
            wire [16:0] truncated = product[54:38];
            wire [16:0] rounded = truncated +
                ((product[37] && ((|product[36:0]) || product[38])) ? 17'd1 : 17'd0);
            assign probability_comb[lane*16 +: 16] = in_valid_mask[lane] ? rounded[15:0] : 16'd0;
            // A small non-zero exp may legally round to zero in UQ1.15.
            // The frozen Golden emits zero probability for this underflow;
            // only a result above the representable probability range errors.
            assign error_comb[lane] = in_valid_mask[lane] && (rounded > 17'd32768);
        end
    endgenerate
    assign in_ready = !out_valid || out_ready;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            out_valid <= 1'b0;
            out_probabilities <= 128'd0;
            out_valid_mask <= 8'd0;
            out_row_group <= 5'd0;
            out_pair_index <= 6'd0;
            out_last <= 1'b0;
            out_error_mask <= 8'd0;
        end else if (in_ready) begin
            out_valid <= in_valid;
            if (in_valid) begin
                out_probabilities <= probability_comb;
                out_valid_mask <= in_valid_mask;
                out_row_group <= in_row_group;
                out_pair_index <= in_pair_index;
                out_last <= in_last;
                out_error_mask <= error_comb;
            end
        end
    end
endmodule
