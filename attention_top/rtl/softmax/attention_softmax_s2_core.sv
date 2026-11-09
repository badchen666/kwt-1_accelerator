// S2: 4-way exp/sum, one shared 2-lane reciprocal context, 128-entry Exp FIFO,
// 4-way normalization and two half-width probability block buffers.
module attention_softmax_s2_core (
    input wire clk, input wire rst_n, input wire normalize_allow,
    input wire s_valid, output wire s_ready, input wire [63:0] s_data,
    input wire [3:0] s_valid_mask, input wire [5:0] s_row_group,
    input wire [5:0] s_pair_index, input wire s_last, input wire [31:0] s_row_max,
    output wire block_valid, input wire block_ready,
    output wire [1023:0] block_probabilities, output wire [1023:0] block_packer_probabilities,
    output wire [31:0] block_maxima, output wire [5:0] block_row_group,
    output wire [1:0] block_index, output wire [1:0] block_row_valid,
    output wire block_last, output wire [8:0] exp_fifo_occupancy, output wire busy,
    output reg exp_error_sticky, output reg normalize_error_sticky,
    output reg reciprocal_error_sticky, output wire exp_fifo_overflow,
    output wire exp_fifo_underflow, output wire exp_fifo_protocol_error,
    output wire block_protocol_error, output wire [4:0] debug_stall_events
);
    wire exp_pipe_ready,exp_valid,exp_ready,exp_last;
    wire [63:0] exp_data;
    wire [3:0] exp_valid_mask,exp_error_mask;
    wire [5:0] exp_row_group,exp_pair_index;
    softmax_exp8_pipe u_exp4 (
        .clk(clk),.rst_n(rst_n),.s_valid(s_valid),.s_ready(exp_pipe_ready),
        .s_data(s_data),.s_valid_mask(s_valid_mask),.s_row_group(s_row_group),
        .s_pair_index(s_pair_index),.s_last(s_last),.s_row_max(s_row_max),
        .exp_valid(exp_valid),.exp_ready(exp_ready),.exp_data(exp_data),
        .exp_valid_mask(exp_valid_mask),.exp_row_group(exp_row_group),
        .exp_pair_index(exp_pair_index),.exp_last(exp_last),.exp_error_mask(exp_error_mask));
    assign s_ready = exp_pipe_ready;
    wire [43:0] pair_sums,sum_after;
    reg [43:0] sum_acc;
    genvar sum_row;
    generate for (sum_row = 0; sum_row < 2; sum_row = sum_row + 1) begin : g_sums
        wire [16:0] even_value = exp_valid_mask[sum_row*2] ?
            {1'b0,exp_data[sum_row*32 +: 16]} : 0;
        wire [16:0] odd_value = exp_valid_mask[sum_row*2+1] ?
            {1'b0,exp_data[sum_row*32+16 +: 16]} : 0;
        assign pair_sums[sum_row*22 +: 22] = {5'd0,even_value + odd_value};
        assign sum_after[sum_row*22 +: 22] = sum_acc[sum_row*22 +: 22] + pair_sums[sum_row*22 +: 22];
    end endgenerate
    reg [51:0] den_mem [0:49];
    reg [5:0] den_wr_ptr,den_rd_ptr;
    reg [6:0] den_count;
    reg [1:0] group_row_valid;
    wire exp_fire = exp_valid && exp_ready;
    wire den_push = exp_fire && exp_last;
    wire [51:0] den_head = den_mem[den_rd_ptr];
    wire [5:0] den_head_group = den_head[51:46];
    wire den_pop;
    reg ctx_busy,ctx_done,norm_active;
    reg [5:0] ctx_group,norm_active_group;
    reg [77:0] ctx_reciprocals,active_reciprocals;
    wire recip_done,recip_busy,recip_error;
    wire [77:0] recip_values;
    wire fifo_out_valid,fifo_out_last,fifo_out_ready;
    wire [5:0] fifo_out_pair_index,fifo_out_row_group;
    wire norm_fire;
    wire ctx_release = norm_fire && fifo_out_pair_index == 0;
    wire recip_start = den_count != 0 && !recip_busy && (!ctx_busy || ctx_release);
    assign den_pop = recip_start;
    softmax_reciprocal_u53_x4 u_recip (
        .clk(clk),.rst_n(rst_n),.start_valid(recip_start),
        .start_row_valid(den_head[45:44]),.start_denominators(den_head[43:0]),
        .busy(recip_busy),.done_valid(recip_done),.done_reciprocals(recip_values),.error(recip_error));
    wire [63:0] fifo_out_data;
    wire [3:0] fifo_out_valid_mask;
    wire norm_in_ready,norm_group_ready;
    wire [77:0] ctx_visible_reciprocals = recip_done ? recip_values : ctx_reciprocals;
    wire ctx_ready = ctx_busy && (ctx_done || recip_done) && ctx_group == fifo_out_row_group;
    assign norm_group_ready = fifo_out_pair_index == 0 ? ctx_ready :
        norm_active && norm_active_group == fifo_out_row_group;
    wire [77:0] norm_reciprocals = fifo_out_pair_index == 0 ? ctx_visible_reciprocals : active_reciprocals;
    wire norm_in_valid = fifo_out_valid && normalize_allow && norm_group_ready;
    assign fifo_out_ready = norm_in_ready && normalize_allow && norm_group_ready;
    assign norm_fire = norm_in_valid && norm_in_ready;
    wire [8:0] fifo_occupancy;
    wire fifo_in_ready;
    assign exp_ready = fifo_in_ready && (den_count < 50 || !exp_last);
    softmax_exp_fifo128 u_exp_fifo (
        .clk(clk),.rst_n(rst_n),.in_valid(exp_valid),.in_ready(fifo_in_ready),
        .in_data(exp_data),.in_valid_mask(exp_valid_mask),.in_row_group(exp_row_group),
        .in_pair_index(exp_pair_index),.in_last(exp_last),.out_valid(fifo_out_valid),
        .out_ready(fifo_out_ready),.out_data(fifo_out_data),.out_valid_mask(fifo_out_valid_mask),
        .out_row_group(fifo_out_row_group),.out_pair_index(fifo_out_pair_index),.out_last(fifo_out_last),
        .occupancy(fifo_occupancy),.overflow(exp_fifo_overflow),.underflow(exp_fifo_underflow),
        .protocol_error(exp_fifo_protocol_error));
    assign exp_fifo_occupancy = fifo_occupancy;
    wire prob_valid,prob_ready,prob_last;
    wire [63:0] prob_data;
    wire [3:0] prob_valid_mask,prob_error_mask;
    wire [5:0] prob_row_group,prob_pair_index;
    softmax_normalize8_pipe u_normalize4 (
        .clk(clk),.rst_n(rst_n),.in_valid(norm_in_valid),.in_ready(norm_in_ready),
        .in_exp(fifo_out_data),.in_reciprocals(norm_reciprocals),
        .in_valid_mask(fifo_out_valid_mask),.in_row_group(fifo_out_row_group),
        .in_pair_index(fifo_out_pair_index),.in_last(fifo_out_last),
        .out_valid(prob_valid),.out_ready(prob_ready),.out_probabilities(prob_data),
        .out_valid_mask(prob_valid_mask),.out_row_group(prob_row_group),
        .out_pair_index(prob_pair_index),.out_last(prob_last),.out_error_mask(prob_error_mask));
    softmax_probability_block_buffer u_block_buffer (
        .clk(clk),.rst_n(rst_n),.in_valid(prob_valid),.in_ready(prob_ready),
        .in_probabilities(prob_data),.in_valid_mask(prob_valid_mask),
        .in_row_group(prob_row_group),.in_pair_index(prob_pair_index),.in_last(prob_last),
        .out_valid(block_valid),.out_ready(block_ready),.out_probabilities(block_probabilities),
        .out_packer_probabilities(block_packer_probabilities),.out_maxima(block_maxima),
        .out_row_group(block_row_group),.out_block_index(block_index),
        .out_row_valid(block_row_valid),.out_last(block_last),.protocol_error(block_protocol_error));
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sum_acc <= 0; group_row_valid <= 0; den_wr_ptr <= 0; den_rd_ptr <= 0; den_count <= 0;
            ctx_busy <= 0; ctx_done <= 0; ctx_group <= 0; ctx_reciprocals <= 0;
            norm_active <= 0; norm_active_group <= 0; active_reciprocals <= 0;
            exp_error_sticky <= 0; normalize_error_sticky <= 0; reciprocal_error_sticky <= 0;
        end else begin
            if (exp_fire) begin
                if (exp_pair_index == 0) begin
                    sum_acc <= pair_sums; group_row_valid <= {exp_valid_mask[2],exp_valid_mask[0]};
                end else sum_acc <= sum_after;
                if (|exp_error_mask) exp_error_sticky <= 1;
            end
            if (den_push) begin
                den_mem[den_wr_ptr] <= {exp_row_group,group_row_valid,sum_after};
                den_wr_ptr <= den_wr_ptr == 49 ? 0 : den_wr_ptr + 1'b1;
            end
            if (den_pop) den_rd_ptr <= den_rd_ptr == 49 ? 0 : den_rd_ptr + 1'b1;
            case ({den_push,den_pop})
                2'b10: den_count <= den_count + 1'b1;
                2'b01: den_count <= den_count - 1'b1;
                default: den_count <= den_count;
            endcase
            if (ctx_release) begin ctx_busy <= 0; ctx_done <= 0; end
            if (recip_done) begin
                ctx_done <= 1; ctx_reciprocals <= recip_values;
                if (recip_error) reciprocal_error_sticky <= 1;
            end
            if (recip_start) begin ctx_busy <= 1; ctx_done <= 0; ctx_group <= den_head_group; end
            if (norm_fire) begin
                if (fifo_out_pair_index == 0) begin
                    norm_active <= 1; norm_active_group <= fifo_out_row_group;
                    active_reciprocals <= ctx_visible_reciprocals;
                end
                if (fifo_out_last) norm_active <= 0;
            end
            if (prob_valid && prob_ready && |prob_error_mask) normalize_error_sticky <= 1;
        end
    end
    assign busy = exp_valid || fifo_occupancy != 0 || den_count != 0 ||
        recip_busy || ctx_busy || norm_active || prob_valid || block_valid;
    assign debug_stall_events = {fifo_out_valid && fifo_out_ready,prob_valid && !prob_ready,
        fifo_out_valid && norm_group_ready && !norm_in_ready,
        fifo_out_valid && !norm_group_ready,exp_valid && !exp_ready};
endmodule
