`define USE_ACC
// exp_ab_max_align_plus_tail overlay = composition of:
//   * exp_a (max+align cut, +1 cycle inside the front-end via
//             mant_signed_val_flat_reg; valid_temp/last_temp/nan_temp
//             widened to 7 bits; acc_sum_exp_d0..d3 chain)
//   * exp_b (mxfp8_fp32_pack split into 2 stages, +1 cycle inside the
//             tail; stream_acc_valid_d2 added to align valid_out)
// Net pipeline_delta = +2 cycles relative to base; II=1 preserved.
// The two cuts are at different stages (front-end alignment vs tail
// finalize), so the merge is straightforward overlay composition.
module mxfp8_block_acc #(
    parameter EXTERNAL_FINALIZER = 0
) (
    input clk,
    input rst_n,
    input valid_in,
    input last_in,

    input [32*8-1:0] data_in_a,
    input [7:0]      shared_scale_a,
    input [32*8-1:0] data_in_b,
    input [7:0]      shared_scale_b,

    output [31:0]    acc_fp32_out,
    output           valid_out,

    // Optional lane-core boundary. The default keeps the existing local
    // FP32 finalizer; EXTERNAL_FINALIZER=1 exposes the aligned final payload
    // so an array wrapper can time-multiplex the normalize/RNE packer.
    output signed [64:0] final_acc_sum,
    output [6:0]         final_lzc,
    output               final_is_nan,
    output               final_is_overflow,
    output               final_valid
);

`ifdef USE_ACC
localparam STREAM_ACC_W = 64;
localparam signed [10:0] STREAM_COMMON_EXP = -11'sd32;
`endif

// 输入数据展开为单个mxfp8格式，并进行解码
wire [7:0] data_a_fp8 [31:0];
wire [7:0] data_b_fp8 [31:0];

// 解码结果
wire [31:0] sign_calc_a;
wire [31:0] sign_calc_b;
wire [31:0] is_nan_a;
wire [31:0] is_nan_b;
wire [31:0] is_zero_a;
wire [31:0] is_zero_b;
wire [3:0]  exp_calc_a [31:0];
wire [3:0]  exp_calc_b [31:0];
wire [3:0]  mant_calc_a [31:0];
wire [3:0]  mant_calc_b [31:0];

// 乘法结果
wire [31:0] sign_prod;
wire [31:0] is_nan_prod;
wire [31:0] is_zero_prod;
wire [4:0]  exp_prod [31:0];
wire [7:0]  mant_prod [31:0];
wire        block_has_nan;

// 乘法结果2d->1d，准备计算最大指数
wire [159:0] exp_prod_flat;
wire [4:0]   max_exp;

// 对齐相关
wire [4:0]  shift_amount [31:0];
wire [15:0] extend_mant [31:0];
wire [15:0] aligned_mant [31:0];

// 对齐后的尾数转换为带符号的值，准备累加
wire signed [16:0]  mant_pos_val [31:0];
wire signed [16:0]  mant_signed_val [31:0];
wire [32*17-1:0]    mant_signed_val_flat;
// exp_a: 在 max/align 之后多压一拍，给 wallace 树的 L0 CSA 一个干净的起点。
reg  [32*17-1:0]    mant_signed_val_flat_reg;
wire [22:0]         mant_acc_sum_row;
wire [22:0]         mant_acc_carry_row;
`ifdef USE_ACC
wire [STREAM_ACC_W-1:0] shift_sum;
wire [STREAM_ACC_W-1:0] shift_carry;
wire                    shift_overflow;
wire                    shift_underflow;
wire [STREAM_ACC_W-1:0] stream_acc_sum;
wire [STREAM_ACC_W-1:0] stream_acc_carry;
wire [6:0]              leading_zero_count;
wire                    stream_acc_overflow;
wire signed [STREAM_ACC_W:0] stream_acc_sum_ext;
wire [31:0]             stream_fp32_out_pack;
`endif

// 累加结果的指数计算
wire signed [10:0] acc_sum_exp;
wire [31:0]        acc_fp32_out_pack;

// 寄存器部分
reg  [31:0] sign_prod_reg;
reg         block_has_nan_reg;
reg  [4:0]  exp_prod_reg [31:0];
reg  [7:0]  mant_prod_reg [31:0];
`ifdef USE_ACC
// +1 拍：valid/last/nan 同步搬到更深的索引；shifter / sticky 用 [5]。
reg  [6:0]  valid_temp;
reg  [6:0]  last_temp;
reg  [6:0]  nan_temp;
wire        stream_acc_valid;
`else
reg  [3:0]  valid_temp;
`endif

