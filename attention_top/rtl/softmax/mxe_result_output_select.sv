// Matrix-command-stable selection at the MXE tile output boundary.
// The existing FP32 tile bus is passed through without re-encoding.  The
// parallel ACC65->FX16 path has one registered conversion stage.
module mxe_result_output_select #(
    parameter LANES = 16
) (
    input  wire                   clk,
    input  wire                   rst_n,

    input  wire                   cmd_valid,
    output wire                   cmd_ready,
    input  wire                   cfg_result_fmt, // 0: FP32, 1: Softmax FX16

    // FX16-mode accumulator input.  Lane index is row*4+column.
    input  wire                   acc_valid_in,
    input  wire [LANES*65-1:0]    acc_sum_in,
    input  wire [LANES-1:0]       acc_is_nan,
    input  wire [LANES-1:0]       acc_is_overflow,
    input  wire [4:0]             acc_row_group_in,
    input  wire [4:0]             acc_col_tile_in,
    input  wire [3:0]             acc_row_valid_in,
    input  wire [3:0]             acc_col_valid_in,
    input  wire                   acc_last_in,

    // Existing FP32 tile input.  This bus is deliberately not re-packed.
    input  wire                   fp32_valid_in,
    input  wire [511:0]           fp32_data_in,
    input  wire [4:0]             fp32_row_group_in,
    input  wire [4:0]             fp32_col_tile_in,
    input  wire [3:0]             fp32_row_valid_in,
    input  wire [3:0]             fp32_col_valid_in,
    input  wire                   fp32_last_in,

    output wire                   result_valid,
    output wire                   result_fmt,
    output wire [511:0]           result_data,
    output wire [4:0]             result_row_group,
    output wire [4:0]             result_col_tile,
    output wire [3:0]             result_row_valid,
    output wire [3:0]             result_col_valid,
    output wire                   result_last,
    output wire                   result_error,
    output wire [LANES-1:0]       result_error_mask,
    output wire [1:0]             result_error_code,

    output reg                    busy,
    output reg                    output_drain_done,
    output reg                    error_format_switch,
    output reg                    error_result_format
);
    localparam RESULT_FP32 = 1'b0;
    localparam RESULT_SOFTMAX_FX16 = 1'b1;

    reg result_mode;
    assign cmd_ready = !busy;

    wire [LANES*16-1:0] fx16_comb;
    wire [LANES*2-1:0]  fx16_error_comb;
    genvar lane;
    generate
        for (lane = 0; lane < LANES; lane = lane + 1) begin : g_fx16
            acc65_to_softmax_fx16 u_convert (
                .acc_sum(acc_sum_in[lane*65 +: 65]),
                .acc_is_nan(acc_is_nan[lane]),
                .acc_is_overflow(acc_is_overflow[lane]),
                .fx16(fx16_comb[lane*16 +: 16]),
                .convert_error(fx16_error_comb[lane*2 +: 2])
            );
        end
    endgenerate

    reg                   fx_valid;
    reg [LANES*16-1:0]    fx_data;
    reg [LANES*2-1:0]     fx_error;
    reg [4:0]             fx_row_group;
    reg [4:0]             fx_col_tile;
    reg [3:0]             fx_row_valid;
    reg [3:0]             fx_col_valid;
    reg                   fx_last;

    wire fx_accept = busy && (result_mode == RESULT_SOFTMAX_FX16) && acc_valid_in;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            fx_valid     <= 1'b0;
            fx_data      <= {LANES*16{1'b0}};
            fx_error     <= {LANES*2{1'b0}};
            fx_row_group <= 5'd0;
            fx_col_tile  <= 5'd0;
            fx_row_valid <= 4'd0;
            fx_col_valid <= 4'd0;
            fx_last      <= 1'b0;
        end else begin
            fx_valid <= fx_accept;
            if (fx_accept) begin
                fx_data      <= fx16_comb;
                fx_error     <= fx16_error_comb;
                fx_row_group <= acc_row_group_in;
                fx_col_tile  <= acc_col_tile_in;
                fx_row_valid <= acc_row_valid_in;
                fx_col_valid <= acc_col_valid_in;
                fx_last      <= acc_last_in;
            end
        end
    end

    wire fp32_result_valid = busy && (result_mode == RESULT_FP32) && fp32_valid_in;
    assign result_valid     = (result_mode == RESULT_FP32) ? fp32_result_valid : fx_valid;
    assign result_fmt       = result_mode;
    assign result_data      = (result_mode == RESULT_FP32)
                            ? fp32_data_in
                            : {{(512-LANES*16){1'b0}}, fx_data};
    assign result_row_group = (result_mode == RESULT_FP32) ? fp32_row_group_in : fx_row_group;
    assign result_col_tile  = (result_mode == RESULT_FP32) ? fp32_col_tile_in : fx_col_tile;
    assign result_row_valid = (result_mode == RESULT_FP32) ? fp32_row_valid_in : fx_row_valid;
    assign result_col_valid = (result_mode == RESULT_FP32) ? fp32_col_valid_in : fx_col_valid;
    assign result_last      = (result_mode == RESULT_FP32) ? fp32_last_in : fx_last;

    reg [LANES-1:0] fx_error_mask;
    reg [1:0]       fx_error_code;
    integer i;
    always @* begin
        fx_error_mask = {LANES{1'b0}};
        fx_error_code = 2'd0;
        for (i = 0; i < LANES; i = i + 1) begin
            if (fx_error[i*2 +: 2] != 0) begin
                fx_error_mask[i] = 1'b1;
                if (fx_error_code == 0)
                    fx_error_code = fx_error[i*2 +: 2];
            end
        end
    end
    assign result_error      = (result_mode == RESULT_SOFTMAX_FX16) && (|fx_error_mask);
    assign result_error_mask = (result_mode == RESULT_SOFTMAX_FX16) ? fx_error_mask : {LANES{1'b0}};
    assign result_error_code = (result_mode == RESULT_SOFTMAX_FX16) ? fx_error_code : 2'd0;

    // A command remains busy through its last output tile.  A new mode is
    // accepted only after that drain point; requests while busy are rejected.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            result_mode         <= RESULT_FP32;
            busy                <= 1'b0;
            output_drain_done   <= 1'b0;
            error_format_switch <= 1'b0;
            error_result_format <= 1'b0;
        end else begin
            output_drain_done <= 1'b0;
            // valid may legally remain asserted while ready is low.  Only an
            // accepted command changes the matrix-stable output mode.
            if (cmd_valid && cmd_ready) begin
                result_mode <= cfg_result_fmt;
                busy        <= 1'b1;
            end

            if ((busy && (result_mode == RESULT_FP32) && fp32_valid_in && fp32_last_in) ||
                (fx_valid && fx_last)) begin
                busy              <= 1'b0;
                output_drain_done <= 1'b1;
            end

            if (busy && (result_mode == RESULT_FP32) && acc_valid_in)
                error_result_format <= 1'b1;
            if (busy && (result_mode == RESULT_SOFTMAX_FX16) && fp32_valid_in)
                error_result_format <= 1'b1;
            if (!busy && (acc_valid_in || fp32_valid_in))
                error_result_format <= 1'b1;
        end
    end

    initial begin
        if (LANES != 16) begin
            $display("ERROR: S1 tile output selection requires 16 lanes");
            $finish;
        end
    end
endmodule
