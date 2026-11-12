module align_mant8_lane (
    input  [7:0]  mant,
    input  [4:0]  shamt,
    output reg [15:0] result
);
    always @* begin
        case (shamt)
            5'd0:  result = {mant, 8'b0};
            5'd1:  result = {1'b0, mant, 7'b0};
            5'd2:  result = {2'b0, mant, 6'b0};
            5'd3:  result = {3'b0, mant, 5'b0};
            5'd4:  result = {4'b0, mant, 4'b0};
            5'd5:  result = {5'b0, mant, 3'b0};
            5'd6:  result = {6'b0, mant, 2'b0};
            5'd7:  result = {7'b0, mant, 1'b0};
            5'd8:  result = {8'b0, mant};
            5'd9:  result = {9'b0, mant[7:1]} | {15'b0, mant[0]};
            5'd10: result = {10'b0, mant[7:2]} | {15'b0, |mant[1:0]};
            5'd11: result = {11'b0, mant[7:3]} | {15'b0, |mant[2:0]};
            5'd12: result = {12'b0, mant[7:4]} | {15'b0, |mant[3:0]};
            5'd13: result = {13'b0, mant[7:5]} | {15'b0, |mant[4:0]};
            5'd14: result = {14'b0, mant[7:6]} | {15'b0, |mant[5:0]};
            5'd15: result = {15'b0, mant[7]} | {15'b0, |mant[6:0]};
            default: result = {15'b0, |mant};
        endcase
    end
endmodule

// Canonical one-lane, 32-element MXFP8 block dot-product core.
// Scope ends at the carry-save block partial sum. It intentionally excludes
// common-exponent stream accumulation, LZA, and FP32 finalization.
module mxfp8_block_dot_core (
    input  wire                    clk,
    input  wire                    rst_n,
    input  wire                    valid_in,
    input  wire                    last_in,
    input  wire [32*8-1:0]         data_in_a,
    input  wire [7:0]              shared_scale_a,
    input  wire [32*8-1:0]         data_in_b,
    input  wire [7:0]              shared_scale_b,
    output wire [22:0]             block_sum_out,
    output wire [22:0]             block_carry_out,
    output wire signed [10:0]      block_exp_out,
    output wire                    block_is_nan,
    output wire                    block_is_overflow,
    output wire                    block_valid_out,
    output wire                    block_last_out
);

wire [7:0] data_a_fp8 [31:0];
wire [7:0] data_b_fp8 [31:0];

wire [31:0] sign_calc_a;
wire [31:0] sign_calc_b;
wire [31:0] is_nan_a;
wire [31:0] is_nan_b;
wire [31:0] is_zero_a;
wire [31:0] is_zero_b;
wire [3:0] exp_calc_a [31:0];
wire [3:0] exp_calc_b [31:0];
wire [3:0] mant_calc_a [31:0];
wire [3:0] mant_calc_b [31:0];

wire [31:0] sign_prod;
wire [31:0] is_nan_prod;
wire [31:0] is_zero_prod;
wire [4:0] exp_prod [31:0];
wire [7:0] mant_prod [31:0];
wire block_has_nan;

wire [159:0] exp_prod_flat;
wire [4:0] max_exp;
wire [4:0] shift_amount [31:0];
wire [15:0] aligned_mant [31:0];
wire [16:0] mant_pos_val [31:0];
wire [16:0] mant_tree_val [31:0];
wire [32*17-1:0] mant_tree_val_flat;
reg  [32*17-1:0] mant_tree_val_flat_reg;

reg [31:0] sign_prod_reg;
reg [4:0] exp_prod_reg [31:0];
reg [7:0] mant_prod_reg [31:0];
reg [7:0] shared_scale_a_reg;
reg [7:0] shared_scale_b_reg;

// max_exp + scale_a + scale_b - 282 is in [-282, 259], so the
// pipeline state is exactly signed 10-bit. The 11-bit interface is an
// explicit sign extension, avoiding a redundant formal state bit.
wire signed [10:0] block_exp_comb;
reg signed [9:0] block_exp_d0;
reg signed [9:0] block_exp_d1;
reg signed [9:0] block_exp_d2;
reg signed [9:0] block_exp_d3;

reg [4:0] valid_pipe;
reg [4:0] last_pipe;
reg [4:0] nan_pipe;

wire [5:0] neg_count;
reg  [5:0] neg_count_d0;
reg  [5:0] neg_count_d1;
reg  [5:0] neg_count_d2;
reg  [5:0] neg_count_d3;
wire [22:0] wallace_sum_raw;
wire [22:0] wallace_carry_raw;
wire [22:0] correction_row;

function [5:0] popcount32;
    input [31:0] value;
    integer p;
    reg [5:0] count;
begin
    count = 6'd0;
    for (p = 0; p < 32; p = p + 1)
        count = count + {5'd0, value[p]};
    popcount32 = count;
end
endfunction

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        valid_pipe <= 5'b0;
        last_pipe <= 5'b0;
        nan_pipe <= 5'b0;
    end else begin
        valid_pipe <= {valid_pipe[3:0], valid_in};
        last_pipe <= {last_pipe[3:0], last_in};
        nan_pipe <= {nan_pipe[3:0], block_has_nan};
    end
end

genvar i;
generate
    for (i = 0; i < 32; i = i + 1) begin : unpack
        assign data_a_fp8[i] = valid_in ? data_in_a[i*8 +: 8] : 8'b0;
        assign data_b_fp8[i] = valid_in ? data_in_b[i*8 +: 8] : 8'b0;
    end
endgenerate

generate
    for (i = 0; i < 32; i = i + 1) begin : decode
        mxfp8_decode decode_inst_a (
            .mxfp8_in(data_a_fp8[i]),
            .sign_calc(sign_calc_a[i]),
            .exp_calc(exp_calc_a[i]),
            .mant_calc(mant_calc_a[i]),
            .is_nan(is_nan_a[i]),
            .is_zero(is_zero_a[i]),
            .is_inf()
        );
        mxfp8_decode decode_inst_b (
            .mxfp8_in(data_b_fp8[i]),
            .sign_calc(sign_calc_b[i]),
            .exp_calc(exp_calc_b[i]),
            .mant_calc(mant_calc_b[i]),
            .is_nan(is_nan_b[i]),
            .is_zero(is_zero_b[i]),
            .is_inf()
        );
        mxfp8_mul mul_inst (
            .sign_a(sign_calc_a[i]),
            .exp_a(exp_calc_a[i]),
            .mant_a(mant_calc_a[i]),
            .is_nan_a(is_nan_a[i]),
            .is_zero_a(is_zero_a[i]),
            .sign_b(sign_calc_b[i]),
            .exp_b(exp_calc_b[i]),
            .mant_b(mant_calc_b[i]),
            .is_nan_b(is_nan_b[i]),
            .is_zero_b(is_zero_b[i]),
            .sign_out(sign_prod[i]),
            .exp_out(exp_prod[i]),
            .mant_out(mant_prod[i]),
            .is_nan_out(is_nan_prod[i]),
            .is_zero_out(is_zero_prod[i])
        );
    end
endgenerate

// E8M0 reserves 8'hff for NaN. Keep scale special-case handling on the
// existing sideband so it does not enter the exponent/alignment datapath.
assign block_has_nan = |is_nan_prod
                     | (shared_scale_a == 8'hff)
                     | (shared_scale_b == 8'hff);

wire product_clk;
encoder_module_clk_gate #(.HOLD_CYCLES(0)) u_product_clk_gate (
    .clk(clk),.rst_n(rst_n),.test_en(1'b0),.wake(valid_in),
    .gclk(product_clk),.clock_enabled());
wire align0_clk;
encoder_module_clk_gate #(.HOLD_CYCLES(0)) u_align0_clk_gate (
    .clk(clk),.rst_n(rst_n),.test_en(1'b0),.wake(valid_pipe[0]),
    .gclk(align0_clk),.clock_enabled());
wire align1_clk;
encoder_module_clk_gate #(.HOLD_CYCLES(0)) u_align1_clk_gate (
    .clk(clk),.rst_n(rst_n),.test_en(1'b0),.wake(valid_pipe[1]),
    .gclk(align1_clk),.clock_enabled());
wire align2_clk;
encoder_module_clk_gate #(.HOLD_CYCLES(0)) u_align2_clk_gate (
    .clk(clk),.rst_n(rst_n),.test_en(1'b0),.wake(valid_pipe[2]),
    .gclk(align2_clk),.clock_enabled());
wire align3_clk;
encoder_module_clk_gate #(.HOLD_CYCLES(0)) u_align3_clk_gate (
    .clk(clk),.rst_n(rst_n),.test_en(1'b0),.wake(valid_pipe[3]),
    .gclk(align3_clk),.clock_enabled());
integer k;
// Data state is intentionally not reset. valid_pipe remains reset and is the
// sole observability contract, so every data stage has been overwritten before
// block_valid_out can assert. This lets synthesis use non-resettable flops and
// removes these bits from the high-fanout asynchronous reset network.
always @(posedge product_clk) begin
    if (valid_in) begin
        sign_prod_reg <= sign_prod;
        shared_scale_a_reg <= shared_scale_a;
        shared_scale_b_reg <= shared_scale_b;
        for (k = 0; k < 32; k = k + 1) begin
            exp_prod_reg[k] <= (is_zero_prod[k] || is_nan_prod[k]) ? 5'b0 : exp_prod[k];
            mant_prod_reg[k] <= (is_zero_prod[k] || is_nan_prod[k]) ? 8'b0 : mant_prod[k];
        end
    end
end

genvar j;
generate
    for (j = 0; j < 32; j = j + 1) begin : flatten_exp
        assign exp_prod_flat[j*5 +: 5] = exp_prod_reg[j];
    end
endgenerate

max32_exp max_exp_inst (
    .exp_in(exp_prod_flat),
    .max_exp_out(max_exp)
);

genvar lane;
generate
    for (lane = 0; lane < 32; lane = lane + 1) begin : align_mant
        assign shift_amount[lane] = max_exp - exp_prod_reg[lane];
        align_mant8_lane align_inst_lane (
            .mant(mant_prod_reg[lane]), .shamt(shift_amount[lane]), .result(aligned_mant[lane]));
        assign mant_pos_val[lane] = {1'b0, aligned_mant[lane]};
        // Negative lanes omit the per-lane +1; a shared correction row restores it.
        assign mant_tree_val[lane] =
            sign_prod_reg[lane] ? ~mant_pos_val[lane] : mant_pos_val[lane];
        assign mant_tree_val_flat[lane*17 +: 17] = mant_tree_val[lane];
    end
endgenerate

assign block_exp_comb = {5'b0, max_exp}
                      + {2'b0, shared_scale_a_reg}
                      + {2'b0, shared_scale_b_reg}
                      - 11'sd282;

always @(posedge align0_clk) begin
    if (valid_pipe[0]) begin
        mant_tree_val_flat_reg <= mant_tree_val_flat;
        block_exp_d0 <= block_exp_comb[9:0];
        neg_count_d0 <= neg_count;
    end
end
always @(posedge align1_clk) begin
    if (valid_pipe[1]) begin
        block_exp_d1 <= block_exp_d0;
        neg_count_d1 <= neg_count_d0;
    end
end
always @(posedge align2_clk) begin
    if (valid_pipe[2]) begin
        block_exp_d2 <= block_exp_d1;
        neg_count_d2 <= neg_count_d1;
    end
end
always @(posedge align3_clk) begin
    if (valid_pipe[3]) begin
        block_exp_d3 <= block_exp_d2;
        neg_count_d3 <= neg_count_d2;
    end
end

wallace_adder_tree wallace_tree (
    .clk(clk),
    .stage0_en(valid_pipe[1]),
    .stage1_en(valid_pipe[2]),
    .stage2_en(valid_pipe[3]),
    .data_in(mant_tree_val_flat_reg),
    .sum_out(wallace_sum_raw),
    .carry_out(wallace_carry_raw)
);

assign neg_count = popcount32(sign_prod_reg);
assign correction_row = {17'b0, neg_count_d3};

csa3_2_bus #(.WIDTH(23)) u_sign_correction (
    .a(wallace_sum_raw),
    .b(wallace_carry_raw),
    .c(correction_row),
    .sum(block_sum_out),
    .carry(block_carry_out)
);

assign block_exp_out = {block_exp_d3[9], block_exp_d3};
assign block_is_nan = nan_pipe[4];
assign block_is_overflow = 1'b0;
assign block_valid_out = valid_pipe[4];
assign block_last_out = last_pipe[4];

endmodule
