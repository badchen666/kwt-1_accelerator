`timescale 1ns/1ps
module tb_ln_q88_n5;
    localparam integer MAX_GROUPS = 1092;
    localparam integer MAX_ENTRIES = 2184;
    reg clk = 0;
    reg rst_n = 0;
    always #5 clk = ~clk;

    reg ln_mode, dual_slot_mode;
    reg group_valid;
    wire group_ready;
    reg [4:0] group_row_group;
    reg [3:0] group_row_valid;
    reg [1:0] group_slot;
    reg x_valid;
    wire x_ready;
    reg [127:0] x_data;
    reg [1023:0] gamma_flat, beta_flat;
    wire y_valid;
    reg y_ready;
    wire [127:0] y_data;
    wire [143:0] y_n_data;
    wire [4:0] y_row_group;
    wire [3:0] y_row_valid;
    wire [4:0] y_pair_index;
    wire y_last;
    wire [7:0] y_error;
    wire r_done_valid;
    wire [1:0] r_done_slot;
    wire [71:0] r_context;
    wire [31:0] rsqrt_request_count, rsqrt_queued_cycle_count;
    reg dst_bank;
    wire fill_valid;
    reg fill_ready;
    wire fill_bank;
    wire [6:0] fill_entry;
    wire [1023:0] fill_data;
    wire [31:0] fill_scale;
    wire fill_last;
    wire protocol_error, busy;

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
    wire fifo_busy, s_fifo_overflow, s_fifo_underflow, s_protocol_error;
    wire s_convert_error_sticky, ln_protocol_error;
    wire s_out_ready = 1'b1;

    ln_q88_n5_top dut (
        .clk(clk), .rst_n(rst_n), .ln_mode(ln_mode), .dual_slot_mode(dual_slot_mode),
        .group_valid(group_valid), .group_ready(group_ready),
        .group_row_group(group_row_group), .group_row_valid(group_row_valid),
        .group_slot(group_slot), .x_valid(x_valid), .x_ready(x_ready), .x_data(x_data),
        .gamma_flat(gamma_flat), .beta_flat(beta_flat),
        .y_valid(y_valid), .y_ready(y_ready), .y_data(y_data), .y_n_data(y_n_data),
        .y_row_group(y_row_group), .y_row_valid(y_row_valid),
        .y_pair_index(y_pair_index), .y_last(y_last), .y_error(y_error),
        .r_done_valid(r_done_valid), .r_done_slot(r_done_slot), .r_context(r_context),
        .rsqrt_request_count(rsqrt_request_count),
        .rsqrt_queued_cycle_count(rsqrt_queued_cycle_count),
        .dst_bank(dst_bank), .fill_valid(fill_valid), .fill_ready(fill_ready),
        .fill_bank(fill_bank), .fill_entry(fill_entry), .fill_data(fill_data),
        .fill_scale(fill_scale), .fill_last(fill_last),
        .protocol_error(protocol_error), .busy(busy),
        .group_cmd_valid(group_cmd_valid), .group_cmd_ready(group_cmd_ready),
        .group_cmd_row_group(group_cmd_row_group),
        .s_valid(s_valid), .s_data(s_data), .s_row_group(s_row_group),
        .s_col_tile(s_col_tile), .s_row_valid(s_row_valid), .s_col_valid(s_col_valid),
        .s_last(s_last), .s_convert_error(s_convert_error),
        .s_out_valid(s_out_valid), .s_out_ready(s_out_ready), .s_out_data(s_out_data),
        .s_out_valid_mask(s_out_valid_mask), .s_out_row_group(s_out_row_group),
        .s_out_pair_index(s_out_pair_index), .s_out_last(s_out_last),
        .credit_available(credit_available), .fifo_occupancy(fifo_occupancy),
        .fifo_busy(fifo_busy), .s_fifo_overflow(s_fifo_overflow),
        .s_fifo_underflow(s_fifo_underflow), .s_protocol_error(s_protocol_error),
        .s_convert_error_sticky(s_convert_error_sticky), .ln_protocol_error(ln_protocol_error)
    );

    reg [127:0] x_mem [0:MAX_GROUPS*32-1];
    reg [71:0] expected_r [0:MAX_GROUPS-1];
    reg [143:0] expected_n [0:MAX_GROUPS*32-1];
    reg [127:0] expected_y [0:MAX_GROUPS*32-1];
    reg [1023:0] expected_data [0:MAX_ENTRIES-1];
    reg [31:0] expected_scale [0:MAX_ENTRIES-1];
    reg [67:0] expected_maxima [0:MAX_ENTRIES-1];
    reg [1023:0] expected_partial_data [0:49];
    reg [31:0] expected_partial_scale [0:49];
    reg [67:0] expected_partial_maxima [0:49];
    reg [15:0] gamma_mem [0:63], beta_mem [0:63];
    integer group_at_slot [0:3];
    integer last_x_cycle [0:MAX_GROUPS-1];

    integer cycle, received, entry_received, block_received, last_count;
    integer r_done_count, command_count;
    integer drv_group, drv_pair, input_groups;
    reg drv_need_cmd, drv_cmd_accepted, drv_input_done;
    integer idle_cycles, max_group_ii, previous_cmd_cycle;
    integer max_stat_to_r, current_stat_to_r;
    reg input_started, random_stalls, partial_rows;
    reg [31:0] prng;
    reg previous_y_stall, previous_fill_stall;
    reg [127:0] stalled_y_data;
    reg [143:0] stalled_y_n;
    reg [4:0] stalled_y_group, stalled_y_pair;
    reg [3:0] stalled_y_valid;
    reg stalled_y_last;
    reg [7:0] stalled_y_error;
    reg stalled_fill_bank, stalled_fill_last;
    reg [6:0] stalled_fill_entry;
    reg [1023:0] stalled_fill_data;
    reg [31:0] stalled_fill_scale;
    integer i, lane;
    reg [71:0] got_r;
    reg [127:0] compare_y;
    reg [143:0] compare_n;
    reg [1023:0] compare_entry_data;
    reg [31:0] compare_entry_scale;
    reg [67:0] compare_maxima;

    task run_suite(input integer groups, input integer random_enable,
                   input integer require_full_rate, input integer partial_enable);
        integer watchdog;
        reg cmd_fire, x_fire, y_fire, quant_fire, fill_fire;
        integer expected_group, expected_pair, r_group;
        begin
            rst_n = 0;
            ln_mode = 0;
            dual_slot_mode = 0;
            group_valid = 0;
            group_row_group = 0;
            group_row_valid = 4'hf;
            group_slot = 0;
            x_valid = 0;
            x_data = 0;
            y_ready = 0;
            fill_ready = 0;
            dst_bank = 0;
            cycle = 0;
            received = 0;
            entry_received = 0;
            block_received = 0;
            last_count = 0;
            r_done_count = 0;
            command_count = 0;
            drv_group = 0;
            drv_pair = 0;
            input_groups = 0;
            drv_need_cmd = 1;
            drv_cmd_accepted = 0;
            drv_input_done = 0;
            idle_cycles = 0;
            max_group_ii = 0;
            previous_cmd_cycle = -1;
            max_stat_to_r = 0;
            input_started = 0;
            previous_y_stall = 0;
            previous_fill_stall = 0;
            random_stalls = random_enable != 0;
            partial_rows = partial_enable != 0;
            prng = 32'h51f15e5d ^ groups ^ (partial_enable << 16);
            for (i = 0; i < 4; i = i + 1)
                group_at_slot[i] = -1;
            for (i = 0; i < groups; i = i + 1)
                last_x_cycle[i] = -1;
            repeat (4) @(posedge clk);
            @(negedge clk);
            rst_n = 1;
            ln_mode = 1;
            watchdog = 0;
            while ((input_groups < groups || received < groups*32 ||
                    entry_received < groups*2 || r_done_count < groups || busy) &&
                   watchdog < 500000) begin
                @(negedge clk);
                watchdog = watchdog + 1;
                prng = prng * 32'd1664525 + 32'd1013904223;
                y_ready = random_stalls ? (prng[2:0] != 0) : 1'b1;
                fill_ready = random_stalls ? (prng[5:3] != 0) : 1'b1;
                group_valid = 0;
                group_row_valid = 4'hf;
                if (drv_need_cmd && drv_group < groups) begin
                    group_valid = 1;
                    group_row_group = drv_group[4:0];
                    group_slot = drv_group[1:0];
                end else if (drv_cmd_accepted && drv_pair == 31 && drv_group + 1 < groups) begin
                    group_valid = 1;
                    group_row_group = (drv_group + 1);
                    group_slot = (drv_group + 1);
                end
                if (partial_rows && group_row_group == 24)
                    group_row_valid = 4'b0111;
                x_valid = drv_cmd_accepted && !drv_input_done &&
                          (!random_stalls || prng[7:6] != 0);
                x_data = x_mem[drv_group*32 + drv_pair];

                @(posedge clk);
                cycle = cycle + 1;
                cmd_fire = group_valid && group_ready;
                x_fire = x_valid && x_ready;
                y_fire = y_valid && y_ready;
                quant_fire = dut.quant_in_valid && dut.quant_in_ready;
                fill_fire = fill_valid && fill_ready;

                if (y_fire != quant_fire || y_fire != (dut.core_y_valid && dut.core_y_ready))
                    $fatal(1, "Joint residual/quant acceptance mismatch cycle=%0d", cycle);
                if (previous_y_stall && (!y_valid || y_data !== stalled_y_data ||
                    y_n_data !== stalled_y_n || y_row_group !== stalled_y_group ||
                    y_row_valid !== stalled_y_valid || y_pair_index !== stalled_y_pair ||
                    y_last !== stalled_y_last || y_error !== stalled_y_error))
                    $fatal(1, "Residual output changed while stalled cycle=%0d", cycle);
                previous_y_stall = y_valid && !y_ready;
                if (previous_y_stall) begin
                    stalled_y_data = y_data;
                    stalled_y_n = y_n_data;
                    stalled_y_group = y_row_group;
                    stalled_y_valid = y_row_valid;
                    stalled_y_pair = y_pair_index;
                    stalled_y_last = y_last;
                    stalled_y_error = y_error;
                end
                if (previous_fill_stall && (!fill_valid || fill_bank !== stalled_fill_bank ||
                    fill_entry !== stalled_fill_entry || fill_data !== stalled_fill_data ||
                    fill_scale !== stalled_fill_scale || fill_last !== stalled_fill_last))
                    $fatal(1, "MXFP8 Entry changed while stalled cycle=%0d", cycle);
                previous_fill_stall = fill_valid && !fill_ready;
                if (previous_fill_stall) begin
                    stalled_fill_bank = fill_bank;
                    stalled_fill_entry = fill_entry;
                    stalled_fill_data = fill_data;
                    stalled_fill_scale = fill_scale;
                    stalled_fill_last = fill_last;
                end

                if (y_fire) begin
                    expected_group = received / 32;
                    expected_pair = received % 32;
                    compare_y = expected_y[received];
                    compare_n = expected_n[received];
                    if (partial_rows && expected_group == 24) begin
                        compare_y[127:96] = 0;
                        compare_n[143:108] = 0;
                    end
                    if (y_data !== compare_y || y_n_data !== compare_n ||
                        y_row_group !== expected_group[4:0] ||
                        y_pair_index !== expected_pair[4:0] ||
                        y_row_valid !== ((partial_rows && expected_group == 24) ? 4'b0111 : 4'hf) ||
                        y_last !== (expected_pair == 31) || y_error !== 0) begin
                        $display("N5 Y MISMATCH entry=%0d group=%0d pair=%0d", received,
                                 expected_group, expected_pair);
                        $display("Y got=%h exp=%h", y_data, compare_y);
                        $fatal(1, "N5 residual Y or metadata mismatch");
                    end
                    received = received + 1;
                end

                if (dut.block_valid && dut.block_ready) begin
                    compare_maxima = partial_rows ? expected_partial_maxima[block_received] :
                                                   expected_maxima[block_received];
                    expected_group = (block_received / 2) % 32;
                    if (dut.block_maxima !== compare_maxima ||
                        dut.block_row_group !== expected_group[4:0] ||
                        dut.block_index !== (block_received % 2) ||
                        dut.block_row_valid !== ((partial_rows && block_received >= 48) ? 4'b0111 : 4'hf) ||
                        dut.block_last !== (block_received % 2))
                        $fatal(1, "Block max-abs/metadata mismatch block=%0d got_max=%h exp_max=%h",
                               block_received, dut.block_maxima, compare_maxima);
                    block_received = block_received + 1;
                end

                if (fill_fire) begin
                    compare_entry_data = partial_rows ? expected_partial_data[entry_received] :
                                                       expected_data[entry_received];
                    compare_entry_scale = partial_rows ? expected_partial_scale[entry_received] :
                                                        expected_scale[entry_received];
                    expected_group = (entry_received / 2) % 32;
                    if (fill_entry !== (expected_group*2 + entry_received%2) ||
                        fill_data !== compare_entry_data || fill_scale !== compare_entry_scale ||
                        fill_bank !== 1'b0 || fill_last !== (entry_received % 2)) begin
                        $display("N5 ENTRY MISMATCH index=%0d address=%0d", entry_received, fill_entry);
                        $display("scale got=%h exp=%h", fill_scale, compare_entry_scale);
                        $display("data got=%h exp=%h", fill_data, compare_entry_data);
                        $fatal(1, "N5 MXFP8 data/scale/address/last mismatch");
                    end
                    if (fill_last) last_count = last_count + 1;
                    entry_received = entry_received + 1;
                end

                if (cmd_fire) begin
                    if (previous_cmd_cycle >= 0 && cycle-previous_cmd_cycle > max_group_ii)
                        max_group_ii = cycle-previous_cmd_cycle;
                    previous_cmd_cycle = cycle;
                    group_at_slot[group_slot] = command_count;
                    command_count = command_count + 1;
                end
                if (x_fire) begin
                    input_started = 1;
                    if (drv_pair == 31)
                        last_x_cycle[drv_group] = cycle;
                end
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
                if (r_done_valid) begin
                    r_group = group_at_slot[r_done_slot];
                    if (r_group < 0 || r_group >= groups)
                        $fatal(1, "R done has no group slot=%0d", r_done_slot);
                    for (lane = 0; lane < 4; lane = lane + 1)
                        got_r[lane*18 +: 18] = dut.core.rsqrt_scheduler.r_ctx[r_done_slot][lane];
                    if (got_r !== expected_r[r_group])
                        $fatal(1, "Integrated R mismatch group=%0d", r_group);
                    current_stat_to_r = cycle - last_x_cycle[r_group];
                    if (current_stat_to_r < 0 || current_stat_to_r > 64)
                        $fatal(1, "STAT_TO_R_READY=%0d group=%0d", current_stat_to_r, r_group);
                    if (current_stat_to_r > max_stat_to_r)
                        max_stat_to_r = current_stat_to_r;
                    r_done_count = r_done_count + 1;
                end
                if (protocol_error)
                    $fatal(1, "Protocol error cycle=%0d", cycle);
            end
            if (watchdog >= 500000 || input_groups != groups || received != groups*32 ||
                entry_received != groups*2 || block_received != groups*2 || r_done_count != groups)
                $fatal(1, "Timeout input=%0d/%0d Y=%0d/%0d Entry=%0d/%0d Block=%0d/%0d R=%0d/%0d busy=%0d",
                       input_groups, groups, received, groups*32, entry_received, groups*2,
                       block_received, groups*2, r_done_count, groups, busy);
            if (last_count != groups || rsqrt_request_count !== groups*4)
                $fatal(1, "Count failure last=%0d requests=%0d", last_count, rsqrt_request_count);
`ifdef LN_Q88_LANE4
            if (require_full_rate && max_group_ii > 65)
                $fatal(1, "Lane4 rate failure idle=%0d maxII=%0d", idle_cycles, max_group_ii);
