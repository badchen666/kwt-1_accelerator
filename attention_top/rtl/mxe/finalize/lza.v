module lza #(
    parameter WIDTH = 64,
    parameter COUNT_W = 7
) (
    input  clk,
    input  rst_n,
    input  [WIDTH-1:0] S,
    input  [WIDTH-1:0] C,
    input  signed [WIDTH:0] acc_sum,
    output [COUNT_W-1:0] count_out
);

localparam LZA_W     = WIDTH + 1;
localparam ENCODER_W = LZA_W - 1;
localparam COUNT_MAX = LZA_W;
localparam GROUP_W   = 8;
localparam GROUP_NUM = (ENCODER_W + GROUP_W - 1) / GROUP_W;
localparam PAD_W     = GROUP_NUM * GROUP_W;

wire [LZA_W-1:0] pos_s;
wire [LZA_W-1:0] pos_c;
wire [LZA_W-1:0] neg_s_pre;
wire [LZA_W-1:0] neg_c_pre;
wire [LZA_W-1:0] neg_const2;
wire [LZA_W-1:0] neg_s;
wire [LZA_W-1:0] neg_c;

wire [2:0] X_pos [0:ENCODER_W-1];
wire [2:0] Y_pos [0:ENCODER_W-1];
wire [3:0] A_pos [0:ENCODER_W-1];
wire [ENCODER_W-1:0] Z_pos;
wire [ENCODER_W-1:0] z_pred_pos;

wire [2:0] X_neg [0:ENCODER_W-1];
wire [2:0] Y_neg [0:ENCODER_W-1];
wire [3:0] A_neg [0:ENCODER_W-1];
wire [ENCODER_W-1:0] Z_neg;
wire [ENCODER_W-1:0] z_pred_neg;

wire [PAD_W-1:0] z_pad_pos;
wire [PAD_W-1:0] z_pad_neg;
wire [GROUP_NUM-1:0] group_has_one_pos;
wire [GROUP_NUM-1:0] group_has_one_neg;
wire [3:0] group_lzc_pos [0:GROUP_NUM-1];
wire [3:0] group_lzc_neg [0:GROUP_NUM-1];

reg [COUNT_W-1:0] lzc_count_pos;
reg [COUNT_W-1:0] lzc_count_neg;
reg               found_pos;
reg               found_neg;

reg [COUNT_W-1:0] lzc_count_pos_reg;
reg [COUNT_W-1:0] lzc_count_neg_reg;
reg signed [WIDTH:0] acc_sum_reg;
reg [WIDTH:0]        acc_abs_reg;

reg [COUNT_W-1:0] count_pred;
reg [COUNT_W-1:0] count_correct;
reg [COUNT_W:0]   pred_bit;
reg               b_np2;
reg               b_np1;
reg               b_n;
reg               acc_zero;

/*******************Encoder*********************/
assign pos_s = {S[WIDTH-1], S};
assign pos_c = {C[WIDTH-1], C};

