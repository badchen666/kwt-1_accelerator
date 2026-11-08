`timescale 1ns/1ps
// Four-row, eight-lane LayerNorm numeric core and 512-byte row workspace.
// Online input pass: write X and accumulate SUM_X/SUM_X2 in each accepted beat.
// VAR_CORRECT/ADD: exact correction in two beats per row using the frozen mean;
// RSQRT: four rows serialized through one exact integer unit;
// PASS2: two-stage II=1 normalize/affine pipeline and in-place Y overwrite.
module ln_fx16_three_pass (
    input  wire         clk,
    input  wire         rst_n,

    input  wire         param_valid,
    output wire         param_ready,
    input  wire [4:0]   param_ln_id,
    input  wire [5:0]   param_index,
    input  wire [15:0]  param_gamma,
    input  wire [15:0]  param_beta,
    input  wire         param_last,

    input  wire         group_valid,
    output wire         group_ready,
    input  wire [4:0]   group_ln_id,
    input  wire [4:0]   group_row_group,
    input  wire [3:0]   group_row_valid,
    input  wire         group_dst_bank,

    input  wire         in_valid,
    output wire         in_ready,
    input  wire [127:0] in_data,
    input  wire [7:0]   in_valid_mask,
    input  wire [4:0]   in_row_group,
    input  wire [4:0]   in_pair_index,
    input  wire         in_last,

    output wire         y_valid,
    input  wire         y_ready,
    output reg  [127:0] y_data,
    output wire [7:0]   y_valid_mask,
    output wire [4:0]   y_pair_index,
    output wire [4:0]   y_row_group,
    output wire         y_last,

    output reg          done_valid,
    output wire [4:0]   done_row_group,
    output wire         busy,
    output wire [63:0]  mean_data,
    output wire [63:0]  stat_rsqrt,
    output wire [3:0]   stat_constant,
    // Four rows × two independent 32-element MXFP8 blocks × 17-bit max-abs.
    output wire [135:0] block_max_abs,
    output wire [11:0]  error_code,
    output reg          protocol_error
);
    localparam [3:0] IDLE=0, LOAD=1, VAR_CORRECT=2, VAR_CORRECT_ADD=3,
                     RSQRT=4, PASS2=5, DONE=6;
    localparam [2:0] ERR_OK=0, ERR_PROTOCOL=1, ERR_NORMALIZED=3,
                     ERR_OUTPUT=4, ERR_RSQRT=5, ERR_INTERNAL=6;

    reg [3:0] state;
    reg [4:0] active_ln_id, active_group;
    reg [3:0] active_row_valid;
    reg active_dst_bank;
    reg [4:0] pair_index;
    reg [5:0] expected_param_index;
    reg [4:0] expected_pair_index;
    reg params_loaded;
    reg param_loading;

    reg signed [15:0] gamma_mem [0:63];
    reg signed [15:0] beta_mem [0:63];
    reg [127:0] row_mem [0:31];

    reg signed [21:0] sum_acc [0:3];
    reg signed [15:0] mean_reg [0:3];
    reg [37:0] square_acc [0:3];
    reg [35:0] variance_reg [0:3];
    reg [1:0] variance_row;
    reg constant_reg [0:3];
    reg [15:0] reciprocal_reg [0:3];
    reg [16:0] max_abs_reg [0:7];
    reg [2:0] error_reg [0:3];
    reg [2:0] rsqrt_row;
    reg rsqrt_started;
    reg rsqrt_start;

    // PASS2 is a two-stage pipeline with one-pair-per-cycle sustained throughput.
    reg signed [15:0] normalized_pipe [0:7];
    reg [4:0] pipe_pair_index;
    reg pipe_valid;
    reg source_valid;

    // During LOAD, statistics consume the accepted input beat directly rather
    // than the previous RAM contents. Later passes read the stored pairs.
    wire [127:0] current_pair = state == LOAD ? in_data : row_mem[pair_index];
    wire pipe_ready = !pipe_valid || y_ready;
    wire stage1_accept = state == PASS2 && source_valid && pipe_ready;
    wire pass2_accept = state == PASS2 && pipe_valid && y_ready;

    function automatic signed [15:0] rne_mean;
        input signed [21:0] value;
        reg sign;
        reg [21:0] magnitude;
        reg [21:0] quotient;
        reg [5:0] remainder;
        begin
            sign = value < 0;
            magnitude = sign ? -value : value;
            quotient = magnitude >> 6;
            remainder = magnitude[5:0];
            if (remainder > 6'd32 || (remainder == 6'd32 && quotient[0]))
                quotient = quotient + 1'b1;
            rne_mean = sign ? -$signed(quotient[15:0]) : $signed(quotient[15:0]);
        end
    endfunction

    function automatic [35:0] make_variance;
        input [37:0] square_sum;
        reg [41:0] shifted;
        reg [35:0] quotient;
        reg [5:0] remainder;
        begin
            shifted = square_sum << 4;
            quotient = shifted[41:6];
            remainder = shifted[5:0];
            if (remainder > 6'd32 || (remainder == 6'd32 && quotient[0]))
                quotient = quotient + 1'b1;
            make_variance = quotient + 36'd67;
        end
    endfunction

    function automatic signed [23:0] rne_normalized_wide;
        input signed [33:0] value;
        reg sign;
        reg [33:0] magnitude;
        reg [33:0] quotient;
        reg [8:0] remainder;
        begin
            sign = value < 0;
            magnitude = sign ? -value : value;
            quotient = magnitude >> 9;
            remainder = magnitude[8:0];
            if (remainder > 9'd256 || (remainder == 9'd256 && quotient[0]))
                quotient = quotient + 1'b1;
            rne_normalized_wide = sign ? -$signed(quotient[23:0]) : $signed(quotient[23:0]);
        end
    endfunction

    function automatic signed [23:0] rne_output_wide;
        input signed [32:0] value;
        reg sign;
        reg [32:0] magnitude;
        reg [32:0] quotient;
        reg [13:0] remainder;
        begin
            sign = value < 0;
            magnitude = sign ? -value : value;
            quotient = magnitude >> 14;
            remainder = magnitude[13:0];
            if (remainder > 14'd8192 || (remainder == 14'd8192 && quotient[0]))
                quotient = quotient + 1'b1;
            rne_output_wide = sign ? -$signed(quotient[23:0]) : $signed(quotient[23:0]);
        end
    endfunction

    reg signed [21:0] sum_next [0:3];
    reg [37:0] square_next [0:3];
    reg signed [16:0] centered [0:7];
    reg [31:0] element_square [0:7];
    reg signed [15:0] x_element [0:7];
    integer row;
    integer lane;
    always @* begin
        for (row = 0; row < 4; row = row + 1) begin
            sum_next[row] = sum_acc[row];
            square_next[row] = square_acc[row];
            for (lane = 0; lane < 2; lane = lane + 1) begin
                x_element[row*2+lane] = $signed(current_pair[row*32+lane*16 +: 16]);
                centered[row*2+lane] = $signed({x_element[row*2+lane][15], x_element[row*2+lane]})
                                     - $signed({mean_reg[row][15], mean_reg[row]});
                element_square[row*2+lane] = x_element[row*2+lane] * x_element[row*2+lane];
                sum_next[row] = sum_next[row] + {{6{x_element[row*2+lane][15]}}, x_element[row*2+lane]};
                square_next[row] = square_next[row] + {6'd0, element_square[row*2+lane]};
            end
        end
    end

    // Exact correction for the rounded mean, split into two cycles per row:
    // A: base = SUM_X2 - 2*M*SUM_X and M^2;
    // B: SUMSQ = base + 64*M^2, followed by the frozen variance rounding.
    reg signed [37:0] correction_mean_sum;
    reg signed [31:0] correction_mean_square;
    reg signed [39:0] correction_base;
    reg signed [39:0] correction_base_reg;
    reg signed [31:0] correction_mean_square_reg;
    reg signed [39:0] correction_sum;
    always @* begin
        correction_mean_sum = mean_reg[variance_row] * sum_acc[variance_row];
        correction_mean_square = mean_reg[variance_row] * mean_reg[variance_row];
        correction_base = $signed({2'd0, square_acc[variance_row]})
                        - $signed({correction_mean_sum[37], correction_mean_sum, 1'b0});
        correction_sum = correction_base_reg
                       + $signed({2'd0, correction_mean_square_reg, 6'b0});
    end
    wire correction_range_error = correction_sum < 0 || (|correction_sum[39:38]);
    wire [35:0] correction_variance = make_variance(correction_sum[37:0]);

    reg [2:0] norm_error [0:3];
    reg [2:0] pass2_error [0:3];
    reg signed [33:0] norm_product;
    reg signed [23:0] normalized_wide;
    reg signed [15:0] normalized_lane [0:7];
    reg signed [31:0] affine_product;
    reg signed [32:0] affine_sum;
    reg signed [23:0] output_wide;
    reg signed [15:0] output_element;
    reg [16:0] y_magnitude [0:7];
    reg [16:0] block_max_next [0:7];
    reg [5:0] param_column;
    reg [2:0] block_index;
    always @* begin
        y_data = 128'd0;
        for (row = 0; row < 4; row = row + 1) begin
            norm_error[row] = ERR_OK;
            pass2_error[row] = ERR_OK;
            block_max_next[row*2] = max_abs_reg[row*2];
            block_max_next[row*2+1] = max_abs_reg[row*2+1];
            for (lane = 0; lane < 2; lane = lane + 1) begin
                block_index = {row[1:0], 1'b0} + {2'd0, (pipe_pair_index >= 5'd16)};
                y_magnitude[row*2+lane] = 17'd0;
                param_column = {pipe_pair_index, 1'b0} + {5'd0, lane[0]};
                norm_product = centered[row*2+lane] * $signed({1'b0, reciprocal_reg[row]});
                normalized_wide = rne_normalized_wide(norm_product);
                normalized_lane[row*2+lane] = active_row_valid[row] ? normalized_wide[15:0] : 16'sd0;
                affine_product = normalized_pipe[row*2+lane] * gamma_mem[param_column];
                affine_sum = {affine_product[31], affine_product}
                           + {{5{beta_mem[param_column][15]}}, beta_mem[param_column], 12'b0};
                output_wide = rne_output_wide(affine_sum);
                output_element = output_wide[15:0];
                if (output_element[15])
                    y_magnitude[row*2+lane] = -$signed({output_element[15], output_element});
                else
                    y_magnitude[row*2+lane] = {1'b0, output_element};
                if (active_row_valid[row]) begin
                    y_data[row*32+lane*16 +: 16] = output_element;
                    if (normalized_wide < -24'sd32768 || normalized_wide > 24'sd32767)
                        norm_error[row] = ERR_NORMALIZED;
                    if (output_wide < -24'sd32768 || output_wide > 24'sd32767)
                        pass2_error[row] = ERR_OUTPUT;
                    if (y_magnitude[row*2+lane] > block_max_next[block_index])
                        block_max_next[block_index] = y_magnitude[row*2+lane];
                end
            end
        end
    end

    wire [35:0] selected_variance = rsqrt_row < 3'd4 ? variance_reg[rsqrt_row[1:0]] : 36'd0;
    wire selected_constant = rsqrt_row < 3'd4 ? constant_reg[rsqrt_row[1:0]] : 1'b0;
    wire rsqrt_busy;
    wire rsqrt_done;
    wire [15:0] rsqrt_result;
    wire rsqrt_range_error;
    ln_fx16_rsqrt u_rsqrt (
        .clk(clk), .rst_n(rst_n), .start(rsqrt_start),
        .variance(selected_variance), .constant_row(selected_constant),
        .busy(rsqrt_busy), .done(rsqrt_done), .reciprocal(rsqrt_result),
        .range_error(rsqrt_range_error)
    );

    assign param_ready = state == IDLE;
    assign group_ready = state == IDLE && params_loaded;
    assign in_ready = state == LOAD;
    assign y_valid = state == PASS2 && pipe_valid;
    assign y_pair_index = pipe_pair_index;
    assign y_row_group = active_group;
    assign y_last = pipe_pair_index == 5'd31;
    assign done_row_group = active_group;
    assign busy = state != IDLE;

    genvar output_row;
    generate
        for (output_row = 0; output_row < 4; output_row = output_row + 1) begin : g_outputs
            assign mean_data[output_row*16 +: 16] = mean_reg[output_row];
            assign stat_rsqrt[output_row*16 +: 16] = reciprocal_reg[output_row];
            assign stat_constant[output_row] = constant_reg[output_row];
            assign block_max_abs[output_row*34 +: 17] = max_abs_reg[output_row*2];
            assign block_max_abs[output_row*34+17 +: 17] = max_abs_reg[output_row*2+1];
            assign error_code[output_row*3 +: 3] = error_reg[output_row];
            assign y_valid_mask[output_row*2] = active_row_valid[output_row];
            assign y_valid_mask[output_row*2+1] = active_row_valid[output_row];
        end
    endgenerate

    integer reset_row;
    integer reset_block;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= IDLE;
            active_ln_id <= 5'd0;
            active_group <= 5'd0;
            active_row_valid <= 4'd0;
            active_dst_bank <= 1'b0;
            pair_index <= 5'd0;
            pipe_pair_index <= 5'd0;
            pipe_valid <= 1'b0;
            source_valid <= 1'b0;
            correction_base_reg <= 40'sd0;
            correction_mean_square_reg <= 32'sd0;
            expected_param_index <= 6'd0;
            expected_pair_index <= 5'd0;
            params_loaded <= 1'b0;
            param_loading <= 1'b0;
            rsqrt_row <= 3'd0;
            rsqrt_started <= 1'b0;
            rsqrt_start <= 1'b0;
            variance_row <= 2'd0;
            done_valid <= 1'b0;
            protocol_error <= 1'b0;
            for (reset_row = 0; reset_row < 4; reset_row = reset_row + 1) begin
                sum_acc[reset_row] <= 22'sd0;
                mean_reg[reset_row] <= 16'sd0;
                square_acc[reset_row] <= 38'd0;
                variance_reg[reset_row] <= 36'd0;
                constant_reg[reset_row] <= 1'b0;
                reciprocal_reg[reset_row] <= 16'd0;
                error_reg[reset_row] <= ERR_OK;
            end
            for (reset_block = 0; reset_block < 8; reset_block = reset_block + 1) begin
                max_abs_reg[reset_block] <= 17'd0;
                normalized_pipe[reset_block] <= 16'sd0;
            end
        end else begin
            done_valid <= 1'b0;
            rsqrt_start <= 1'b0;
            case (state)
                IDLE: begin
                    if (param_valid && param_ready) begin
                        if (param_index != expected_param_index ||
                            param_last != (param_index == 6'd63))
                            protocol_error <= 1'b1;
                        gamma_mem[param_index] <= $signed(param_gamma);
                        beta_mem[param_index] <= $signed(param_beta);
                        active_ln_id <= param_ln_id;
                        param_loading <= 1'b1;
                        expected_param_index <= param_index + 1'b1;
                        if (param_last) begin
                            params_loaded <= 1'b1;
                            param_loading <= 1'b0;
                            expected_param_index <= 6'd0;
                        end
                    end
                    if (group_valid && group_ready) begin
                        if (group_ln_id != active_ln_id)
                            protocol_error <= 1'b1;
                        active_group <= group_row_group;
                        active_row_valid <= group_row_valid;
                        active_dst_bank <= group_dst_bank;
                        expected_pair_index <= 5'd0;
                        pair_index <= 5'd0;
                        params_loaded <= 1'b0;
                        for (reset_row = 0; reset_row < 4; reset_row = reset_row + 1) begin
                            error_reg[reset_row] <= ERR_OK;
                            sum_acc[reset_row] <= 22'sd0;
                            square_acc[reset_row] <= 38'd0;
                        end
                        state <= LOAD;
                    end
                end
                LOAD: begin
                    if (in_valid && in_ready) begin
                        if (in_pair_index != expected_pair_index ||
                            in_row_group != active_group || in_last != (in_pair_index == 5'd31) ||
                            in_valid_mask != {{2{active_row_valid[3]}}, {2{active_row_valid[2]}},
                                              {2{active_row_valid[1]}}, {2{active_row_valid[0]}}}) begin
                            protocol_error <= 1'b1;
                            error_reg[0] <= ERR_PROTOCOL;
                            state <= DONE;
                        end else begin
                            row_mem[in_pair_index] <= in_data;
                            expected_pair_index <= in_pair_index + 5'd1;
                            // Online statistics: both sums consume exactly the
                            // same accepted S16.F11 values written to row_mem.
                            for (reset_row = 0; reset_row < 4; reset_row = reset_row + 1) begin
                                sum_acc[reset_row] <= sum_next[reset_row];
                                square_acc[reset_row] <= square_next[reset_row];
                                if (in_last)
                                    mean_reg[reset_row] <= rne_mean(sum_next[reset_row]);
                            end
                            if (in_last) begin
                                pair_index <= 5'd0;
                                variance_row <= 2'd0;
                                for (reset_row = 0; reset_row < 4; reset_row = reset_row + 1) begin
                                    reciprocal_reg[reset_row] <= 16'd0;
                                    constant_reg[reset_row] <= 1'b0;
                                end
                                for (reset_block = 0; reset_block < 8; reset_block = reset_block + 1)
                                    max_abs_reg[reset_block] <= 17'd0;
                                state <= VAR_CORRECT;
                            end
                        end
                    end
                end
                VAR_CORRECT: begin
                    correction_base_reg <= correction_base;
                    correction_mean_square_reg <= correction_mean_square;
                    state <= VAR_CORRECT_ADD;
                end
                VAR_CORRECT_ADD: begin
                    if (correction_range_error) begin
                        error_reg[variance_row] <= ERR_INTERNAL;
                        state <= DONE;
                    end else begin
                        variance_reg[variance_row] <= correction_variance;
                        constant_reg[variance_row] <= correction_sum == 0;
                        if (variance_row == 2'd3) begin
                            rsqrt_row <= 3'd0;
                            rsqrt_started <= 1'b0;
                            state <= RSQRT;
                        end else begin
                            variance_row <= variance_row + 2'd1;
                            state <= VAR_CORRECT;
                        end
                    end
                end
                RSQRT: begin
                    if (!rsqrt_started) begin
                        if (rsqrt_row == 3'd4) begin
                            pair_index <= 5'd0;
                            pipe_pair_index <= 5'd0;
                            pipe_valid <= 1'b0;
                            source_valid <= 1'b1;
                            state <= PASS2;
                        end else if (!active_row_valid[rsqrt_row[1:0]] || constant_reg[rsqrt_row[1:0]]) begin
                            reciprocal_reg[rsqrt_row[1:0]] <= 16'd0;
                            rsqrt_row <= rsqrt_row + 1'b1;
                        end else begin
                            rsqrt_start <= 1'b1;
                            rsqrt_started <= 1'b1;
                        end
                    end else if (rsqrt_done) begin
                        reciprocal_reg[rsqrt_row[1:0]] <= rsqrt_result;
                        rsqrt_started <= 1'b0;
                        if (rsqrt_range_error) begin
                            error_reg[rsqrt_row[1:0]] <= ERR_RSQRT;
                            state <= DONE;
                        end else rsqrt_row <= rsqrt_row + 1'b1;
                    end
                end
                PASS2: begin
                    // An earlier-pair affine error has priority over a later-pair
                    // normalization error in the overlapped pipeline.
                    if (pass2_accept &&
                        (|pass2_error[0] || |pass2_error[1] || |pass2_error[2] || |pass2_error[3])) begin
                        for (reset_row = 0; reset_row < 4; reset_row = reset_row + 1)
                            if (pass2_error[reset_row] != ERR_OK)
                                error_reg[reset_row] <= pass2_error[reset_row];
                        pipe_valid <= 1'b0;
                        source_valid <= 1'b0;
                        state <= DONE;
                    end else if (stage1_accept &&
                                 (|norm_error[0] || |norm_error[1] || |norm_error[2] || |norm_error[3])) begin
                        for (reset_row = 0; reset_row < 4; reset_row = reset_row + 1)
                            if (norm_error[reset_row] != ERR_OK)
                                error_reg[reset_row] <= norm_error[reset_row];
                        pipe_valid <= 1'b0;
                        source_valid <= 1'b0;
                        state <= DONE;
                    end else begin
                        if (pass2_accept) begin
                            row_mem[pipe_pair_index] <= y_data;
                            for (reset_row = 0; reset_row < 4; reset_row = reset_row + 1) begin
                                if (pipe_pair_index < 5'd16)
                                    max_abs_reg[reset_row*2] <= block_max_next[reset_row*2];
                                else
                                    max_abs_reg[reset_row*2+1] <= block_max_next[reset_row*2+1];
                            end
                            if (pipe_pair_index == 5'd31) begin
                                pipe_valid <= 1'b0;
                                source_valid <= 1'b0;
                                state <= DONE;
                            end
                        end
                        // Advance both stages only when the output register is
                        // empty or is consumed. This preserves one pair/cycle II
                        // and keeps every output stable during backpressure.
                        if (pipe_ready && !(pass2_accept && pipe_pair_index == 5'd31)) begin
                            pipe_valid <= source_valid;
                            if (source_valid) begin
                                pipe_pair_index <= pair_index;
                                for (reset_row = 0; reset_row < 8; reset_row = reset_row + 1)
                                    normalized_pipe[reset_row] <= normalized_lane[reset_row];
                                if (pair_index == 5'd31)
                                    source_valid <= 1'b0;
                                else
                                    pair_index <= pair_index + 1'b1;
                            end
                        end
                    end
                end
                DONE: begin
                    pipe_valid <= 1'b0;
                    source_valid <= 1'b0;
                    done_valid <= 1'b1;
                    state <= IDLE;
                end
                default: begin
                    error_reg[0] <= ERR_INTERNAL;
                    state <= DONE;
                end
            endcase
        end
    end

    wire unused_status = active_dst_bank ^ param_loading ^ rsqrt_busy;
endmodule
