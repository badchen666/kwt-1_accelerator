// Direct-stream array tops used to quantify lane-local versus shared FP32
// finalization. Both preserve one independent stream accumulator per lane.

module mxfp8_array_lane_pack #(
    parameter LANES = 16
) (
    input                       clk,
    input                       rst_n,
    input                       valid_in,
    input                       last_in,
    input  [32*8-1:0]           data_in,
    input  [7:0]                scale_data_in,
    input  [LANES*32*8-1:0]     weight_in,
    input  [LANES*8-1:0]        scale_weight_in,
    output [LANES*32-1:0]       data_out,
    output                      valid_out
);

wire [LANES-1:0] lane_valid;

genvar lane;
generate
    for (lane = 0; lane < LANES; lane = lane + 1) begin : gen_lane
        mxfp8_llmt u_llmt (
            .clk(clk),
            .rst_n(rst_n),
            .valid_in(valid_in),
            .last_in(last_in),
            .data_in(data_in),
            .scale_data_in(scale_data_in),
            .weight_in(weight_in[lane*256 +: 256]),
            .scale_weight_in(scale_weight_in[lane*8 +: 8]),
            .data_out(data_out[lane*32 +: 32]),
            .valid_out(lane_valid[lane])
        );
    end
endgenerate

assign valid_out = &lane_valid;

endmodule

module mxfp8_array_shared_pack #(
    parameter LANES = 16,
    parameter LANE_W = 4
) (
    input                       clk,
    input                       rst_n,
    input                       valid_in,
    input                       last_in,
    input  [32*8-1:0]           data_in,
    input  [7:0]                scale_data_in,
    input  [LANES*32*8-1:0]     weight_in,
    input  [LANES*8-1:0]        scale_weight_in,
    output reg [LANES*32-1:0]   data_out,
    output reg                  valid_out,
    output                      ready_out,
    output reg                  request_overflow
);

localparam signed [10:0] STREAM_COMMON_EXP = -11'sd32;

wire [LANES*65-1:0] core_acc_sum;
wire [LANES*7-1:0]  core_lzc;
wire [LANES-1:0]    core_nan;
wire [LANES-1:0]    core_overflow;
wire [LANES-1:0]    core_valid;
wire                vector_valid;

genvar lane;
generate
    for (lane = 0; lane < LANES; lane = lane + 1) begin : gen_core
        mxfp8_llmt_core u_llmt_core (
            .clk(clk),
            .rst_n(rst_n),
            .valid_in(valid_in),
            .last_in(last_in),
            .data_in(data_in),
            .scale_data_in(scale_data_in),
            .weight_in(weight_in[lane*256 +: 256]),
            .scale_weight_in(scale_weight_in[lane*8 +: 8]),
            .final_acc_sum(core_acc_sum[lane*65 +: 65]),
            .final_lzc(core_lzc[lane*7 +: 7]),
            .final_is_nan(core_nan[lane]),
            .final_is_overflow(core_overflow[lane]),
            .final_valid(core_valid[lane])
        );
    end
endgenerate

assign vector_valid = &core_valid;

reg [LANES*65-1:0] payload_acc_sum;
reg [LANES*7-1:0]  payload_lzc;
reg [LANES-1:0]    payload_nan;
reg [LANES-1:0]    payload_overflow;
reg                 busy;
reg [LANE_W-1:0]    issue_lane;
reg                 pack_valid_d1;
reg [LANE_W-1:0]    pack_lane_d1;

wire signed [64:0] selected_acc_sum;
wire [6:0]         selected_lzc;
wire               selected_nan;
wire               selected_overflow;
wire [31:0]        shared_fp32_out;

assign selected_acc_sum  = payload_acc_sum[issue_lane*65 +: 65];
assign selected_lzc      = payload_lzc[issue_lane*7 +: 7];
assign selected_nan      = payload_nan[issue_lane];
assign selected_overflow = payload_overflow[issue_lane];
assign ready_out         = ~busy & ~pack_valid_d1;

mxfp8_fp32_pack #(
    .INT_W(64),
    .COUNT_W(7),
    .COMMON_EXP(STREAM_COMMON_EXP)
) u_shared_fp32_pack (
    .clk(clk),
    .rst_n(rst_n),
    .is_nan(selected_nan),
    .is_overflow(selected_overflow),
    .acc_sum(selected_acc_sum),
    .leading_zero_count(selected_lzc),
    .fp32_out(shared_fp32_out)
);

always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        payload_acc_sum <= {(LANES*65){1'b0}};
        payload_lzc <= {(LANES*7){1'b0}};
        payload_nan <= {LANES{1'b0}};
        payload_overflow <= {LANES{1'b0}};
        busy <= 1'b0;
        issue_lane <= {LANE_W{1'b0}};
        pack_valid_d1 <= 1'b0;
        pack_lane_d1 <= {LANE_W{1'b0}};
        data_out <= {(LANES*32){1'b0}};
        valid_out <= 1'b0;
        request_overflow <= 1'b0;
    end else begin
        valid_out <= 1'b0;
        pack_valid_d1 <= busy;

        if (vector_valid) begin
            if (ready_out) begin
                payload_acc_sum <= core_acc_sum;
                payload_lzc <= core_lzc;
                payload_nan <= core_nan;
                payload_overflow <= core_overflow;
                busy <= 1'b1;
                issue_lane <= {LANE_W{1'b0}};
            end else begin
                request_overflow <= 1'b1;
            end
        end

        if (busy) begin
            pack_lane_d1 <= issue_lane;
            if (issue_lane == LANES-1) begin
                busy <= 1'b0;
            end else begin
                issue_lane <= issue_lane + {{(LANE_W-1){1'b0}}, 1'b1};
            end
        end

        if (pack_valid_d1) begin
            data_out[pack_lane_d1*32 +: 32] <= shared_fp32_out;
            if (pack_lane_d1 == LANES-1)
                valid_out <= 1'b1;
        end
    end
end

endmodule