assign neg_s_pre = ~pos_s;
assign neg_c_pre = ~pos_c;
assign neg_const2 = {{(LZA_W-2){1'b0}}, 1'b1, 1'b0};

// 负数路径预测 -(S+C) = ~S + ~C + 2
csa3_2_bus #(.WIDTH(LZA_W)) u_neg_pre_csa (
    .a(neg_s_pre),
    .b(neg_c_pre),
    .c(neg_const2),
    .sum(neg_s),
    .carry(neg_c)
);

// i=0 特殊处理
assign X_pos[0] = {pos_s[1], pos_s[0], 1'b0};
assign Y_pos[0] = {pos_c[1], pos_c[0], 1'b0};
assign A_pos[0] = X_pos[0] + Y_pos[0];
assign Z_pos[0] = A_pos[0][2] ^ A_pos[0][1];

assign X_neg[0] = {neg_s[1], neg_s[0], 1'b0};
assign Y_neg[0] = {neg_c[1], neg_c[0], 1'b0};
assign A_neg[0] = X_neg[0] + Y_neg[0];
assign Z_neg[0] = A_neg[0][2] ^ A_neg[0][1];

// i=1 到 i=ENCODER_W-1
genvar i;
generate
    for (i = 1; i < ENCODER_W; i = i + 1) begin : gen_lza_encoder
        assign X_pos[i] = {pos_s[i+1], pos_s[i], pos_s[i-1]};
        assign Y_pos[i] = {pos_c[i+1], pos_c[i], pos_c[i-1]};
        assign A_pos[i] = X_pos[i] + Y_pos[i];
        assign Z_pos[i] = A_pos[i][2] ^ A_pos[i][1];

        assign X_neg[i] = {neg_s[i+1], neg_s[i], neg_s[i-1]};
        assign Y_neg[i] = {neg_c[i+1], neg_c[i], neg_c[i-1]};
        assign A_neg[i] = X_neg[i] + Y_neg[i];
        assign Z_neg[i] = A_neg[i][2] ^ A_neg[i][1];
    end
endgenerate
/**********************LZC***********************/
assign z_pred_pos = Z_pos;
assign z_pred_neg = Z_neg;

assign z_pad_pos = {z_pred_pos, {(PAD_W-ENCODER_W){1'b0}}};
assign z_pad_neg = {z_pred_neg, {(PAD_W-ENCODER_W){1'b0}}};

function [3:0] lzc8;
    input [7:0] data;
begin
    casez (data)
        8'b1???????: lzc8 = 4'd0;
        8'b01??????: lzc8 = 4'd1;
        8'b001?????: lzc8 = 4'd2;
        8'b0001????: lzc8 = 4'd3;
        8'b00001???: lzc8 = 4'd4;
        8'b000001??: lzc8 = 4'd5;
        8'b0000001?: lzc8 = 4'd6;
        8'b00000001: lzc8 = 4'd7;
        default:     lzc8 = 4'd8;
    endcase
end
endfunction

genvar g;
generate
    for (g = 0; g < GROUP_NUM; g = g + 1) begin : gen_lzc_group
        wire [GROUP_W-1:0] group_data_pos;
        wire [GROUP_W-1:0] group_data_neg;

        assign group_data_pos       = z_pad_pos[PAD_W-1-(g*GROUP_W) -: GROUP_W];
        assign group_has_one_pos[g] = |group_data_pos;
        assign group_lzc_pos[g]     = lzc8(group_data_pos);

        assign group_data_neg       = z_pad_neg[PAD_W-1-(g*GROUP_W) -: GROUP_W];
        assign group_has_one_neg[g] = |group_data_neg;
        assign group_lzc_neg[g]     = lzc8(group_data_neg);
    end
endgenerate

integer idx;
always @(*) begin
    lzc_count_pos = ENCODER_W;
    lzc_count_neg = ENCODER_W;
    found_pos     = 1'b0;
    found_neg     = 1'b0;

    // 找最先出现1的group
    for (idx = 0; idx < GROUP_NUM; idx = idx + 1) begin
        if (!found_pos && group_has_one_pos[idx]) begin
            lzc_count_pos = (idx * GROUP_W) + group_lzc_pos[idx];
            found_pos     = 1'b1;
        end

        if (!found_neg && group_has_one_neg[idx]) begin
            lzc_count_neg = (idx * GROUP_W) + group_lzc_neg[idx];
            found_neg     = 1'b1;
        end
    end

    if (lzc_count_pos > ENCODER_W)
        lzc_count_pos = ENCODER_W;

    if (lzc_count_neg > ENCODER_W)
        lzc_count_neg = ENCODER_W;
end
/************************************************/
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        lzc_count_pos_reg <= {COUNT_W{1'b0}};
        lzc_count_neg_reg <= {COUNT_W{1'b0}};
    end else begin
        lzc_count_pos_reg <= lzc_count_pos;
        lzc_count_neg_reg <= lzc_count_neg;
    end
end

always @(posedge clk or negedge rst_n) begin
    if (!rst_n)
        acc_sum_reg <= {(WIDTH+1){1'b0}};
    else
        acc_sum_reg <= acc_sum;
end

always @(posedge clk or negedge rst_n) begin
    if (!rst_n)
        acc_abs_reg <= {(WIDTH+1){1'b0}};
    else if (acc_sum[WIDTH])
        acc_abs_reg <= ~acc_sum + {{WIDTH{1'b0}}, 1'b1};
    else
        acc_abs_reg <= acc_sum;
end

/********************Correction********************/
always @(*) begin
    count_pred = acc_sum_reg[WIDTH] ? lzc_count_neg_reg : lzc_count_pos_reg;
    pred_bit   = WIDTH - count_pred;

    acc_zero = ~|acc_abs_reg;
    b_np2 = (pred_bit + 1'b1 <= WIDTH) ? acc_abs_reg[pred_bit + 1'b1] : acc_abs_reg[WIDTH];
    b_np1 = (pred_bit <= WIDTH) ? acc_abs_reg[pred_bit] : acc_abs_reg[WIDTH];
    b_n   = (pred_bit != 0) ? acc_abs_reg[pred_bit - 1'b1] : 1'b0;

    if (acc_zero) begin
        count_correct = COUNT_MAX;
    end else if (b_np2 != b_np1) begin
        if (count_pred == {COUNT_W{1'b0}})
            count_correct = {COUNT_W{1'b0}};
        else
            count_correct = count_pred - {{(COUNT_W-1){1'b0}}, 1'b1};
    end else if (b_np1 != b_n) begin
        count_correct = count_pred;
    end else begin
        if (count_pred >= COUNT_MAX)
            count_correct = COUNT_MAX;
        else
            count_correct = count_pred + {{(COUNT_W-1){1'b0}}, 1'b1};
    end
end

assign count_out = count_correct;

endmodule
