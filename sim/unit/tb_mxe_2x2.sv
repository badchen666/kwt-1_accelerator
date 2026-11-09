`timescale 1ns/1ps
module tb_mxe_2x2;
    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg rst_n = 1'b0;
    reg valid_in = 1'b0;
    reg last_in = 1'b0;
    reg [511:0] activation_in = {64{8'h38}};
    reg [15:0] scale_activation_in = {2{8'h7f}};
    reg activation_wr_en = 1'b0;
    reg activation_wr_bank = 1'b0;
    reg activation_wr_addr = 1'b0;
    reg activation_rd_bank = 1'b0;
    reg activation_rd_base = 1'b0;
    reg [511:0] weight_in = {64{8'h38}};
    reg [15:0] scale_weight_in = {2{8'h7f}};
    reg weight_wr_en = 1'b0;
    reg weight_wr_bank = 1'b0;
    reg weight_wr_addr = 1'b0;
    reg weight_rd_bank = 1'b0;
    reg weight_rd_base = 1'b0;
    reg result_fmt = 1'b0;

    wire [127:0] data_out;
    wire [1:0] valid_out;
    wire [4*65-1:0] acc65_sum_out;
    wire [3:0] acc65_is_nan;
    wire [3:0] acc65_is_overflow;
    wire acc65_valid_out;
    wire [4:0] acc65_row_group, fp32_row_group;
    wire [5:0] acc65_col_tile, fp32_col_tile;
    wire [3:0] acc65_row_valid, acc65_col_valid;
    wire [3:0] fp32_row_valid, fp32_col_valid;
    wire acc65_last, fp32_last;

    mxfp8_4mxe_top #(
        .K_MAX(32), .N_MAX(2), .NUM_MXE(2), .MXE_LANES(2)
    ) dut (
        .clk(clk), .rst_n(rst_n), .valid_in(valid_in), .last_in(last_in),
        .activation_in(activation_in), .scale_activation_in(scale_activation_in),
        .activation_reuse_buffer_wr_en(activation_wr_en),
        .activation_reuse_buffer_wr_bank(activation_wr_bank),
        .activation_reuse_buffer_wr_addr(activation_wr_addr),
        .activation_reuse_buffer_bank(activation_rd_bank),
        .activation_reuse_buffer_rd_base(activation_rd_base),
        .weight_in(weight_in), .scale_weight_in(scale_weight_in),
        .weight_reuse_buffer_wr_en(weight_wr_en),
        .weight_reuse_buffer_wr_bank(weight_wr_bank),
        .weight_reuse_buffer_wr_addr(weight_wr_addr),
        .weight_reuse_buffer_bank(weight_rd_bank),
        .weight_reuse_buffer_rd_base(weight_rd_base),
        .result_fmt(result_fmt), .tile_row_group(5'd0), .tile_col_tile(6'd0),
        .tile_row_valid(4'b0011), .tile_col_valid(4'b0011), .tile_last(1'b1),
        .data_out(data_out), .valid_out(valid_out),
        .acc65_sum_out(acc65_sum_out), .acc65_is_nan(acc65_is_nan),
        .acc65_is_overflow(acc65_is_overflow), .acc65_valid_out(acc65_valid_out),
        .acc65_row_group(acc65_row_group), .acc65_col_tile(acc65_col_tile),
        .acc65_row_valid(acc65_row_valid), .acc65_col_valid(acc65_col_valid),
        .acc65_last(acc65_last), .fp32_row_group(fp32_row_group),
        .fp32_col_tile(fp32_col_tile), .fp32_row_valid(fp32_row_valid),
        .fp32_col_valid(fp32_col_valid), .fp32_last(fp32_last)
    );

    task automatic run_case(input reg fmt);
        integer lane;
        integer timeout;
        begin
            rst_n = 1'b0;
            valid_in = 1'b0;
            last_in = 1'b0;
            activation_wr_en = 1'b0;
            weight_wr_en = 1'b0;
            result_fmt = fmt;
            repeat (3) @(posedge clk);
            @(negedge clk);
            activation_wr_en = 1'b1;
            weight_wr_en = 1'b1;
            rst_n = 1'b1;
            @(negedge clk);
            activation_wr_en = 1'b0;
            weight_wr_en = 1'b0;
            valid_in = 1'b1;
            last_in = 1'b1;
            @(negedge clk);
            valid_in = 1'b0;
            last_in = 1'b0;
            timeout = 0;
            if (!fmt) begin
                while (valid_out != 2'b11 && timeout < 80) begin
                    @(posedge clk); timeout = timeout + 1;
                end
                if (valid_out != 2'b11) $fatal(1, "FP32 output timeout");
                for (lane = 0; lane < 4; lane = lane + 1)
                    if (data_out[lane*32 +: 32] !== 32'h42000000)
                        $fatal(1, "FP32 lane %0d mismatch: %h", lane,
                               data_out[lane*32 +: 32]);
            end else begin
                while (!acc65_valid_out && timeout < 80) begin
                    @(posedge clk); timeout = timeout + 1;
                end
                if (!acc65_valid_out) $fatal(1, "ACC65 output timeout");
                for (lane = 0; lane < 4; lane = lane + 1) begin
                    if (acc65_sum_out[lane*65 +: 65] !== 65'h20_0000_0000)
                        $fatal(1, "ACC65 lane %0d mismatch: %h", lane,
                               acc65_sum_out[lane*65 +: 65]);
                    if (acc65_is_nan[lane] || acc65_is_overflow[lane])
                        $fatal(1, "Unexpected ACC65 error flags");
                end
            end
        end
    endtask

    initial begin
        run_case(1'b0);
        run_case(1'b1);
        $display("MXE_2X2_HALF_WIDTH_BUFFER_PASS: four FP32/ACC65 lanes match 32.0 dot product");
        $finish;
    end
endmodule