reg  [7:0] shared_scale_a_reg;
reg  [7:0] shared_scale_b_reg;

`ifndef USE_ACC
reg               acc_nan_d0, acc_nan_d1, acc_nan_d2;
`endif
// +1 拍：增加 d3，把 shifter 端 acc_sum_exp 与 wallace 输出仍然对齐。
reg signed [10:0] acc_sum_exp_reg_d0, acc_sum_exp_reg_d1, acc_sum_exp_reg_d2, acc_sum_exp_reg_d3;
`ifdef USE_ACC
reg               stream_nan_sticky;
reg               stream_nan_out;
reg               stream_shift_overflow_sticky;
reg               stream_shift_overflow_out;
reg               stream_acc_overflow_d1;
reg signed [STREAM_ACC_W:0] stream_acc_sum_ext_d1;
`endif

function [15:0] rshift_jam_16;
    input [15:0] value;
    input [4:0]  shamt;
    reg          sticky;
begin
    if (shamt == 5'd0) begin
        rshift_jam_16 = value;
    end else if (shamt >= 5'd16) begin
        rshift_jam_16 = {15'd0, |value};
    end else begin
        sticky = |(value & ((16'h0001 << shamt) - 16'h0001));
        rshift_jam_16 = (value >> shamt) | {15'd0, sticky};
    end
end
endfunction

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
`ifdef USE_ACC
        valid_temp <= 7'b0;
        last_temp  <= 7'b0;
        nan_temp   <= 7'b0;
`else
        valid_temp <= 4'b0;
`endif
    end else begin
`ifdef USE_ACC
        valid_temp <= {valid_temp[5:0], valid_in};
        last_temp  <= {last_temp[5:0], last_in};
        nan_temp   <= {nan_temp[5:0], block_has_nan};
`else
        valid_temp <= {valid_temp[2:0], valid_in};
`endif
    end
end

genvar i;
generate
    for (i = 0; i < 32; i = i + 1) begin : unpack_a
        assign data_a_fp8[i] = data_in_a[i*8 +: 8];
    end
    for (i = 0; i < 32; i = i + 1) begin : unpack_b
        assign data_b_fp8[i] = data_in_b[i*8 +: 8];
    end
endgenerate

generate
    for (i = 0; i < 32; i = i + 1) begin : decode_a
        mxfp8_decode decode_inst_a (
            .mxfp8_in(data_a_fp8[i]),
            .sign_calc(sign_calc_a[i]),
            .exp_calc(exp_calc_a[i]),
            .mant_calc(mant_calc_a[i]),
            .is_nan(is_nan_a[i]),
            .is_zero(is_zero_a[i]),
            .is_inf()
        );
    end
    for (i = 0; i < 32; i = i + 1) begin : decode_b
        mxfp8_decode decode_inst_b (
            .mxfp8_in(data_b_fp8[i]),
            .sign_calc(sign_calc_b[i]),
            .exp_calc(exp_calc_b[i]),
            .mant_calc(mant_calc_b[i]),
            .is_nan(is_nan_b[i]),
            .is_zero(is_zero_b[i]),
            .is_inf()
        );
    end
endgenerate

generate
    for (i = 0; i < 32; i = i + 1) begin : mul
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

assign block_has_nan = |is_nan_prod
                     | (shared_scale_a == 8'hff)
                     | (shared_scale_b == 8'hff);
integer k;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        for (k = 0; k < 32; k = k + 1) begin
            exp_prod_reg[k] <= 5'b0;
            mant_prod_reg[k] <= 8'b0;
        end
    end else begin
        for (k = 0; k < 32; k = k + 1) begin
            exp_prod_reg[k]  <= (is_zero_prod[k] || is_nan_prod[k]) ? 5'b0 : exp_prod[k];
            mant_prod_reg[k] <= (is_zero_prod[k] || is_nan_prod[k]) ? 8'b0 : mant_prod[k];
        end
    end
end

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        sign_prod_reg     <= 32'b0;
        block_has_nan_reg <= 1'b0;
        shared_scale_a_reg <= 8'b0;
        shared_scale_b_reg <= 8'b0;
    end else begin
        sign_prod_reg     <= sign_prod;
        block_has_nan_reg <= block_has_nan;
        shared_scale_a_reg <= shared_scale_a;
        shared_scale_b_reg <= shared_scale_b;
    end
end

genvar j;
generate
    for (j = 0; j < 32; j = j + 1) begin : find_max_exp
        assign exp_prod_flat[j*5 +: 5] = exp_prod_reg[j];
    end
endgenerate

max32_exp max_exp_inst (
    .exp_in(exp_prod_flat),
    .max_exp_out(max_exp)
);

genvar gi;
generate
    for (gi = 0; gi < 32; gi = gi + 1) begin : mant_shift
        assign shift_amount[gi] = max_exp - exp_prod_reg[gi];
        assign extend_mant[gi] = {mant_prod_reg[gi], 8'b0};
        assign aligned_mant[gi] = rshift_jam_16(extend_mant[gi], shift_amount[gi]);
        assign mant_pos_val[gi] = {1'b0, aligned_mant[gi]};
        assign mant_signed_val[gi] = sign_prod_reg[gi] ? -mant_pos_val[gi] : mant_pos_val[gi];
        assign mant_signed_val_flat[gi*17 +: 17] = mant_signed_val[gi];
    end
endgenerate

assign acc_sum_exp = {5'b0, max_exp}
                   + {2'b0, shared_scale_a_reg}
                   + {2'b0, shared_scale_b_reg}
                   - 11'sd282;

// === exp_a 新增寄存级 =================================================
// 把 32 路对齐结果与 acc_sum_exp 一同压一拍，让 wallace_adder_tree 的
// L0 CSA 这一拍只需要消化干净的输入而不再串联 max32_exp + 桶形右移。
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        mant_signed_val_flat_reg <= {(32*17){1'b0}};
    end else begin
        mant_signed_val_flat_reg <= mant_signed_val_flat;
    end
end
// =====================================================================

wallace_adder_tree wallace_tree (
    .clk(clk),
    .stage0_en(1'b1),
    .stage1_en(1'b1),
    .stage2_en(1'b1),
    .data_in(mant_signed_val_flat_reg),
    .sum_out(mant_acc_sum_row),
    .carry_out(mant_acc_carry_row)
);

`ifdef USE_ACC
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            acc_sum_exp_reg_d0 <= 11'sd0;
            acc_sum_exp_reg_d1 <= 11'sd0;
            acc_sum_exp_reg_d2 <= 11'sd0;
            acc_sum_exp_reg_d3 <= 11'sd0;
        end else begin
            acc_sum_exp_reg_d0 <= acc_sum_exp;
            acc_sum_exp_reg_d1 <= acc_sum_exp_reg_d0;
            acc_sum_exp_reg_d2 <= acc_sum_exp_reg_d1;
            acc_sum_exp_reg_d3 <= acc_sum_exp_reg_d2;
        end
    end

// shifter 因为新增 mant_signed_val_flat_reg 多了一拍，所以喂的是 d3
    wallace_variable_shifter #(
        .IN_W(23),
        .OUT_W(STREAM_ACC_W),
        .COMMON_EXP(STREAM_COMMON_EXP)
    ) shifter (
        .clk(clk),
        .rst_n(rst_n),
        .sum_in(mant_acc_sum_row),
        .carry_in(mant_acc_carry_row),
        .acc_sum_exp(acc_sum_exp_reg_d3),
        .sum_out(shift_sum),
        .carry_out(shift_carry),
        .overflow_out(shift_overflow),
        .underflow_out(shift_underflow)
    );

    // sticky / NaN 在 shifter 之后一拍触发，对应 valid_temp[5]/last_temp[5]
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            stream_nan_sticky           <= 1'b0;
            stream_nan_out              <= 1'b0;
            stream_shift_overflow_sticky <= 1'b0;
            stream_shift_overflow_out   <= 1'b0;
        end else begin
            if (valid_temp[5]) begin
                stream_nan_sticky <= stream_nan_sticky | nan_temp[5];
                stream_shift_overflow_sticky <= stream_shift_overflow_sticky
                                              | shift_overflow;

                if (last_temp[5]) begin
                    stream_nan_out <= stream_nan_sticky | nan_temp[5];
                    stream_shift_overflow_out <= stream_shift_overflow_sticky
                                               | shift_overflow;
                    stream_nan_sticky <= 1'b0;
                    stream_shift_overflow_sticky <= 1'b0;
                end
            end
        end
    end
    csa5_3_stream_acc #(
        .WIDTH(STREAM_ACC_W),
        .OVF_GUARD(2)
    ) stream_acc (
        .clk(clk),
        .rst_n(rst_n),
        .valid_in(valid_temp[5]),
        .last_in(last_temp[5]),
        .sum_in(shift_sum),
        .carry_in(shift_carry),
        .valid_out(stream_acc_valid),
        .sum_out(stream_acc_sum),
        .carry_out(stream_acc_carry),
        .overflow_out(stream_acc_overflow)
    );
    assign stream_acc_sum_ext = $signed({stream_acc_sum[STREAM_ACC_W-1], stream_acc_sum})
                              + $signed({stream_acc_carry[STREAM_ACC_W-1], stream_acc_carry});
    lza #(
        .WIDTH(STREAM_ACC_W),
        .COUNT_W(7)
    ) lza_u (
        .clk(clk),
        .rst_n(rst_n),
        .S(stream_acc_sum),
        .C(stream_acc_carry),
        .acc_sum(stream_acc_sum_ext),
        .count_out(leading_zero_count)
    );

    reg stream_acc_valid_d1;
    // exp_ab: tail fp32_pack 是 2 段流水, valid_out 比 exp_a 再延一拍。
    reg stream_acc_valid_d2;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            stream_acc_valid_d1 <= 1'b0;
            stream_acc_valid_d2 <= 1'b0;
        end else begin
            stream_acc_valid_d1 <= stream_acc_valid;
            stream_acc_valid_d2 <= stream_acc_valid_d1;
        end
    end

    reg stream_shift_overflow;
    reg stream_nan;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            stream_acc_overflow_d1 <= 1'b0;
            stream_shift_overflow <= 1'b0;
            stream_nan <= 1'b0;
            stream_acc_sum_ext_d1  <= {(STREAM_ACC_W+1){1'b0}};
        end else if (stream_acc_valid) begin
            stream_acc_overflow_d1 <= stream_acc_overflow;
            stream_shift_overflow <= stream_shift_overflow_out;
            stream_nan <= stream_nan_out;
            stream_acc_sum_ext_d1  <= stream_acc_sum_ext;
        end
    end

    assign final_acc_sum     = stream_acc_sum_ext_d1;
    assign final_lzc         = leading_zero_count;
    assign final_is_nan      = stream_nan;
    assign final_is_overflow = stream_shift_overflow | stream_acc_overflow_d1;
    assign final_valid       = stream_acc_valid_d1;

    generate
        if (!EXTERNAL_FINALIZER) begin : gen_local_finalizer
            // exp_ab: fp32_pack 由 exp_b 2 段流水版本接管，需要 clk/rst_n。
            mxfp8_fp32_pack #(
                .INT_W(STREAM_ACC_W),
                .COUNT_W(7),
                .COMMON_EXP(STREAM_COMMON_EXP)
            ) u_mxfp8_fp32_pack (
                .clk(clk),
                .rst_n(rst_n),
                .is_nan(stream_nan),
                .is_overflow(stream_shift_overflow | stream_acc_overflow_d1),
                .acc_sum(stream_acc_sum_ext_d1),
                .leading_zero_count(leading_zero_count),
                .fp32_out(stream_fp32_out_pack)
            );

            assign acc_fp32_out = stream_fp32_out_pack;
            assign valid_out = stream_acc_valid_d2;
        end else begin : gen_external_finalizer
            assign acc_fp32_out = 32'd0;
            assign valid_out = 1'b0;
        end
    endgenerate

`endif

`ifndef USE_ACC
wire signed [23:0]  mant_acc_sum_ext;
wire signed [21:0]  mant_acc_sum;
    assign mant_acc_sum_ext = $signed({mant_acc_sum_row[22], mant_acc_sum_row})
                            + $signed({mant_acc_carry_row[22], mant_acc_carry_row});
    assign mant_acc_sum = mant_acc_sum_ext[21:0];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            acc_sum_exp_reg_d0 <= 11'sd0;
            acc_nan_d0 <= 1'b0;
            acc_sum_exp_reg_d1 <= 11'sd0;
            acc_nan_d1 <= 1'b0;
            acc_sum_exp_reg_d2 <= 11'sd0;
            acc_nan_d2 <= 1'b0;
        end else begin
            acc_sum_exp_reg_d0 <= acc_sum_exp;
            acc_nan_d0 <= block_has_nan_reg;
            acc_sum_exp_reg_d1 <= acc_sum_exp_reg_d0;
            acc_nan_d1 <= acc_nan_d0;
            acc_sum_exp_reg_d2 <= acc_sum_exp_reg_d1;
            acc_nan_d2 <= acc_nan_d1;
        end
    end

    fp32_pack u_fp32_pack (
        .is_nan(acc_nan_d2),
        .mant_acc_sum(mant_acc_sum),
        .acc_sum_exp(acc_sum_exp_reg_d2),
        .fp32_out(acc_fp32_out_pack)
    );

    assign acc_fp32_out = acc_fp32_out_pack;
    assign valid_out = valid_temp[3];
`endif
endmodule
