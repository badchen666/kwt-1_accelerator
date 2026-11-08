module mxfp8_llmt (
    input                   clk,
    input                   rst_n,
    input                   valid_in,
    input                   last_in,

    // 1*mxfp8 输入数据
    input  [32*8-1:0]       data_in,
    input  [7:0]            scale_data_in,
    // 16*mxfp8 输入权重
    input  [32*8-1:0]       weight_in,
    input  [7:0]            scale_weight_in,
    // 
    output [31:0]       data_out,
    output reg              valid_out


);

mxfp8_block_acc mxfp8_block_acc_u (
    .clk(clk),
    .rst_n(rst_n),
    .valid_in(valid_in),
    .last_in(last_in),
    .data_in_a(data_in),
    .shared_scale_a(scale_data_in),
    .data_in_b(weight_in),
    .shared_scale_b(scale_weight_in),
    .acc_fp32_out(data_out),
    .valid_out(valid_out)
);

endmodule
