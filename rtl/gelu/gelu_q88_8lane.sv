// Eight-lane Q8.8 GELU: four rows x two adjacent columns per transaction.
// Tag layout: [0]=last, [7:1]=pair, [12:8]=row group, [16:13]=row valid.
module gelu_q88_8lane (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         x_valid,
    output wire         x_ready,
    input  wire [127:0] x_data,
    input  wire [4:0]   x_row_group,
    input  wire [3:0]   x_row_valid,
    input  wire [6:0]   x_pair_index,
    input  wire         x_last,
    output wire         y_valid,
    input  wire         y_ready,
    output wire [127:0] y_data,
    output wire [4:0]   y_row_group,
    output wire [3:0]   y_row_valid,
    output wire [6:0]   y_pair_index,
    output wire         y_last,
    output wire         busy
);
    wire [31:0] input_tag = {15'd0, x_row_valid, x_row_group, x_pair_index, x_last};
    wire [7:0] lane_input_ready, lane_output_valid, lane_busy;
    wire [31:0] lane_output_tag [0:7];
    wire [7:0] lane_output_last;
    assign x_ready = &lane_input_ready;
    assign y_valid = &lane_output_valid;
    assign y_row_group = lane_output_tag[0][12:8];
    assign y_row_valid = lane_output_tag[0][16:13];
    assign y_pair_index = lane_output_tag[0][7:1];
    assign y_last = lane_output_tag[0][0];
    assign busy = |lane_busy;

    genvar lane;
    generate
        for (lane = 0; lane < 8; lane = lane + 1) begin : g_gelu
            gelu_q88 scalar (
                .clk(clk), .rst_n(rst_n),
                .s_valid(x_valid && x_ready), .s_ready(lane_input_ready[lane]),
                .s_data($signed(x_data[lane*16 +: 16])), .s_tag(input_tag), .s_last(x_last),
                .m_valid(lane_output_valid[lane]), .m_ready(y_ready && y_valid),
                .m_data(y_data[lane*16 +: 16]), .m_tag(lane_output_tag[lane]),
                .m_last(lane_output_last[lane]), .busy(lane_busy[lane])
            );
        end
    endgenerate
endmodule
