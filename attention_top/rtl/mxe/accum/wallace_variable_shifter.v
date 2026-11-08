/*
输入每个block的acc_sum_exp和sum_in、carry_in(value = (sum_in + carry_in) * 2^acc_sum_exp)
输出对齐后的sum_out和carry_out，以及是否发生溢出或下溢
一级流水输出
*/

module wallace_variable_shifter #(
    parameter IN_W       = 23,
    parameter OUT_W      = 64,
    parameter signed [10:0] COMMON_EXP = -11'sd32
) (
    input  wire             clk,
    input  wire             rst_n,

    input  wire [IN_W-1:0]  sum_in,
    input  wire [IN_W-1:0]  carry_in,
    input  wire signed [10:0] acc_sum_exp,

    output reg  [OUT_W-1:0] sum_out,
    output reg  [OUT_W-1:0] carry_out,
    output reg              overflow_out,
    output reg              underflow_out
);

localparam EXT_W = OUT_W + 1;

wire        [IN_W:0]     block_value_unsigned_ext;
wire signed [IN_W-1:0]  block_value;
wire signed [OUT_W-1:0] block_value_ext;
wire signed [11:0]      acc_exp_ext;
wire signed [11:0]      common_exp_ext;
wire signed [11:0]      exp_diff;
wire                    do_left_shift;
wire [11:0]             left_shift;
wire [11:0]             right_shift;
wire                    left_overflow;

wire signed [EXT_W-1:0] cpa_value;

reg  [EXT_W-1:0]        abs_value;
reg  [EXT_W-1:0]        abs_shifted;
reg  [EXT_W-1:0]        right_mask;
reg  signed [EXT_W-1:0] right_shifted_value;
reg  [OUT_W-1:0]        right_sum;
reg                     right_underflow;

// CSA rows only define their value modulo 2^IN_W. Collapse that modulo sum
// before sign extension so equivalent row encodings map to one signed value.
assign block_value_unsigned_ext = {1'b0, sum_in} + {1'b0, carry_in};
assign block_value = block_value_unsigned_ext[IN_W-1:0];
assign block_value_ext = {{(OUT_W-IN_W){block_value[IN_W-1]}}, block_value};
// 计算指数差，确定是左移还是右移，以及移位量
assign acc_exp_ext    = {acc_sum_exp[10], acc_sum_exp};
assign common_exp_ext = {COMMON_EXP[10], COMMON_EXP};
assign exp_diff       = acc_exp_ext - common_exp_ext;
// 如果exp_diff为正，说明需要左移；如果为负，说明需要右移
assign do_left_shift  = ~exp_diff[11];
assign left_shift     = exp_diff[11] ? 12'd0 : exp_diff[11:0];
assign right_shift    = exp_diff[11] ? (common_exp_ext - acc_exp_ext) : 12'd0;
assign left_overflow  = left_shift > (OUT_W - IN_W);
// 执行移位操作
assign cpa_value = {{(EXT_W-IN_W){block_value[IN_W-1]}}, block_value};

always @(*) begin
    abs_value           = cpa_value[EXT_W-1] ? (~cpa_value + {{OUT_W{1'b0}}, 1'b1}) : cpa_value;
    abs_shifted         = {EXT_W{1'b0}};
    right_mask          = {EXT_W{1'b0}};
    right_shifted_value = {EXT_W{1'b0}};
    right_sum           = {OUT_W{1'b0}};
    right_underflow     = 1'b0;

    if (right_shift == 12'd0) begin
        abs_shifted = abs_value;
    end else if (right_shift >= EXT_W) begin
        abs_shifted[0] = |abs_value;
        right_underflow = |abs_value;
    end else begin
        // 舍弃的位是否有1，如果有则下溢
        right_mask = ~({EXT_W{1'b1}} << right_shift);
        abs_shifted = (abs_value >> right_shift) | {{OUT_W{1'b0}}, |(abs_value & right_mask)};
        right_underflow = |(abs_value & right_mask);
    end

    right_shifted_value = cpa_value[EXT_W-1] ? -$signed(abs_shifted) : $signed(abs_shifted);
    right_sum = right_shifted_value[OUT_W-1:0];
end

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        sum_out       <= {OUT_W{1'b0}};
        carry_out     <= {OUT_W{1'b0}};
        overflow_out  <= 1'b0;
        underflow_out <= 1'b0;
    end else begin
        overflow_out  <= 1'b0;
        underflow_out <= 1'b0;

        if (do_left_shift) begin
            // 左移时需要检查是否溢出
            overflow_out <= left_overflow;

            if (left_overflow) begin
                sum_out   <= {OUT_W{1'b0}};
                carry_out <= {OUT_W{1'b0}};
            end else begin
                sum_out   <= block_value_ext <<< left_shift;
                carry_out <= {OUT_W{1'b0}};
            end
        end else begin
            carry_out <= {OUT_W{1'b0}};
            sum_out   <= right_sum;
            underflow_out <= right_underflow;
        end
    end
end

endmodule
