`timescale 1ns/1ps
module tb_ffn1_q88_gelu_mxfp8;
    localparam integer TILES = 1600;
    localparam integer VECTORS = 3200;
    localparam integer ENTRIES = 200;
    reg clk = 0;
    reg rst_n = 0;
    always #5 clk = ~clk;

    reg acc_valid;
    wire acc_ready;
    reg [16*65-1:0] acc_sum;
    reg [15:0] acc_is_nan, acc_is_overflow;
    reg [4:0] acc_row_group;
    reg [5:0] acc_col_tile;
    reg [3:0] acc_row_valid, acc_col_valid;
    reg acc_last;
    reg [4095:0] bias_flat;
    reg dst_bank;
    wire fill_valid;
    reg fill_ready;
    wire fill_bank;
    wire [7:0] fill_entry;
    wire [1023:0] fill_data;
    wire [31:0] fill_scale;
    wire fill_last;
    wire protocol_error, numeric_error, busy;
    wire dbg_hidden_valid;
    wire [255:0] dbg_hidden_data;
    wire [31:0] dbg_hidden_error;
    wire dbg_gelu_valid, dbg_gelu_accept;
    wire [127:0] dbg_gelu_data;
    wire [4:0] dbg_gelu_row_group;
    wire [6:0] dbg_gelu_pair_index;

    reg [1039:0] acc_mem [0:TILES-1];
    reg [255:0] hidden_mem [0:TILES-1];
    reg [15:0] bias_mem [0:255];
    reg [127:0] gelu_mem [0:VECTORS-1];
    reg [1023:0] entry_data_mem [0:ENTRIES-1];
    reg [31:0] entry_scale_mem [0:ENTRIES-1];

    integer drive_count, gelu_count, entry_count, cycle, watchdog, index;
    integer fill_stall_count, input_bubble_count;
    reg [31:0] prng;
    reg previous_fill_stall;
    reg stalled_fill_bank, stalled_fill_last;
    reg [7:0] stalled_fill_entry;
    reg [1023:0] stalled_fill_data;
    reg [31:0] stalled_fill_scale;

    ffn1_q88_gelu_mxfp8_top dut (
        .clk(clk), .rst_n(rst_n), .acc_valid(acc_valid), .acc_ready(acc_ready),
        .acc_sum(acc_sum), .acc_is_nan(acc_is_nan), .acc_is_overflow(acc_is_overflow),
        .acc_row_group(acc_row_group), .acc_col_tile(acc_col_tile),
        .acc_row_valid(acc_row_valid), .acc_col_valid(acc_col_valid), .acc_last(acc_last),
        .bias_flat(bias_flat), .dst_bank(dst_bank), .fill_valid(fill_valid),
        .fill_ready(fill_ready), .fill_bank(fill_bank), .fill_entry(fill_entry),
        .fill_data(fill_data), .fill_scale(fill_scale), .fill_last(fill_last),
        .protocol_error(protocol_error), .numeric_error(numeric_error), .busy(busy),
        .dbg_hidden_valid(dbg_hidden_valid), .dbg_hidden_data(dbg_hidden_data),
        .dbg_hidden_error(dbg_hidden_error), .dbg_gelu_valid(dbg_gelu_valid),
        .dbg_gelu_accept(dbg_gelu_accept), .dbg_gelu_data(dbg_gelu_data),
        .dbg_gelu_row_group(dbg_gelu_row_group), .dbg_gelu_pair_index(dbg_gelu_pair_index)
    );

    always @* begin
        for (index = 0; index < 256; index = index + 1)
            bias_flat[index*16 +: 16] = bias_mem[index];
    end

    task run_suite(input integer random_mode);
        begin
            rst_n = 0;
            acc_valid = 0;
            acc_sum = 0;
            acc_is_nan = 0;
            acc_is_overflow = 0;
            acc_row_group = 0;
            acc_col_tile = 0;
            acc_row_valid = 0;
            acc_col_valid = 0;
            acc_last = 0;
            dst_bank = 0;
            fill_ready = 0;
            drive_count = 0;
            gelu_count = 0;
            entry_count = 0;
            cycle = 0;
            watchdog = 0;
            fill_stall_count = 0;
            input_bubble_count = 0;
            previous_fill_stall = 0;
            prng = 32'h51f15e5d;
            repeat (4) @(posedge clk);
            @(negedge clk);
            rst_n = 1;
            while ((entry_count < ENTRIES || busy) && watchdog < 300000) begin
                @(negedge clk);
                watchdog = watchdog + 1;
                prng = prng * 32'd1664525 + 32'd1013904223;
                fill_ready = random_mode ?
                    ((prng[2:0] != 0 || !fill_valid) && (cycle % 5 >= 2 || !fill_valid)) : 1'b1;
                acc_valid = drive_count < TILES && (!random_mode || prng[5:3] != 0);
                acc_sum = acc_mem[drive_count < TILES ? drive_count : 0];
                acc_row_group = (drive_count < TILES ? drive_count : 0) / 64;
                acc_col_tile = (drive_count < TILES ? drive_count : 0) % 64;
                acc_row_valid = acc_row_group == 24 ? 4'b0111 : 4'b1111;
                acc_col_valid = 4'b1111;
                acc_last = acc_col_tile == 63;
                if (drive_count < TILES && !acc_valid)
                    input_bubble_count = input_bubble_count + 1;

                @(posedge clk);
                cycle = cycle + 1;
                if (fill_valid && !fill_ready)
                    fill_stall_count = fill_stall_count + 1;
                if (previous_fill_stall && (!fill_valid || fill_bank !== stalled_fill_bank ||
                    fill_entry !== stalled_fill_entry || fill_data !== stalled_fill_data ||
                    fill_scale !== stalled_fill_scale || fill_last !== stalled_fill_last))
                    $fatal(1, "FFN Entry changed while stalled suite=%0d entry=%0d",
                           random_mode, entry_count);
                previous_fill_stall = fill_valid && !fill_ready;
                stalled_fill_bank = fill_bank;
                stalled_fill_entry = fill_entry;
                stalled_fill_data = fill_data;
                stalled_fill_scale = fill_scale;
                stalled_fill_last = fill_last;

                if (dbg_hidden_valid) begin
                    if (drive_count >= TILES || dbg_hidden_data !== hidden_mem[drive_count] ||
                        dbg_hidden_error !== 0)
                        $fatal(1, "FFN hidden mismatch suite=%0d tile=%0d got=%h expected=%h error=%h",
                               random_mode, drive_count, dbg_hidden_data,
                               hidden_mem[drive_count < TILES ? drive_count : 0], dbg_hidden_error);
                end
                if (acc_valid && acc_ready)
                    drive_count = drive_count + 1;
                if (dbg_gelu_accept) begin
                    if (gelu_count >= VECTORS || dbg_gelu_data !== gelu_mem[gelu_count] ||
                        dbg_gelu_row_group !== gelu_count / 128 ||
                        dbg_gelu_pair_index !== gelu_count % 128)
                        $fatal(1, "FFN GELU mismatch suite=%0d vector=%0d got=%h expected=%h tag=%0d/%0d",
                               random_mode, gelu_count, dbg_gelu_data,
                               gelu_mem[gelu_count < VECTORS ? gelu_count : 0],
                               dbg_gelu_row_group, dbg_gelu_pair_index);
                    gelu_count = gelu_count + 1;
                end
                if (fill_valid && fill_ready) begin
                    if (entry_count >= ENTRIES || fill_entry !== entry_count ||
                        fill_data !== entry_data_mem[entry_count] ||
                        fill_scale !== entry_scale_mem[entry_count] || fill_bank !== 0 ||
                        fill_last !== (entry_count % 8 == 7)) begin
                        $display("FFN ENTRY DATA GOT=%h", fill_data);
                        $display("FFN ENTRY DATA EXP=%h", entry_data_mem[entry_count]);
                        $fatal(1, "FFN Entry mismatch suite=%0d entry=%0d address=%0d scale=%h/%h",
                               random_mode, entry_count, fill_entry, fill_scale,
                               entry_scale_mem[entry_count < ENTRIES ? entry_count : 0]);
                    end
                    entry_count = entry_count + 1;
                end
                if (protocol_error || numeric_error)
                    $fatal(1, "FFN protocol/numeric error suite=%0d cycle=%0d protocol=%0d numeric=%0d",
                           random_mode, cycle, protocol_error, numeric_error);
            end
            if (watchdog >= 300000 || drive_count != TILES || gelu_count != VECTORS ||
                entry_count != ENTRIES || busy)
                $fatal(1, "FFN timeout suite=%0d drive=%0d gelu=%0d entry=%0d busy=%0d",
                       random_mode, drive_count, gelu_count, entry_count, busy);
            if (random_mode && (fill_stall_count == 0 || input_bubble_count == 0))
                $fatal(1, "FFN random suite did not exercise stalls/bubbles fill=%0d input=%0d",
                       fill_stall_count, input_bubble_count);
            $display("FFN1_Q88_SUITE_PASS random=%0d tiles=%0d gelu=%0d entries=%0d cycles=%0d fill_stalls=%0d input_bubbles=%0d",
                     random_mode, drive_count, gelu_count, entry_count, cycle,
                     fill_stall_count, input_bubble_count);
        end
    endtask

    initial begin
        $readmemh("vxe_design/sim/vectors/ffn1_q88/ffn1_acc65.mem", acc_mem);
        $readmemh("vxe_design/sim/vectors/ffn1_q88/ffn1_hidden.mem", hidden_mem);
        $readmemh("vxe_design/sim/vectors/ffn1_q88/ffn1_bias.mem", bias_mem);
        $readmemh("vxe_design/sim/vectors/ffn1_q88/ffn1_gelu.mem", gelu_mem);
        $readmemh("vxe_design/sim/vectors/ffn1_q88/ffn1_entry_data.mem", entry_data_mem);
        $readmemh("vxe_design/sim/vectors/ffn1_q88/ffn1_entry_scale.mem", entry_scale_mem);
        run_suite(0);
        run_suite(1);
        $display("FFN1_Q88_GELU_MXFP8_RTL_PASS tiles=%0d gelu=%0d entries=%0d suites=2 mismatches=0",
                 TILES, VECTORS, ENTRIES);
        $finish;
    end
endmodule
