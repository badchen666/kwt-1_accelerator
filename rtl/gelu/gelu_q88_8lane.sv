// Four-lane Q8.8 GELU: two rows x two adjacent columns per transaction.
module gelu_q88_8lane (
    input wire clk,input wire rst_n,input wire x_valid,output wire x_ready,
    input wire [63:0] x_data,input wire [5:0] x_row_group,input wire [1:0] x_row_valid,
    input wire [6:0] x_pair_index,input wire x_last,
    output wire y_valid,input wire y_ready,output wire [63:0] y_data,
    output wire [5:0] y_row_group,output wire [1:0] y_row_valid,
    output wire [6:0] y_pair_index,output wire y_last,output wire busy
);
    // Tag layout: [0]=last, [7:1]=pair, [13:8]=row group, [15:14]=row valid.
    wire [31:0] input_tag={16'd0,x_row_valid,x_row_group,x_pair_index,x_last};
    wire [3:0] lane_input_ready,lane_output_valid,lane_busy,lane_output_last;
    wire [31:0] lane_output_tag[0:3];
    assign x_ready=&lane_input_ready;assign y_valid=&lane_output_valid;
    assign y_row_group=lane_output_tag[0][13:8];assign y_row_valid=lane_output_tag[0][15:14];
    assign y_pair_index=lane_output_tag[0][7:1];assign y_last=lane_output_tag[0][0];assign busy=|lane_busy;
    genvar lane;
    generate for(lane=0;lane<4;lane=lane+1)begin:g_gelu
        gelu_q88 scalar(
            .clk(clk),.rst_n(rst_n),.s_valid(x_valid&&x_ready),.s_ready(lane_input_ready[lane]),
            .s_data($signed(x_data[lane*16+:16])),.s_tag(input_tag),.s_last(x_last),
            .m_valid(lane_output_valid[lane]),.m_ready(y_ready&&y_valid),.m_data(y_data[lane*16+:16]),
            .m_tag(lane_output_tag[lane]),.m_last(lane_output_last[lane]),.busy(lane_busy[lane]));
    end endgenerate
endmodule