`else
            if (require_full_rate && (idle_cycles != 0 || max_group_ii != 32))
                $fatal(1, "Full-rate failure idle=%0d maxII=%0d", idle_cycles, max_group_ii);
`endif
            $display("PASS N5 groups=%0d random=%0d partial=%0d Y=%0d Entries=%0d idle=%0d maxII=%0d maxSTAT_R=%0d cycles=%0d",
                     groups, random_stalls, partial_rows, received, entry_received,
                     idle_cycles, max_group_ii, max_stat_to_r, cycle);
            @(negedge clk);
            group_valid = 0;
            x_valid = 0;
            y_ready = 0;
            fill_ready = 0;
            rst_n = 0;
        end
    endtask

    initial begin
        $readmemh("vxe_design/sim/vectors/n4/n4_x.mem", x_mem);
        $readmemh("vxe_design/sim/vectors/n4/n4_r.mem", expected_r);
        $readmemh("vxe_design/sim/vectors/n4/n4_n.mem", expected_n);
        $readmemh("vxe_design/sim/vectors/n4/n4_y.mem", expected_y);
        $readmemh("vxe_design/sim/vectors/n4/n4_gamma.mem", gamma_mem);
        $readmemh("vxe_design/sim/vectors/n4/n4_beta.mem", beta_mem);
        $readmemh("vxe_design/sim/vectors/n5/n5_entry_data.mem", expected_data);
        $readmemh("vxe_design/sim/vectors/n5/n5_entry_scale.mem", expected_scale);
        $readmemh("vxe_design/sim/vectors/n5/n5_entry_maxima.mem", expected_maxima);
        $readmemh("vxe_design/sim/vectors/n5/n5_partial_entry_data.mem", expected_partial_data);
        $readmemh("vxe_design/sim/vectors/n5/n5_partial_entry_scale.mem", expected_partial_scale);
        $readmemh("vxe_design/sim/vectors/n5/n5_partial_entry_maxima.mem", expected_partial_maxima);
        for (i = 0; i < 64; i = i + 1) begin
            gamma_flat[i*16 +: 16] = gamma_mem[i];
            beta_flat[i*16 +: 16] = beta_mem[i];
        end
        run_suite(64, 0, 1, 0);
        run_suite(MAX_GROUPS, 1, 0, 0);
        run_suite(25, 1, 0, 1);
        $display("LN_Q88_N5_ALL_PASS rows=4368 groups=1092 y_entries=34944 mxfp8_entries=2184 directed_rows=99 directed_entries=50");
        $finish;
    end
endmodule
