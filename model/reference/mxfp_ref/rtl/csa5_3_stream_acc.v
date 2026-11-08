/*
输入shifter输出的sum/carry，并在valid有效期间累加。
last与valid同时有效时，当前输入会被计入累加结果，并在本周期输出结果。
输出结果仍为carry-save格式：sum_out + carry_out。
WIDTH必须覆盖shifter输出以及一组数据的最大累加范围。
*/

module csa5_3_stream_acc #(
    parameter WIDTH = 64,
    parameter OVF_GUARD = 2
) (
    input  wire             clk,
    input  wire             rst_n,
    input  wire             valid_in,
    input  wire             last_in,

    input  wire [WIDTH-1:0] sum_in,
    input  wire [WIDTH-1:0] carry_in,

    output reg              valid_out,
    output reg  [WIDTH-1:0] sum_out,
    output reg  [WIDTH-1:0] carry_out,
    output reg              overflow_out
);

localparam ACC_W = WIDTH + OVF_GUARD;

reg [ACC_W-1:0] acc_sum;
reg [ACC_W-1:0] acc_carry0;
reg [ACC_W-1:0] acc_carry1;
reg             overflow_sticky;

wire [ACC_W-1:0] sum_in_ext;
wire [ACC_W-1:0] carry_in_ext;

wire [ACC_W-1:0] next_sum;
wire [ACC_W-1:0] next_carry0;
wire [ACC_W-1:0] next_carry1;

wire [ACC_W-1:0] final_sum;
wire [ACC_W-1:0] final_carry;

wire signed [ACC_W+2:0] next_value_ext;
wire signed [ACC_W:0]   final_value_ext;
wire                    next_value_sign;
wire                    final_value_sign;
wire                    next_overflow;
wire                    final_overflow;

assign sum_in_ext   = {{OVF_GUARD{sum_in[WIDTH-1]}}, sum_in};
assign carry_in_ext = {{OVF_GUARD{carry_in[WIDTH-1]}}, carry_in};

csa5_3_bus #(.WIDTH(ACC_W)) u_acc_csa5_3 (
    .a(sum_in_ext),
    .b(carry_in_ext),
    .c(acc_sum),
    .d(acc_carry0),
    .e(acc_carry1),
    .sum(next_sum),
    .carry0(next_carry0),
    .carry1(next_carry1)
);

csa3_2_bus #(.WIDTH(ACC_W)) u_final_csa3_2 (
    .a(next_sum),
    .b(next_carry0),
    .c(next_carry1),
    .sum(final_sum),
    .carry(final_carry)
);

assign next_value_ext = $signed({{3{sum_in_ext[ACC_W-1]}}, sum_in_ext})
                      + $signed({{3{carry_in_ext[ACC_W-1]}}, carry_in_ext})
                      + $signed({{3{acc_sum[ACC_W-1]}}, acc_sum})
                      + $signed({{3{acc_carry0[ACC_W-1]}}, acc_carry0})
                      + $signed({{3{acc_carry1[ACC_W-1]}}, acc_carry1});
assign final_value_ext = $signed({final_sum[ACC_W-1], final_sum})
                       + $signed({final_carry[ACC_W-1], final_carry});

assign next_value_sign  = next_value_ext[WIDTH-1];
assign final_value_sign = final_value_ext[WIDTH-1];
assign next_overflow    = |(next_value_ext[ACC_W+2:WIDTH] ^ {(ACC_W-WIDTH+3){next_value_sign}});
assign final_overflow   = |(final_value_ext[ACC_W:WIDTH] ^ {(ACC_W-WIDTH+1){final_value_sign}});

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        acc_sum         <= {ACC_W{1'b0}};
        acc_carry0      <= {ACC_W{1'b0}};
        acc_carry1      <= {ACC_W{1'b0}};
        overflow_sticky <= 1'b0;
        valid_out       <= 1'b0;
        sum_out         <= {WIDTH{1'b0}};
        carry_out       <= {WIDTH{1'b0}};
        overflow_out    <= 1'b0;
    end else begin
        valid_out    <= 1'b0;
        overflow_out <= 1'b0;

        if (valid_in) begin
            if (last_in) begin
                sum_out         <= final_sum[WIDTH-1:0];
                carry_out       <= final_carry[WIDTH-1:0];
                overflow_out    <= overflow_sticky | next_overflow | final_overflow;
                valid_out       <= 1'b1;
                acc_sum         <= {ACC_W{1'b0}};
                acc_carry0      <= {ACC_W{1'b0}};
                acc_carry1      <= {ACC_W{1'b0}};
                overflow_sticky <= 1'b0;
            end else begin
                acc_sum         <= next_sum;
                acc_carry0      <= next_carry0;
                acc_carry1      <= next_carry1;
                overflow_sticky <= overflow_sticky | next_overflow;
            end
        end
    end
end

endmodule
