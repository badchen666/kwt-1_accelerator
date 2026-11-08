// S2: 8-way exp/sum, one shared 4-lane reciprocal context, 128-entry Exp FIFO,
// 8-way normalization and two probability block buffers.
module attention_softmax_s2_core (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          normalize_allow,
    input  wire          s_valid,
    output wire          s_ready,
    input  wire [127:0]  s_data,
    input  wire [7:0]    s_valid_mask,
    input  wire [4:0]    s_row_group,
    input  wire [5:0]    s_pair_index,
    input  wire          s_last,
    input  wire [63:0]   s_row_max,
    output wire          block_valid,
    input  wire          block_ready,
    output wire [2047:0] block_probabilities,
    output wire [2047:0] block_packer_probabilities,
    output wire [63:0]   block_maxima,
    output wire [4:0]    block_row_group,
    output wire [1:0]    block_index,
    output wire [3:0]    block_row_valid,
    output wire          block_last,
    output wire [8:0]    exp_fifo_occupancy,
    output wire          busy,
    output reg           exp_error_sticky,
    output reg           normalize_error_sticky,
    output reg           reciprocal_error_sticky,
    output wire          exp_fifo_overflow,
    output wire          exp_fifo_underflow,
    output wire          exp_fifo_protocol_error,
    output wire          block_protocol_error,
    output wire [4:0]    debug_stall_events
);
    // Exp pipeline and 25-entry denominator descriptor queue.
    wire exp_pipe_ready, exp_valid, exp_ready;
    wire [127:0] exp_data;
    wire [7:0] exp_valid_mask, exp_error_mask;
    wire [4:0] exp_row_group;
    wire [5:0] exp_pair_index;
    wire exp_last;
    softmax_exp8_pipe u_exp8 (
        .clk(clk), .rst_n(rst_n), .s_valid(s_valid), .s_ready(exp_pipe_ready),
        .s_data(s_data), .s_valid_mask(s_valid_mask), .s_row_group(s_row_group),
        .s_pair_index(s_pair_index), .s_last(s_last), .s_row_max(s_row_max),
        .exp_valid(exp_valid), .exp_ready(exp_ready), .exp_data(exp_data),
        .exp_valid_mask(exp_valid_mask), .exp_row_group(exp_row_group),
        .exp_pair_index(exp_pair_index), .exp_last(exp_last),
        .exp_error_mask(exp_error_mask)
    );
    assign s_ready = exp_pipe_ready;

    wire [87:0] pair_sums;
    wire [87:0] sum_after;
    reg [87:0] sum_acc;
    genvar sum_row;
    generate
        for (sum_row = 0; sum_row < 4; sum_row = sum_row + 1) begin : g_sums
            wire [16:0] even_value = exp_valid_mask[sum_row*2] ?
                {1'b0, exp_data[(sum_row*2)*16 +: 16]} : 17'd0;
            wire [16:0] odd_value = exp_valid_mask[sum_row*2+1] ?
                {1'b0, exp_data[(sum_row*2+1)*16 +: 16]} : 17'd0;
            assign pair_sums[sum_row*22 +: 22] = {5'd0, even_value + odd_value};
            assign sum_after[sum_row*22 +: 22] = sum_acc[sum_row*22 +: 22] +
                                                 pair_sums[sum_row*22 +: 22];
        end
    endgenerate

    reg [96:0] den_mem [0:24];
    reg [4:0] den_wr_ptr, den_rd_ptr, den_count;
    reg [3:0] group_row_valid;
    wire exp_fire = exp_valid && exp_ready;
    wire den_push = exp_fire && exp_last;
    wire [96:0] den_head = den_mem[den_rd_ptr];
    wire [4:0] den_head_group = den_head[96:92];
    wire den_pop;

    // One reciprocal context is shared by all row groups. It is released when
    // normalization starts; the active normalizer retains its own copy of all
    // four reciprocals while the divider begins the next group.
    reg ctx_busy, ctx_done;
    reg [4:0] ctx_group;
    reg [155:0] ctx_reciprocals;
    wire recip_done, recip_busy;
    wire [155:0] recip_values;
    wire recip_error;
    wire fifo_out_valid;
    wire [5:0] fifo_out_pair_index;
    wire [4:0] fifo_out_row_group;
    wire norm_fire;
    wire ctx_release = norm_fire && fifo_out_pair_index == 0;
    wire recip_start = den_count != 0 && !recip_busy && (!ctx_busy || ctx_release);
    assign den_pop = recip_start;

    softmax_reciprocal_u53_x4 u_recip (
        .clk(clk), .rst_n(rst_n), .start_valid(recip_start),
        .start_row_valid(den_head[91:88]), .start_denominators(den_head[87:0]),
        .busy(recip_busy), .done_valid(recip_done), .done_reciprocals(recip_values),
        .error(recip_error)
    );

    // Normalization readiness and active reciprocal register.
    wire [127:0] fifo_out_data;
    wire [7:0] fifo_out_valid_mask;
    wire fifo_out_last, fifo_out_ready;
    wire norm_in_ready, norm_group_ready;
    reg norm_active;
    reg [4:0] norm_active_group;
    reg [155:0] active_reciprocals;
    // The reciprocal result is usable in its completion cycle. Bypass the
    // context register for both readiness and data to avoid an extra cycle.
    wire [155:0] ctx_visible_reciprocals = recip_done ? recip_values : ctx_reciprocals;
    wire ctx_ready = ctx_busy && (ctx_done || recip_done) &&
                     ctx_group == fifo_out_row_group;
    assign norm_group_ready = (fifo_out_pair_index == 0) ? ctx_ready :
        (norm_active && norm_active_group == fifo_out_row_group);
    wire [155:0] norm_reciprocals = (fifo_out_pair_index == 0) ?
        ctx_visible_reciprocals : active_reciprocals;
    wire norm_in_valid = fifo_out_valid && normalize_allow && norm_group_ready;
    assign fifo_out_ready = norm_in_ready && normalize_allow && norm_group_ready;
    assign norm_fire = norm_in_valid && norm_in_ready;

    wire [8:0] fifo_occupancy;
    wire fifo_in_ready;
    assign exp_ready = fifo_in_ready && (den_count < 5'd25 || !exp_last);
    softmax_exp_fifo128 u_exp_fifo (
        .clk(clk), .rst_n(rst_n), .in_valid(exp_valid),
        .in_ready(fifo_in_ready), .in_data(exp_data), .in_valid_mask(exp_valid_mask),
        .in_row_group(exp_row_group), .in_pair_index(exp_pair_index), .in_last(exp_last),
        .out_valid(fifo_out_valid), .out_ready(fifo_out_ready), .out_data(fifo_out_data),
        .out_valid_mask(fifo_out_valid_mask), .out_row_group(fifo_out_row_group),
        .out_pair_index(fifo_out_pair_index), .out_last(fifo_out_last),
        .occupancy(fifo_occupancy), .overflow(exp_fifo_overflow),
        .underflow(exp_fifo_underflow), .protocol_error(exp_fifo_protocol_error)
    );
    assign exp_fifo_occupancy = fifo_occupancy;

    wire prob_valid, prob_ready, prob_last;
    wire [127:0] prob_data;
    wire [7:0] prob_valid_mask, prob_error_mask;
    wire [4:0] prob_row_group;
    wire [5:0] prob_pair_index;
    softmax_normalize8_pipe u_normalize8 (
        .clk(clk), .rst_n(rst_n), .in_valid(norm_in_valid), .in_ready(norm_in_ready),
        .in_exp(fifo_out_data), .in_reciprocals(norm_reciprocals),
        .in_valid_mask(fifo_out_valid_mask), .in_row_group(fifo_out_row_group),
        .in_pair_index(fifo_out_pair_index), .in_last(fifo_out_last),
        .out_valid(prob_valid), .out_ready(prob_ready), .out_probabilities(prob_data),
        .out_valid_mask(prob_valid_mask), .out_row_group(prob_row_group),
        .out_pair_index(prob_pair_index), .out_last(prob_last),
        .out_error_mask(prob_error_mask)
    );
    softmax_probability_block_buffer u_block_buffer (
        .clk(clk), .rst_n(rst_n), .in_valid(prob_valid), .in_ready(prob_ready),
        .in_probabilities(prob_data), .in_valid_mask(prob_valid_mask),
        .in_row_group(prob_row_group), .in_pair_index(prob_pair_index), .in_last(prob_last),
        .out_valid(block_valid), .out_ready(block_ready), .out_probabilities(block_probabilities),
        .out_packer_probabilities(block_packer_probabilities),
        .out_maxima(block_maxima), .out_row_group(block_row_group),
        .out_block_index(block_index), .out_row_valid(block_row_valid),
        .out_last(block_last), .protocol_error(block_protocol_error)
    );

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sum_acc <= 88'd0;
            group_row_valid <= 4'd0;
            den_wr_ptr <= 5'd0;
            den_rd_ptr <= 5'd0;
            den_count <= 5'd0;
            ctx_busy <= 1'b0;
            ctx_done <= 1'b0;
            ctx_group <= 5'd0;
            ctx_reciprocals <= 156'd0;
            norm_active <= 1'b0;
            norm_active_group <= 5'd0;
            active_reciprocals <= 156'd0;
            exp_error_sticky <= 1'b0;
            normalize_error_sticky <= 1'b0;
            reciprocal_error_sticky <= 1'b0;
        end else begin
            if (exp_fire) begin
                if (exp_pair_index == 0) begin
                    sum_acc <= pair_sums;
                    group_row_valid <= {exp_valid_mask[6], exp_valid_mask[4],
                                        exp_valid_mask[2], exp_valid_mask[0]};
                end else begin
                    sum_acc <= sum_after;
                end
                if (|exp_error_mask) exp_error_sticky <= 1'b1;
            end
            if (den_push)
                den_mem[den_wr_ptr] <= {exp_row_group, group_row_valid, sum_after};
            if (den_push) den_wr_ptr <= (den_wr_ptr == 5'd24) ? 5'd0 : den_wr_ptr + 1'b1;
            if (den_pop) den_rd_ptr <= (den_rd_ptr == 5'd24) ? 5'd0 : den_rd_ptr + 1'b1;
            case ({den_push, den_pop})
                2'b10: den_count <= den_count + 1'b1;
                2'b01: den_count <= den_count - 1'b1;
                default: den_count <= den_count;
            endcase

            if (ctx_release) begin ctx_busy <= 1'b0; ctx_done <= 1'b0; end
            if (recip_done) begin
                ctx_done <= 1'b1;
                ctx_reciprocals <= recip_values;
                if (recip_error) reciprocal_error_sticky <= 1'b1;
            end
            if (recip_start) begin
                ctx_busy <= 1'b1;
                ctx_done <= 1'b0;
                ctx_group <= den_head_group;
            end
            if (norm_fire) begin
                if (fifo_out_pair_index == 0) begin
                    norm_active <= 1'b1;
                    norm_active_group <= fifo_out_row_group;
                    active_reciprocals <= ctx_visible_reciprocals;
                end
                if (fifo_out_last) norm_active <= 1'b0;
            end
            if (prob_valid && prob_ready && |prob_error_mask)
                normalize_error_sticky <= 1'b1;
        end
    end

    assign busy = exp_valid || fifo_occupancy != 0 || den_count != 0 ||
                  recip_busy || ctx_busy || norm_active || prob_valid || block_valid;
    assign debug_stall_events = {
        fifo_out_valid && fifo_out_ready,
        prob_valid && !prob_ready,
        fifo_out_valid && norm_group_ready && !norm_in_ready,
        fifo_out_valid && !norm_group_ready,
        exp_valid && !exp_ready
    };
endmodule
