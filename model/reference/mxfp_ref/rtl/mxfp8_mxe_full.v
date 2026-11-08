// Function-complete contest top. This compatibility wrapper keeps the external
// interface stable while making the PPA scope explicit in scripts and reports.
module mxfp8_mxe_full (
    input  wire                 clk,
    input  wire                 rst_n,
    input  wire                 valid_in,
    input  wire                 last_in,
    input  wire                 row_reuse_en,
    input  wire                 mxe_calc_done,
    input  wire [32*8-1:0]      data_in,
    input  wire [7:0]           scale_data_in,
    input  wire [16*32*8-1:0]   weight_in,
    input  wire [16*8-1:0]      scale_weight_in,
    output wire [16*32-1:0]     data_out,
    output wire                 valid_out
);

mxfp8_mxe u_mxfp8_mxe (
    .clk(clk),
    .rst_n(rst_n),
    .valid_in(valid_in),
    .last_in(last_in),
    .row_reuse_en(row_reuse_en),
    .mxe_calc_done(mxe_calc_done),
    .data_in(data_in),
    .scale_data_in(scale_data_in),
    .weight_in(weight_in),
    .scale_weight_in(scale_weight_in),
    .data_out(data_out),
    .valid_out(valid_out)
);

endmodule
