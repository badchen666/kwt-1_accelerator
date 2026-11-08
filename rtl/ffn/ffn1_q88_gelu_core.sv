// FFN1 numeric core: ACC65 -> Q8.8 + bias -> external S Vector -> GELU.
// Storage and Entry serialization are external so the full Encoder can share them.
module ffn1_q88_gelu_core (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          acc_valid,
    output wire          acc_ready,
    input  wire [16*65-1:0] acc_sum,
    input  wire [15:0]   acc_is_nan,
    input  wire [15:0]   acc_is_overflow,
    input  wire [4:0]    acc_row_group,
    input  wire [5:0]    acc_col_tile,
    input  wire [3:0]    acc_row_valid,
    input  wire [3:0]    acc_col_valid,
    input  wire          acc_last,
    // 0: convert raw ACC65 locally (standalone regression).
    // 1: acc_sum[255:0] is a Q8.8 tile and the error inputs form 16x2 flags.
    input  wire          acc_q88_mode,
    input  wire [4095:0] bias_flat,

    output wire          hidden_valid,
    input  wire          hidden_ready,
    output wire [255:0]  hidden_data,
    output wire [15:0]   hidden_error_mask,
    output wire [4:0]    hidden_row_group,
    output wire [5:0]    hidden_col_tile,
    output wire [3:0]    hidden_row_valid,
    output wire [3:0]    hidden_col_valid,
    output wire          hidden_last,

    input  wire          s_valid,
    output wire          s_ready,
    input  wire [127:0]  s_data,
    input  wire [7:0]    s_valid_mask,
    input  wire [4:0]    s_row_group,
    input  wire [6:0]    s_pair_index,
    input  wire          s_last,

    output wire          quant_valid,
    input  wire          quant_ready,
    output wire [127:0]  quant_data,
    output wire [4:0]    quant_row_group,
    output wire [3:0]    quant_row_valid,
    output wire [6:0]    quant_pair_index,
    output wire          quant_last,

    output reg           numeric_error,
    output wire          busy,
    output wire          dbg_hidden_valid,
    output wire [255:0]  dbg_hidden_data,
    output wire [31:0]   dbg_hidden_error,
    output wire          dbg_gelu_valid,
    output wire          dbg_gelu_accept,
    output wire [127:0]  dbg_gelu_data,
    output wire [4:0]    dbg_gelu_row_group,
    output wire [6:0]    dbg_gelu_pair_index
);
    wire [255:0] raw_converted_tile;
    wire [31:0] raw_converted_error;
    wire [255:0] converted_tile = acc_q88_mode ? acc_sum[255:0] : raw_converted_tile;
    wire [31:0] converted_error = acc_q88_mode ? {acc_is_overflow, acc_is_nan} : raw_converted_error;
    genvar converter_lane;
    generate
        for (converter_lane = 0; converter_lane < 16; converter_lane = converter_lane + 1) begin : g_acc_q88
            acc65_to_q88 converter (
                .acc_sum(acc_sum[converter_lane*65 +: 65]),
                .acc_is_nan(acc_is_nan[converter_lane]),
                .acc_is_overflow(acc_is_overflow[converter_lane]),
                .q88(raw_converted_tile[converter_lane*16 +: 16]),
                .convert_error(raw_converted_error[converter_lane*2 +: 2])
            );
        end
    endgenerate

    reg [255:0] hidden_tile;
    reg [31:0] hidden_error;
    reg [15:0] hidden_error_bits;
    reg signed [16:0] bias_sum;
    integer lane, row, column;
    always @* begin
        hidden_tile = 256'd0;
        hidden_error = 32'd0;
        hidden_error_bits = 16'd0;
        bias_sum = 17'sd0;
        row = 0;
        column = 0;
        for (lane = 0; lane < 16; lane = lane + 1) begin
            row = lane >> 2;
            column = acc_col_tile * 4 + (lane & 3);
            bias_sum = $signed({converted_tile[lane*16+15], converted_tile[lane*16 +: 16]}) +
                       $signed({bias_flat[column*16+15], bias_flat[column*16 +: 16]});
            if (!acc_row_valid[row] || !acc_col_valid[lane & 3]) begin
                hidden_tile[lane*16 +: 16] = 16'd0;
            end else if (converted_error[lane*2 +: 2] != 0) begin
                hidden_error[lane*2 +: 2] = converted_error[lane*2 +: 2];
                hidden_error_bits[lane] = 1'b1;
            end else if (bias_sum > 17'sd32767 || bias_sum < -17'sd32768) begin
                hidden_error[lane*2 +: 2] = 2'd2;
                hidden_error_bits[lane] = 1'b1;
            end else begin
                hidden_tile[lane*16 +: 16] = bias_sum[15:0];
            end
        end
    end

    assign acc_ready = hidden_ready;
    // Raw request valid remains asserted while the shared S Vector applies backpressure.
    assign hidden_valid = acc_valid;
    assign hidden_data = hidden_tile;
    assign hidden_error_mask = hidden_error_bits;
    assign hidden_row_group = acc_row_group;
    assign hidden_col_tile = acc_col_tile;
    assign hidden_row_valid = acc_row_valid;
    assign hidden_col_valid = acc_col_valid;
    assign hidden_last = acc_col_tile == 6'd63;
    assign dbg_hidden_valid = acc_valid && acc_ready;
    assign dbg_hidden_data = hidden_tile;
    assign dbg_hidden_error = hidden_error;

    wire gelu_busy;
    gelu_q88_8lane gelu (
        .clk(clk), .rst_n(rst_n), .x_valid(s_valid), .x_ready(s_ready),
        .x_data(s_data), .x_row_group(s_row_group),
        .x_row_valid({s_valid_mask[6], s_valid_mask[4],
                      s_valid_mask[2], s_valid_mask[0]}),
        .x_pair_index(s_pair_index), .x_last(s_last),
        .y_valid(quant_valid), .y_ready(quant_ready), .y_data(quant_data),
        .y_row_group(quant_row_group), .y_row_valid(quant_row_valid),
        .y_pair_index(quant_pair_index), .y_last(quant_last), .busy(gelu_busy)
    );
    assign dbg_gelu_valid = quant_valid;
    assign dbg_gelu_accept = quant_valid && quant_ready;
    assign dbg_gelu_data = quant_data;
    assign dbg_gelu_row_group = quant_row_group;
    assign dbg_gelu_pair_index = quant_pair_index;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            numeric_error <= 1'b0;
        else if (acc_valid && acc_ready && |hidden_error)
            numeric_error <= 1'b1;
    end
    assign busy = gelu_busy;

    wire unused_acc_last = acc_last;
endmodule
