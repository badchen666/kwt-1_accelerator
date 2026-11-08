`timescale 1ns/1ps
module tb_ln_q88_slot_scheduler;
    reg clk = 0;
    reg rst_n = 0;
    always #5 clk = ~clk;

    reg ln_mode;
    reg dual_slot_mode;
    reg group_valid;
    wire group_ready;
    reg [4:0] group_row_group;
    reg [3:0] group_row_valid;
    reg [1:0] group_slot;
    reg x_valid;
    wire x_ready;
    reg [127:0] x_data;
    wire stat_req_valid;
    reg stat_req_ready;
    wire [4:0] stat_req_row_group;
    wire [3:0] stat_req_row_valid;
    wire [1:0] stat_req_slot;
    reg stat_done_valid;
    reg [1:0] stat_done_slot;
    wire ln_wr_valid;
    wire ln_wr_ready;
    wire [6:0] ln_wr_addr;
    wire [127:0] ln_wr_data;
    wire ln_rd_valid;
    wire ln_rd_ready;
    wire [6:0] ln_rd_addr;
    wire ln_rd_data_valid;
    wire [127:0] ln_rd_data;
    wire y_valid;
    reg y_ready;
    wire [127:0] y_data;
    wire [4:0] y_row_group;
    wire [3:0] y_row_valid;
    wire [4:0] y_pair_index;
    wire y_last;
    wire protocol_error;
    wire busy;

    // Unused Softmax-side interface, held idle throughout N2.
    reg group_cmd_valid = 0;
    wire group_cmd_ready;
    reg [4:0] group_cmd_row_group = 0;
    reg s_valid = 0;
    reg [255:0] s_data = 0;
    reg [4:0] s_row_group = 0, s_col_tile = 0;
    reg [3:0] s_row_valid = 0, s_col_valid = 0;
    reg s_last = 0;
    reg [15:0] s_convert_error = 0;
    wire s_out_valid;
    wire [127:0] s_out_data;
    wire [7:0] s_out_valid_mask;
    wire [4:0] s_out_row_group;
    wire [5:0] s_out_pair_index;
    wire s_out_last;
    wire [7:0] credit_available, fifo_occupancy;
    wire s_fifo_overflow, s_fifo_underflow, s_protocol_error;
    wire s_convert_error_sticky, ln_protocol_error;
    wire fifo_busy;
    wire s_out_ready = 1'b1;

    ln_q88_slot_scheduler scheduler (.*);
    softmax_s_vector_fifo buffer_inst (
        .clk(clk), .rst_n(rst_n), .ffn_mode(1'b0),
        .group_cmd_valid(group_cmd_valid), .group_cmd_ready(group_cmd_ready),
        .group_cmd_row_group(group_cmd_row_group),
        .s_valid(s_valid), .s_data(s_data), .s_row_group(s_row_group),
        .s_col_tile(s_col_tile), .s_row_valid(s_row_valid),
        .s_col_valid(s_col_valid), .s_last(s_last),
        .s_convert_error(s_convert_error), .s_out_valid(s_out_valid),
        .s_out_ready(s_out_ready), .s_out_data(s_out_data),
        .s_out_valid_mask(s_out_valid_mask), .s_out_row_group(s_out_row_group),
        .s_out_pair_index(s_out_pair_index), .s_out_last(s_out_last),
        .credit_available(credit_available), .fifo_occupancy(fifo_occupancy),
        .busy(fifo_busy), .s_fifo_overflow(s_fifo_overflow),
        .s_fifo_underflow(s_fifo_underflow), .s_protocol_error(s_protocol_error),
        .s_convert_error_sticky(s_convert_error_sticky),
        .ln_mode(ln_mode), .ln_wr_valid(ln_wr_valid), .ln_wr_ready(ln_wr_ready),
        .ln_wr_addr(ln_wr_addr), .ln_wr_data(ln_wr_data),
        .ln_rd_valid(ln_rd_valid), .ln_rd_ready(ln_rd_ready),
        .ln_rd_addr(ln_rd_addr), .ln_rd_data_valid(ln_rd_data_valid),
        .ln_rd_data(ln_rd_data), .ln_protocol_error(ln_protocol_error)
    );

    integer cycle;
    integer stat_latency;
    integer stat_due [0:3];
    reg stat_wait [0:3];
    integer drv_group, drv_pair, input_groups, received;
    reg drv_need_cmd, drv_cmd_accepted, drv_input_done;
    reg random_stalls;
    integer idle_cycles, max_group_ii, previous_cmd_cycle;
    reg input_started;
    reg [31:0] prng;
    integer i;
    reg previous_stall;
    reg [127:0] stalled_data;
    reg [4:0] stalled_group;
    reg [3:0] stalled_valid;
    reg [4:0] stalled_pair;
    reg stalled_last;

    function [127:0] pattern(input integer group, input integer pair);
        integer lane;
        begin
            for (lane = 0; lane < 8; lane = lane + 1)
                pattern[lane*16 +: 16] = (group * 16'h0711) ^
                                               (pair * 16'h0131) ^
                                               (lane * 16'h1021) ^ 16'h5a3c;
        end
    endfunction

    function [1:0] slot_for(input integer group);
        begin
            slot_for = dual_slot_mode ? {1'b0, group[0]} : group[1:0];
        end
    endfunction

    task check_command;
        begin
            if (previous_cmd_cycle >= 0) begin
                if (cycle - previous_cmd_cycle > max_group_ii)
                    max_group_ii = cycle - previous_cmd_cycle;
            end
            previous_cmd_cycle = cycle;
        end
    endtask

    task run_test(input integer groups, input integer latency,
                  input integer random_enable, input integer dual_enable,
                  input integer expect_stall);
        integer watchdog;
        reg cmd_fire, x_fire;
        integer expected_group, expected_pair;
        begin
            rst_n = 0;
            ln_mode = 0;
            dual_slot_mode = dual_enable != 0;
            group_valid = 0;
            group_row_group = 0;
            group_row_valid = 4'hf;
            group_slot = 0;
            x_valid = 0;
            x_data = 0;
            stat_req_ready = 1;
            stat_done_valid = 0;
            stat_done_slot = 0;
            y_ready = 0;
            cycle = 0;
            stat_latency = latency;
            random_stalls = random_enable != 0;
            drv_group = 0;
            drv_pair = 0;
            input_groups = 0;
            received = 0;
            drv_need_cmd = 1;
            drv_cmd_accepted = 0;
            drv_input_done = 0;
            idle_cycles = 0;
            max_group_ii = 0;
            previous_cmd_cycle = -1;
            input_started = 0;
            previous_stall = 0;
            prng = 32'h41c64e6d ^ latency ^ (groups << 8) ^ (dual_enable << 20);
            for (i = 0; i < 4; i = i + 1) begin
                stat_wait[i] = 0;
                stat_due[i] = 0;
            end
            repeat (4) @(posedge clk);
            @(negedge clk);
            rst_n = 1;
            ln_mode = 1;
            watchdog = 0;
            while ((input_groups < groups || received < groups * 32 || busy) && watchdog < 100000) begin
                @(negedge clk);
                watchdog = watchdog + 1;
                prng = prng * 32'd1664525 + 32'd1013904223;

                stat_done_valid = 0;
                for (i = 0; i < 4; i = i + 1) begin
                    if (!stat_done_valid && stat_wait[i] && cycle + 1 >= stat_due[i]) begin
                        stat_done_valid = 1;
                        stat_done_slot = i[1:0];
                    end
                end

                y_ready = random_stalls ? (prng[2:0] != 0) : 1'b1;
                group_valid = 0;
                if (drv_need_cmd && drv_group < groups) begin
                    group_valid = 1;
                    group_row_group = drv_group[4:0];
                    group_row_valid = (drv_group == 24) ? 4'b0111 : 4'hf;
                    group_slot = slot_for(drv_group);
                end else if (drv_cmd_accepted && drv_pair == 31 && drv_group + 1 < groups) begin
                    group_valid = 1;
                    group_row_group = (drv_group + 1);
                    group_row_valid = (drv_group + 1 == 24) ? 4'b0111 : 4'hf;
                    group_slot = slot_for(drv_group + 1);
                end
                x_valid = drv_cmd_accepted && !drv_input_done &&
                          (!random_stalls || prng[5:4] != 0);
                x_data = pattern(drv_group, drv_pair);

                @(posedge clk);
                cycle = cycle + 1;
                cmd_fire = group_valid && group_ready;
                x_fire = x_valid && x_ready;

                if (previous_stall && (!y_valid || y_data !== stalled_data ||
                    y_row_group !== stalled_group || y_row_valid !== stalled_valid ||
                    y_pair_index !== stalled_pair || y_last !== stalled_last))
                    $fatal(1, "Output changed while stalled at cycle %0d", cycle);
                previous_stall = y_valid && !y_ready;
                if (previous_stall) begin
                    stalled_data = y_data;
                    stalled_group = y_row_group;
                    stalled_valid = y_row_valid;
                    stalled_pair = y_pair_index;
                    stalled_last = y_last;
                end

                if (y_valid && y_ready) begin
                    expected_group = received / 32;
                    expected_pair = received % 32;
                    if (y_data !== pattern(expected_group, expected_pair) ||
                        y_row_group !== expected_group[4:0] ||
                        y_pair_index !== expected_pair[4:0] ||
                        y_row_valid !== ((expected_group == 24) ? 4'b0111 : 4'hf) ||
                        y_last !== (expected_pair == 31))
                        $fatal(1, "Y mismatch received=%0d group=%0d pair=%0d data=%h expected=%h",
                               received, expected_group, expected_pair, y_data,
                               pattern(expected_group, expected_pair));
                    received = received + 1;
                end

                if (stat_req_valid && stat_req_ready) begin
                    if (stat_wait[stat_req_slot])
                        $fatal(1, "Duplicate statistics request slot %0d", stat_req_slot);
                    stat_wait[stat_req_slot] = 1;
                    stat_due[stat_req_slot] = cycle + stat_latency;
                end
                if (stat_done_valid)
                    stat_wait[stat_done_slot] = 0;

                if (cmd_fire)
                    check_command();
                if (x_fire)
                    input_started = 1;
                if (input_started && input_groups < groups && !x_fire)
                    idle_cycles = idle_cycles + 1;

                if (drv_need_cmd) begin
                    if (cmd_fire) begin
                        drv_need_cmd = 0;
                        drv_cmd_accepted = 1;
                        drv_input_done = 0;
                    end
                end else if (x_fire) begin
                    if (drv_pair == 31) begin
                        input_groups = input_groups + 1;
                        if (cmd_fire) begin
                            drv_group = drv_group + 1;
                            drv_pair = 0;
                            drv_cmd_accepted = 1;
                            drv_need_cmd = 0;
                            drv_input_done = 0;
                        end else begin
                            drv_group = drv_group + 1;
                            drv_pair = 0;
                            drv_cmd_accepted = 0;
                            drv_input_done = 1;
                            drv_need_cmd = drv_group < groups;
                        end
                    end else begin
                        drv_pair = drv_pair + 1;
                    end
                end
                #1;
                if (protocol_error || ln_protocol_error)
                    $fatal(1, "Protocol error at cycle %0d latency=%0d dual=%0d",
                           cycle, stat_latency, dual_slot_mode);
            end
            @(negedge clk);
            group_valid = 0;
            x_valid = 0;
            stat_done_valid = 0;
            y_ready = 1;
            if (watchdog >= 100000 || input_groups != groups || received != groups * 32) begin
                $display("DEBUG states=%0d,%0d,%0d,%0d read_slot=%0d read_pair=%0d stat_wait=%0d,%0d,%0d,%0d",
                         scheduler.slot_state[0], scheduler.slot_state[1],
                         scheduler.slot_state[2], scheduler.slot_state[3],
                         scheduler.read_slot, scheduler.read_pair,
                         stat_wait[0], stat_wait[1], stat_wait[2], stat_wait[3]);
                $fatal(1, "Timeout groups=%0d/%0d received=%0d/%0d busy=%0d",
                       input_groups, groups, received, groups * 32, busy);
            end
            if (!expect_stall && (idle_cycles != 0 || max_group_ii > 32))
                $fatal(1, "Unexpected stall L=%0d idle=%0d max_group_ii=%0d",
                       stat_latency, idle_cycles, max_group_ii);
            if (expect_stall && idle_cycles == 0)
                $fatal(1, "Expected backpressure was not observed L=%0d dual=%0d",
                       stat_latency, dual_slot_mode);
            $display("PASS N2 groups=%0d L=%0d random=%0d dual=%0d idle=%0d maxII=%0d cycles=%0d",
                     groups, stat_latency, random_stalls, dual_slot_mode,
                     idle_cycles, max_group_ii, cycle);
        end
    endtask

    initial begin
        run_test(25, 32, 1, 0, 1);
        run_test(8, 1, 0, 0, 0);
        run_test(8, 32, 0, 0, 0);
        run_test(25, 64, 0, 0, 0);
        run_test(8, 65, 0, 0, 1);
        run_test(8, 32, 0, 1, 1);
        $display("LN_Q88_N2_SLOT_SCHEDULER_ALL_PASS");
        $finish;
    end
endmodule
