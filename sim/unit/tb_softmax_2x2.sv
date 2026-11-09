`timescale 1ns/1ps
module tb_softmax_2x2;
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst_n = 0;
    reg cmd_valid = 0, group_valid = 0, acc_valid = 0;
    reg [5:0] acc_col_tile = 0;
    reg [3:0] acc_col_valid = 4'b0011;
    reg acc_last = 0;
    wire cmd_ready, group_ready;
    wire fill_valid, fill_last, error_valid;
    wire [6:0] fill_entry;
    wire [511:0] fill_data;
    wire [15:0] fill_scale;
    integer fill_count = 0;
    integer denominator_count = 0;
    integer probability_count = 0;
    integer fx_count = 0;
    integer vector_count = 0;

    attention_softmax_s4_datapath dut (
        .clk(clk), .rst_n(rst_n), .cmd_valid(cmd_valid), .cmd_ready(cmd_ready),
        .cfg_result_fmt(1'b1), .group_cmd_valid(group_valid), .group_cmd_ready(group_ready),
        .group_cmd_row_group(6'd0), .acc_valid(acc_valid), .acc_sum({4{65'd0}}),
        .acc_is_nan(4'd0), .acc_is_overflow(4'd0), .acc_row_group(6'd0),
        .acc_col_tile(acc_col_tile), .acc_row_valid(4'b0011), .acc_col_valid(acc_col_valid),
        .acc_last(acc_last), .fp32_valid(1'b0), .fp32_data(128'd0), .fp32_row_group(6'd0),
        .fp32_col_tile(5'd0), .fp32_row_valid(4'd0), .fp32_col_valid(4'd0), .fp32_last(1'b0),
        .dst_bank(1'b1), .active_bank(1'b0), .fill_valid(fill_valid), .fill_ready(1'b1),
        .fill_bank(), .fill_entry(fill_entry), .fill_data(fill_data), .fill_scale(fill_scale),
        .fill_last(fill_last), .fx_result_valid(), .fx_result_data(), .fx_result_row_group(),
        .fx_result_col_tile(), .fx_result_row_valid(), .fx_result_col_valid(),
        .fx_result_error_mask(), .credit_available(), .exp_fifo_occupancy(),
        .softmax_busy(), .error_valid(error_valid), .debug_error_flags(), .debug_pipeline_events(),
        .ffn1_acc_mode(1'b0), .ffn_last_col_tile(7'd127),
        .ffn_s_valid(1'b0), .ffn_s_ready(), .ffn_s_data(64'd0),
        .ffn_s_convert_error(8'd0), .ffn_s_row_group(6'd0), .ffn_s_col_tile(6'd0),
        .ffn_s_row_valid(4'd0), .ffn_s_col_valid(4'd0), .ffn_s_last(1'b0),
        .ffn_s_out_valid(), .ffn_s_out_ready(1'b0), .ffn_s_out_data(),
        .ffn_s_out_valid_mask(), .ffn_s_out_row_group(), .ffn_s_out_pair_index(), .ffn_s_out_last(),
        .n6_ln_mode(1'b0), .n6_ln_wr_valid(1'b0), .n6_ln_wr_ready(), .n6_ln_wr_addr(7'd0),
        .n6_ln_wr_data(64'd0), .n6_ln_rd_valid(1'b0), .n6_ln_rd_ready(), .n6_ln_rd_addr(7'd0),
        .n6_ln_rd_data_valid(), .n6_ln_rd_data(), .n6_ln_protocol_error()
    );

    wire [255:0] expected_row = {32{8'h7a}};
    wire [255:0] expected_tail_row = {{29{8'h80}}, 24'h7a7a7a};
    always @(posedge clk) begin
        if (dut.fx_result_valid) fx_count <= fx_count + 1;
        if (dut.s_out_valid && dut.s_out_ready) vector_count <= vector_count + 1;
        if (error_valid) $fatal(1, "Softmax error flags: %h", dut.debug_error_flags);
        if (dut.u_s2.den_push) begin
            denominator_count <= denominator_count + 1;
            if (dut.u_s2.sum_after !== {22'd3244032, 22'd3244032})
                $fatal(1, "Denominator mismatch: %h", dut.u_s2.sum_after);
        end
        if (dut.u_s2.prob_valid && dut.u_s2.prob_ready) begin
            probability_count <= probability_count + 1;
            if (dut.u_s2.prob_pair_index == 49) begin
                if (dut.u_s2.prob_data !== {16'd0, 16'd331, 16'd0, 16'd331})
                    $fatal(1, "Tail probability mismatch: %h", dut.u_s2.prob_data);
            end else if (dut.u_s2.prob_data !== {4{16'd331}})
                $fatal(1, "Probability mismatch at pair %0d: %h",
                       dut.u_s2.prob_pair_index, dut.u_s2.prob_data);
        end
        if (fill_valid) begin
            if (fill_entry !== fill_count[6:0] || fill_scale !== 16'h7070)
                $fatal(1, "Entry metadata mismatch: entry=%0d scale=%h", fill_entry, fill_scale);
            if (fill_count < 3 && fill_data !== {expected_row, expected_row})
                $fatal(1, "Full Entry data mismatch at %0d", fill_count);
            if (fill_count == 3 && fill_data !== {expected_tail_row, expected_tail_row})
                $fatal(1, "Tail Entry data mismatch: %h", fill_data);
            if (fill_last != (fill_count == 3)) $fatal(1, "Unexpected fill_last");
            fill_count <= fill_count + 1;
        end
    end

    integer tile;
    integer timeout;
    initial begin
        repeat (4) @(posedge clk);
        @(negedge clk); rst_n = 1;
        if (!cmd_ready || !group_ready) $fatal(1, "Softmax command not initially ready");
        cmd_valid = 1; group_valid = 1;
        @(negedge clk);
        cmd_valid = 0; group_valid = 0;
        for (tile = 0; tile < 50; tile = tile + 1) begin
            acc_valid = 1; acc_col_tile = tile[5:0];
            acc_col_valid = tile == 49 ? 4'b0001 : 4'b0011;
            acc_last = tile == 49;
            @(negedge clk);
        end
        acc_valid = 0; acc_last = 0;
        timeout = 0;
        while (fill_count < 4 && timeout < 5000) begin @(posedge clk); timeout = timeout + 1; end
        if (fill_count != 4 || denominator_count != 1 || probability_count != 50)
            $fatal(1, "Incomplete: fills=%0d den=%0d probs=%0d fx=%0d vec=%0d maxv=%0d occ=%0d rsv=%0d tile=%0d",
                   fill_count, denominator_count, probability_count, fx_count, vector_count,
                   dut.group_max_valid, dut.s_fifo_occupancy, dut.u_s_vector_fifo.reserved_pairs,
                   dut.u_s_vector_fifo.tile_count);
        $display("SOFTMAX_2X2_PASS: 99 columns, two denominators and four 528-bit Entries match");
        $finish;
    end
    initial begin #100000; $fatal(1, "Softmax testbench watchdog"); end
endmodule
