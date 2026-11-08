// Four independent 4-lane MXFP8 matrix-execution arrays.
//
// This module contains arithmetic only.  Activation and weight reuse buffers
// live in the parent module.  Input data, scales, valid_in and last_in must
// already be aligned when they reach this module.  The same weight entry is
// broadcast to all four arrays; each array receives its own activation row.
module mxfp8_4mxe #(
    parameter NUM_MXE = 4,
    parameter MXE_LANES = 4
) (
    input  wire                              clk,
    input  wire                              rst_n,
    input  wire                              valid_in,
    input  wire                              last_in,

    input  wire [NUM_MXE*32*8-1:0]           activation_in,
    input  wire [NUM_MXE*8-1:0]              scale_activation_in,
    input  wire [MXE_LANES*32*8-1:0]         weight_in,
    input  wire [MXE_LANES*8-1:0]            scale_weight_in,

    input  wire                              result_fmt,

    output wire [NUM_MXE*MXE_LANES*32-1:0]   data_out,
    output wire [NUM_MXE-1:0]                valid_out,
    output wire [NUM_MXE*MXE_LANES*65-1:0]   acc65_sum_out,
    output wire [NUM_MXE*MXE_LANES-1:0]      acc65_is_nan,
    output wire [NUM_MXE*MXE_LANES-1:0]      acc65_is_overflow,
    output wire                              acc65_valid_out
);

    localparam DATA_W  = 32 * 8;
    localparam SCALE_W = 8;

    initial begin
        if (NUM_MXE != 4 || MXE_LANES != 4) begin
            $display("ERROR: mxfp8_4mxe requires NUM_MXE=4 and MXE_LANES=4");
            $finish;
        end
    end

    wire [NUM_MXE-1:0] acc65_valid_lanes;
    assign acc65_valid_out = &acc65_valid_lanes;

    genvar mxe;
    generate
        for (mxe = 0; mxe < NUM_MXE; mxe = mxe + 1) begin : g_mxe
            mxfp8_array_fp32 #(
                .LANES(MXE_LANES)
            ) u_array_fp32 (
                .clk(clk),
                .rst_n(rst_n),
                .valid_in(valid_in),
                .last_in(last_in),
                .result_fmt(result_fmt),
                .data_in(activation_in[mxe*DATA_W +: DATA_W]),
                .scale_data_in(scale_activation_in[mxe*SCALE_W +: SCALE_W]),
                .weight_in(weight_in),
                .scale_weight_in(scale_weight_in),
                .data_out(data_out[mxe*MXE_LANES*32 +: MXE_LANES*32]),
                .lane_valid_out(),
                .valid_out(valid_out[mxe]),
                .acc65_sum_out(acc65_sum_out[mxe*MXE_LANES*65 +: MXE_LANES*65]),
                .acc65_is_nan(acc65_is_nan[mxe*MXE_LANES +: MXE_LANES]),
                .acc65_is_overflow(acc65_is_overflow[mxe*MXE_LANES +: MXE_LANES]),
                .acc65_valid_out(acc65_valid_lanes[mxe])
            );
        end
    endgenerate

endmodule
