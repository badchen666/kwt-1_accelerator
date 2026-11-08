`timescale 1ns/1ps
module tb_ln_q88_online_stats;
    localparam integer N0_GROUPS = 1097;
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
    wire stat_req_ready;
    wire [4:0] stat_req_row_group;
    wire [3:0] stat_req_row_valid;
    wire [1:0] stat_req_slot;
    wire stat_done_valid;
    wire [1:0] stat_done_slot;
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
    wire [87:0] stat_context_s;
    wire [147:0] stat_context_q;
    wire [171:0] stat_context_d;
    wire [175:0] stat_context_v;
    wire [3:0] stat_context_constant;
    wire [11:0] stat_context_error;
    wire stats_protocol_error, stats_busy;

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
    ln_q88_online_stats stats (
        .clk(clk), .rst_n(rst_n),
        .x_accept(ln_wr_valid && ln_wr_ready),
        .x_addr(ln_wr_addr), .x_data(ln_wr_data),
        .stat_req_valid(stat_req_valid), .stat_req_ready(stat_req_ready),
        .stat_req_slot(stat_req_slot),
        .stat_done_valid(stat_done_valid), .stat_done_slot(stat_done_slot),
        .stat_context_slot(stat_done_slot),
        .stat_context_s(stat_context_s), .stat_context_q(stat_context_q),
        .stat_context_d(stat_context_d), .stat_context_v(stat_context_v),
        .stat_context_constant(stat_context_constant),
        .stat_context_error(stat_context_error),
        .protocol_error(stats_protocol_error), .busy(stats_busy)
    );

    reg [127:0] x_mem [0:N0_GROUPS*32-1];
    reg [87:0] expected_s [0:N0_GROUPS-1];
    reg [147:0] expected_q [0:N0_GROUPS-1];
    reg [171:0] expected_d [0:N0_GROUPS-1];
    reg [175:0] expected_v [0:N0_GROUPS-1];
    reg [3:0] expected_flags [0:N0_GROUPS-1];

    integer cycle, stats_received;
    integer drv_group, drv_pair, input_groups, received;
    reg drv_need_cmd, drv_cmd_accepted, drv_input_done;
    integer idle_cycles, max_group_ii, previous_cmd_cycle;
    reg input_started, random_stalls;
    reg [31:0] prng;
    reg previous_stall;
    reg [127:0] stalled_data;
    reg [4:0] stalled_group;
    reg [3:0] stalled_valid;
    reg [4:0] stalled_pair;
    reg stalled_last;

    function [1:0] slot_for(input integer group);
        begin
            slot_for = group[1:0];
        end
    endfunction

    task check_stat(input integer expected_group);
        begin
            if (stat_done_slot !== slot_for(expected_group) ||
                stat_context_s !== expected_s[expected_group] ||
                stat_context_q !== expected_q[expected_group] ||
                stat_context_d !== expected_d[expected_group] ||
                stat_context_v !== expected_v[expected_group] ||
                stat_context_constant !== expected_flags[expected_group] ||
                stat_context_error !== 12'd0) begin
                $display("N3 STAT MISMATCH group=%0d slot=%0d", expected_group, stat_done_slot);
                $display("S got=%h exp=%h", stat_context_s, expected_s[expected_group]);
                $display("Q got=%h exp=%h", stat_context_q, expected_q[expected_group]);
                $display("D got=%h exp=%h", stat_context_d, expected_d[expected_group]);
                $display("V got=%h exp=%h", stat_context_v, expected_v[expected_group]);
                $display("C got=%h exp=%h E got=%h", stat_context_constant,
                         expected_flags[expected_group], stat_context_error);
                $fatal(1, "N3 statistics mismatch");
            end
        end
    endtask

    task initialize_drivers;
        begin
            ln_mode = 0;
            dual_slot_mode = 0;
            group_valid = 0;
            group_row_group = 0;
            group_row_valid = 4'hf;
            group_slot = 0;
            x_valid = 0;
            x_data = 0;
            y_ready = 0;
            cycle = 0;
            stats_received = 0;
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
            prng = 32'h41c64e6d;
        end
    endtask

    task run_suite(input integer groups, input integer random_enable,
                   input integer require_full_rate);
        integer watchdog;
        reg cmd_fire, x_fire;
        integer expected_group, expected_pair;
        begin
            rst_n = 0;
            initialize_drivers();
            random_stalls = random_enable != 0;
            repeat (4) @(posedge clk);
            @(negedge clk);
            rst_n = 1;
            ln_mode = 1;
            watchdog = 0;
            while ((input_groups < groups || received < groups*32 ||
                    stats_received < groups || busy) && watchdog < 200000) begin
                @(negedge clk);
                watchdog = watchdog + 1;
                prng = prng * 32'd1664525 + 32'd1013904223;
                y_ready = random_stalls ? (prng[2:0] != 0) : 1'b1;
                group_valid = 0;
                if (drv_need_cmd && drv_group < groups) begin
                    group_valid = 1;
                    group_row_group = drv_group[4:0];
                    group_row_valid = 4'hf;
                    group_slot = slot_for(drv_group);
                end else if (drv_cmd_accepted && drv_pair == 31 && drv_group + 1 < groups) begin
                    group_valid = 1;
                    group_row_group = (drv_group + 1);
                    group_row_valid = 4'hf;
                    group_slot = slot_for(drv_group + 1);
                end
                x_valid = drv_cmd_accepted && !drv_input_done &&
                          (!random_stalls || prng[5:4] != 0);
                x_data = x_mem[drv_group*32 + drv_pair];

                @(posedge clk);
                cycle = cycle + 1;
                cmd_fire = group_valid && group_ready;
                x_fire = x_valid && x_ready;
                if (previous_stall && (!y_valid || y_data !== stalled_data ||
                    y_row_group !== stalled_group || y_row_valid !== stalled_valid ||
                    y_pair_index !== stalled_pair || y_last !== stalled_last))
                    $fatal(1, "Output changed while stalled cycle=%0d", cycle);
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
                    if (y_data !== x_mem[received] ||
                        y_row_group !== expected_group[4:0] ||
                        y_pair_index !== expected_pair[4:0] ||
                        y_row_valid !== 4'hf || y_last !== (expected_pair == 31))
                        $fatal(1, "Buffer mismatch entry=%0d", received);
                    received = received + 1;
                end
                if (cmd_fire) begin
                    if (previous_cmd_cycle >= 0 && cycle-previous_cmd_cycle > max_group_ii)
                        max_group_ii = cycle-previous_cmd_cycle;
                    previous_cmd_cycle = cycle;
                end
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
                        drv_group = drv_group + 1;
                        drv_pair = 0;
                        if (cmd_fire) begin
                            drv_cmd_accepted = 1;
                            drv_need_cmd = 0;
                            drv_input_done = 0;
                        end else begin
                            drv_cmd_accepted = 0;
                            drv_input_done = 1;
                            drv_need_cmd = drv_group < groups;
                        end
                    end else begin
                        drv_pair = drv_pair + 1;
                    end
                end
                #1;
                if (stat_done_valid) begin
                    check_stat(stats_received);
                    stats_received = stats_received + 1;
                end
                if (protocol_error || ln_protocol_error || stats_protocol_error)
                    $fatal(1, "Protocol error cycle=%0d", cycle);
            end
            if (watchdog >= 200000 || input_groups != groups ||
                received != groups*32 || stats_received != groups)
                $fatal(1, "Timeout input=%0d/%0d output=%0d/%0d stats=%0d/%0d busy=%0d",
                       input_groups, groups, received, groups*32,
                       stats_received, groups, busy);
            if (require_full_rate && (idle_cycles != 0 || max_group_ii > 32))
                $fatal(1, "Full-rate failure idle=%0d maxII=%0d", idle_cycles, max_group_ii);
            $display("PASS N3 groups=%0d random=%0d idle=%0d maxII=%0d cycles=%0d",
                     groups, random_stalls, idle_cycles, max_group_ii, cycle);
            @(negedge clk);
            group_valid = 0;
            x_valid = 0;
            y_ready = 0;
        end
    endtask

    task send_command_zero;
        begin
            @(negedge clk);
            group_valid = 1;
            group_row_group = 0;
            group_row_valid = 4'hf;
            group_slot = 0;
            @(posedge clk);
            while (!group_ready)
                @(posedge clk);
            @(negedge clk);
            group_valid = 0;
        end
    endtask

    task run_reset_cancel;
        integer pair;
        begin
            rst_n = 0;
            initialize_drivers();
            repeat (4) @(posedge clk);
            @(negedge clk);
            rst_n = 1;
            ln_mode = 1;
            send_command_zero();
            for (pair = 0; pair < 8; pair = pair + 1) begin
                @(negedge clk);
                x_valid = 1;
                x_data = x_mem[pair];
                @(posedge clk);
                while (!x_ready)
                    @(posedge clk);
            end
            @(negedge clk);
            x_valid = 0;
            rst_n = 0;
            repeat (2) @(posedge clk);
            #1;
            if (stat_done_valid || stats.expected_pair[0] != 0)
                $fatal(1, "Cancelled group retained statistics state");
            @(negedge clk);
            rst_n = 1;
            ln_mode = 1;
            send_command_zero();
            for (pair = 0; pair < 32; pair = pair + 1) begin
                @(negedge clk);
                x_valid = 1;
                x_data = x_mem[pair];
                @(posedge clk);
                while (!x_ready)
                    @(posedge clk);
            end
            #1;
            if (!stat_done_valid)
                $fatal(1, "Restarted group did not complete statistics");
            check_stat(0);
            $display("PASS N3 reset cancellation and restart");
            @(negedge clk);
            x_valid = 0;
            rst_n = 0;
        end
    endtask

    task run_variance_error_injection;
        integer pair;
        begin
            rst_n = 0;
            initialize_drivers();
            repeat (4) @(posedge clk);
            @(negedge clk);
            rst_n = 1;
            ln_mode = 1;
            send_command_zero();
            for (pair = 0; pair < 32; pair = pair + 1) begin
                @(negedge clk);
                x_valid = 1;
                x_data = 0;
                if (pair == 31) begin
                    // Deliberate internal fault: positive S with zero Q makes D<0.
                    stats.sum_acc[0][0] = 22'sd2097151;
                    stats.square_acc[0][0] = 0;
                end
                @(posedge clk);
                while (!x_ready)
                    @(posedge clk);
            end
            #1;
            if (!stat_done_valid || stat_context_error[2:0] !== 3'd6 ||
                stat_context_d[42:0] !== 0 || stat_context_v[43:0] !== 0)
                $fatal(1, "Negative variance was not reported as ERR_INTERNAL");
            $display("PASS N3 negative variance range check");
            @(negedge clk);
            x_valid = 0;
            rst_n = 0;
        end
    endtask

    initial begin
        $readmemh("vxe_design/sim/vectors/n3/n3_x.mem", x_mem);
        $readmemh("vxe_design/sim/vectors/n3/n3_s.mem", expected_s);
        $readmemh("vxe_design/sim/vectors/n3/n3_q.mem", expected_q);
        $readmemh("vxe_design/sim/vectors/n3/n3_d.mem", expected_d);
        $readmemh("vxe_design/sim/vectors/n3/n3_v.mem", expected_v);
        $readmemh("vxe_design/sim/vectors/n3/n3_flags.mem", expected_flags);
        run_suite(N0_GROUPS, 1, 0);
        run_suite(64, 0, 1);
        run_reset_cancel();
        run_variance_error_injection();
        $display("LN_Q88_N3_ONLINE_STATS_ALL_PASS rows=4388 groups=1097 entries=35104");
        $finish;
    end
endmodule
