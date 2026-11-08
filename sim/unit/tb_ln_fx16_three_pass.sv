`timescale 1ns/1ps
module tb_ln_fx16_three_pass;
    localparam integer GROUPS = 151;
    localparam integer OK = 0;

    reg clk = 0;
    reg rst_n = 0;
    always #5 clk = ~clk;

    reg param_valid;
    wire param_ready;
    reg [4:0] param_ln_id;
    reg [5:0] param_index;
    reg [15:0] param_gamma, param_beta;
    reg param_last;
    reg group_valid;
    wire group_ready;
    reg [4:0] group_ln_id;
    reg [4:0] group_row_group;
    reg [3:0] group_row_valid;
    reg group_dst_bank;
    reg in_valid;
    wire in_ready;
    reg [127:0] in_data;
    reg [7:0] in_valid_mask;
    reg [4:0] in_row_group;
    reg [4:0] in_pair_index;
    reg in_last;
    wire y_valid;
    reg y_ready;
    wire [127:0] y_data;
    wire [7:0] y_valid_mask;
    wire [4:0] y_pair_index, y_row_group;
    wire y_last;
    wire done_valid;
    wire [4:0] done_row_group;
    wire busy;
    wire [63:0] mean_data, stat_rsqrt;
    wire [3:0] stat_constant;
    wire [135:0] block_max_abs;
    wire [11:0] error_code;
    wire protocol_error;

    ln_fx16_three_pass dut (
        .clk(clk), .rst_n(rst_n),
        .param_valid(param_valid), .param_ready(param_ready),
        .param_ln_id(param_ln_id), .param_index(param_index),
        .param_gamma(param_gamma), .param_beta(param_beta), .param_last(param_last),
        .group_valid(group_valid), .group_ready(group_ready),
        .group_ln_id(group_ln_id), .group_row_group(group_row_group),
        .group_row_valid(group_row_valid), .group_dst_bank(group_dst_bank),
        .in_valid(in_valid), .in_ready(in_ready), .in_data(in_data),
        .in_valid_mask(in_valid_mask), .in_row_group(in_row_group),
        .in_pair_index(in_pair_index), .in_last(in_last),
        .y_valid(y_valid), .y_ready(y_ready), .y_data(y_data),
        .y_valid_mask(y_valid_mask), .y_pair_index(y_pair_index),
        .y_row_group(y_row_group), .y_last(y_last),
        .done_valid(done_valid), .done_row_group(done_row_group), .busy(busy),
        .mean_data(mean_data), .stat_rsqrt(stat_rsqrt), .stat_constant(stat_constant),
        .block_max_abs(block_max_abs), .error_code(error_code),
        .protocol_error(protocol_error)
    );

    reg [127:0] vec_x [0:GROUPS*32-1];
    reg [127:0] vec_y [0:GROUPS*32-1];
    reg [31:0] vec_params [0:GROUPS*64-1];
    reg [19:0] vec_meta [0:GROUPS-1];
    reg [63:0] vec_mean [0:GROUPS-1];
    reg [143:0] vec_variance [0:GROUPS-1];
    reg [63:0] vec_rsqrt [0:GROUPS-1];
    reg [3:0] vec_constant [0:GROUPS-1];
    reg [15:0] vec_error [0:GROUPS-1];
    reg [159:0] vec_max [0:GROUPS-1];

    integer current_group;
    integer output_pairs;
    integer compared_pairs;
    integer compared_groups;
    integer error_groups;
    integer total_cycles;
    integer group_start_cycle;
    integer group_cycles [0:GROUPS-1];
    integer failures;
    integer stall_cycles;
    integer stability_checks;
    reg stall_active;
    reg [127:0] held_data;
    reg [7:0] held_mask;
    reg [4:0] held_pair, held_group;
    reg held_last;
    reg monitor_enable;
    reg expected_group_ok;
    integer row;
    integer block;
    integer code;

    task fail;
        input [8*160-1:0] message;
        begin
            failures = failures + 1;
            $display("FAIL group=%0d %0s", current_group, message);
            if (failures >= 20) begin
                $display("ABORT: too many mismatches");
                $finish(2);
            end
        end
    endtask

    function [7:0] expanded_valid;
        input [3:0] valid;
        begin
            expanded_valid = {{2{valid[3]}}, {2{valid[2]}}, {2{valid[1]}}, {2{valid[0]}}};
        end
    endfunction

    // Sample at the active edge, before DUT nonblocking updates. Thus a pair
    // recorded as stalled was actually stalled at the preceding rising edge.
    always @(posedge clk) begin
        if (!rst_n) begin
            total_cycles <= 0;
            stall_cycles <= 0;
            stability_checks <= 0;
            stall_active <= 1'b0;
        end else begin
            total_cycles <= total_cycles + 1;
            if (monitor_enable) begin
                if (stall_active) begin
                    stability_checks <= stability_checks + 1;
                    if (!y_valid || y_data !== held_data || y_valid_mask !== held_mask ||
                        y_pair_index !== held_pair || y_row_group !== held_group || y_last !== held_last)
                        fail("valid/data/metadata changed while previously stalled");
                end
                if (y_valid && y_ready) begin
                    if (expected_group_ok) begin
                        if (y_pair_index >= 32)
                            fail("output pair index out of range");
                        else if (y_data !== vec_y[current_group*32+y_pair_index]) begin
                            $display("Y MISMATCH group=%0d pair=%0d expected=%032x actual=%032x",
                                     current_group, y_pair_index,
                                     vec_y[current_group*32+y_pair_index], y_data);
                            fail("Y pair bit mismatch");
                        end
                        compared_pairs <= compared_pairs + 1;
                    end
                    if (y_valid_mask !== expanded_valid(vec_meta[current_group][3:0]))
                        fail("Y valid mask mismatch");
                    if (y_row_group !== vec_meta[current_group][9:4])
                        fail("Y row group mismatch");
                    if (y_last !== (y_pair_index == 31))
                        fail("Y last mismatch");
                    output_pairs <= output_pairs + 1;
                end
                if (y_valid && !y_ready)
                    stall_cycles <= stall_cycles + 1;
                stall_active <= y_valid && !y_ready;
                held_data <= y_data;
                held_mask <= y_valid_mask;
                held_pair <= y_pair_index;
                held_group <= y_row_group;
                held_last <= y_last;
            end else begin
                stall_active <= 1'b0;
            end
        end
    end

    // Drive backpressure between active edges; three- and eight-cycle bursts.
    always @(negedge clk) begin
        if (!rst_n)
            y_ready = 1'b0;
        else if ($test$plusargs("NO_BACKPRESSURE"))
            y_ready = 1'b1;
        else
            y_ready = !(((total_cycles % 17) >= 5 && (total_cycles % 17) <= 7) ||
                        ((total_cycles % 53) >= 21 && (total_cycles % 53) <= 28));
    end

    task load_parameters;
        input integer group;
        integer index;
        begin
            param_ln_id = vec_meta[group][16:12];
            param_valid = 1'b1;
            for (index = 0; index < 64; index = index + 1) begin
                param_index = index[5:0];
                param_gamma = vec_params[group*64+index][31:16];
                param_beta = vec_params[group*64+index][15:0];
                param_last = (index == 63);
                @(negedge clk);
                while (!param_ready) @(negedge clk);
            end
            param_valid = 1'b0;
            param_last = 1'b0;
        end
    endtask

    task run_group;
        input integer group;
        integer pair;
        integer watchdog;
        begin
            current_group = group;
            output_pairs = 0;
            stall_active = 0;
            expected_group_ok = 1'b1;
            for (row = 0; row < 4; row = row + 1)
                if (vec_meta[group][row] && vec_error[group][row*4 +: 4] != OK)
                    expected_group_ok = 1'b0;
            load_parameters(group);
            group_ln_id = vec_meta[group][16:12];
            group_row_group = vec_meta[group][9:4];
            group_row_valid = vec_meta[group][3:0];
            group_dst_bank = group[0];
            group_valid = 1'b1;
            @(negedge clk);
            group_valid = 1'b0;
            group_start_cycle = total_cycles;
            monitor_enable = 1'b1;

            in_row_group = vec_meta[group][9:4];
            in_valid_mask = expanded_valid(vec_meta[group][3:0]);
            in_valid = 1'b1;
            for (pair = 0; pair < 32; pair = pair + 1) begin
                while (!in_ready) @(negedge clk);
                in_pair_index = pair[4:0];
                in_data = vec_x[group*32+pair];
                in_last = (pair == 31);
                @(negedge clk);
            end
            in_valid = 1'b0;
            in_last = 1'b0;

            watchdog = 0;
            while (!done_valid && watchdog < 3000) begin
                @(negedge clk);
                watchdog = watchdog + 1;
            end
            if (!done_valid) begin
                fail("timeout waiting for done");
                $finish(2);
            end
            if (done_row_group !== vec_meta[group][9:4])
                fail("done row group mismatch");
            group_cycles[group] = total_cycles - group_start_cycle;

            // The scalar golden evaluates every row independently; the RTL
            // aborts a group at the first error. Later unprocessed rows are OK.
            watchdog = 4;
            for (row = 0; row < 4; row = row + 1)
                if (watchdog == 4 && vec_meta[group][row] &&
                    vec_error[group][row*4 +: 4] != OK)
                    watchdog = row;
            for (row = 0; row < 4; row = row + 1) begin
                if (row <= watchdog && vec_meta[group][row]) begin
                    code = vec_error[group][row*4 +: 4];
                    if (error_code[row*3 +: 3] !== code[2:0]) begin
                        $display("ERROR MISMATCH group=%0d row=%0d expected=%0d actual=%0d",
                                 group, row, code, error_code[row*3 +: 3]);
                        fail("row error code mismatch");
                    end
                    if (code == OK) begin
                        if (mean_data[row*16 +: 16] !== vec_mean[group][row*16 +: 16])
                            fail("mean mismatch");
                        if (stat_rsqrt[row*16 +: 16] !== vec_rsqrt[group][row*16 +: 16]) begin
                            $display("RSQRT MISMATCH group=%0d row=%0d V=%09x expected=%04x actual=%04x",
                                     group, row, vec_variance[group][row*36 +: 36],
                                     vec_rsqrt[group][row*16 +: 16], stat_rsqrt[row*16 +: 16]);
                            fail("rsqrt mismatch");
                        end
                        if (stat_constant[row] !== vec_constant[group][row])
                            fail("constant flag mismatch");
                    end
                end
            end
            if (expected_group_ok) begin
                if (output_pairs != 32)
                    fail("wrong accepted output pair count");
                for (row = 0; row < 4; row = row + 1)
                    if (vec_meta[group][row])
                        for (block = 0; block < 2; block = block + 1)
                            if (block_max_abs[(row*2+block)*17 +: 17] !==
                                vec_max[group][(row*2+block)*20 +: 17]) begin
                                $display("MAX MISMATCH group=%0d row=%0d block=%0d expected=%0d actual=%0d",
                                    group, row, block,
                                    vec_max[group][(row*2+block)*20 +: 17],
                                    block_max_abs[(row*2+block)*17 +: 17]);
                                fail("per-block max-abs mismatch");
                            end
                // White-box readback proves that PASS2 overwrote every X pair
                // with the accepted Y pair, including the final three-row group.
                for (pair = 0; pair < 32; pair = pair + 1)
                    if (dut.row_mem[pair] !== vec_y[group*32+pair])
                        fail("in-place row-buffer readback mismatch");
                compared_groups = compared_groups + 1;
            end else begin
                error_groups = error_groups + 1;
            end
            if (protocol_error)
                fail("unexpected sticky protocol error");
            monitor_enable = 1'b0;
            @(negedge clk);
            if (group % 16 == 0 || group == GROUPS-1)
                $display("PROGRESS group=%0d/%0d cycles=%0d failures=%0d",
                         group+1, GROUPS, group_cycles[group], failures);
        end
    endtask

    integer group;
    initial begin
        $readmemh("vxe_design/vectors/ln_x.mem", vec_x);
        $readmemh("vxe_design/vectors/ln_y.mem", vec_y);
        $readmemh("vxe_design/vectors/ln_params.mem", vec_params);
        $readmemh("vxe_design/vectors/ln_meta.mem", vec_meta);
        $readmemh("vxe_design/vectors/ln_mean.mem", vec_mean);
        $readmemh("vxe_design/vectors/ln_variance.mem", vec_variance);
        $readmemh("vxe_design/vectors/ln_rsqrt.mem", vec_rsqrt);
        $readmemh("vxe_design/vectors/ln_constant.mem", vec_constant);
        $readmemh("vxe_design/vectors/ln_error.mem", vec_error);
        $readmemh("vxe_design/vectors/ln_max.mem", vec_max);
        param_valid = 0;
        group_valid = 0;
        in_valid = 0;
        param_last = 0;
        in_last = 0;
        monitor_enable = 0;
        current_group = 0;
        compared_pairs = 0;
        compared_groups = 0;
        error_groups = 0;
        failures = 0;
        group_dst_bank = 0;
        repeat (5) @(negedge clk);
        rst_n = 1;
        repeat (2) @(negedge clk);
        for (group = 0; group < GROUPS; group = group + 1)
            run_group(group);
        $display("SUMMARY status=%0s groups=%0d good_groups=%0d error_groups=%0d compared_pairs=%0d stall_cycles=%0d stability_checks=%0d failures=%0d cycles=%0d",
                 failures == 0 ? "PASS" : "FAIL", GROUPS, compared_groups,
                 error_groups, compared_pairs, stall_cycles, stability_checks,
                 failures, total_cycles);
        for (group = 0; group < GROUPS; group = group + 1)
            $display("GROUP_CYCLES index=%0d cycles=%0d", group, group_cycles[group]);
        $finish(failures == 0 ? 0 : 1);
    end

    initial begin
        #10000000;
        $display("GLOBAL TIMEOUT");
        $finish(2);
    end
endmodule
