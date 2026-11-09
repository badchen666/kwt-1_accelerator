`timescale 1ns/1ps
module tb_dma_entry_packer_2x2;
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst_n = 0;

    reg wa_start = 0;
    wire wa_start_ready, wa_busy, wa_done, wa_error;
    wire wa_req_valid, wa_req_last;
    wire [31:0] wa_req_addr;
    reg wa_resp_valid = 0;
    reg [255:0] wa_resp_data = 0;
    reg wa_resp_last = 0;
    wire wa_fill_valid, wa_fill_last;
    wire [6:0] wa_fill_entry;
    wire [511:0] wa_fill_data;
    wire [15:0] wa_fill_scale;
    integer wa_fills = 0;

    dma_weight_adapter u_weight (
        .clk(clk), .rst_n(rst_n), .start_valid(wa_start), .start_ready(wa_start_ready),
        .cfg_src_base(32'h100), .cfg_src_stride(32'd128), .cfg_block_count(16'd3),
        .cfg_dst_bank(1'b1), .cfg_dst_entry(7'd4), .cfg_priority(2'd0),
        .buffer_active_bank(1'b0), .abort(1'b0), .busy(wa_busy),
        .done_valid(wa_done), .error_valid(wa_error), .error_code(), .error_addr(),
        .mem_rd_req_valid(wa_req_valid), .mem_rd_req_ready(1'b1),
        .mem_rd_req_addr(wa_req_addr), .mem_rd_req_last(wa_req_last),
        .mem_rd_req_priority(), .mem_rd_req_credit(), .mem_rd_resp_valid(wa_resp_valid),
        .mem_rd_resp_data(wa_resp_data), .mem_rd_resp_last(wa_resp_last),
        .fill_valid(wa_fill_valid), .fill_bank(), .fill_entry(wa_fill_entry),
        .fill_data(wa_fill_data), .fill_scale(wa_fill_scale), .fill_last(wa_fill_last)
    );

    function [255:0] code_value(input integer block);
        code_value = {8{32'h10000000 + block}};
    endfunction
    function [7:0] scale_value(input integer block);
        scale_value = 8'h80 + block;
    endfunction

    always @(posedge clk) begin
        wa_resp_valid <= wa_req_valid;
        wa_resp_last <= wa_req_last;
        if (wa_req_valid) begin
            if (wa_req_addr[6])
                wa_resp_data <= {248'd0, scale_value((wa_req_addr - 32'h100) >> 7)};
            else
                wa_resp_data <= code_value((wa_req_addr - 32'h100) >> 7);
        end
        if (wa_error) $fatal(1, "Weight adapter reported an error");
        if (wa_fill_valid) begin
            case (wa_fills)
                0: begin
                    if (wa_fill_entry != 4 || wa_fill_last ||
                        wa_fill_data !== {code_value(1), code_value(0)} ||
                        wa_fill_scale !== {scale_value(1), scale_value(0)})
                        $fatal(1, "Weight entry 0 mismatch");
                end
                1: begin
                    if (wa_fill_entry != 5 || !wa_fill_last ||
                        wa_fill_data !== {256'd0, code_value(2)} ||
                        wa_fill_scale !== {8'd0, scale_value(2)})
                        $fatal(1, "Weight entry 1 mismatch");
                end
                default: $fatal(1, "Unexpected extra weight entry");
            endcase
            wa_fills <= wa_fills + 1;
        end
    end

    reg qp_start = 0;
    wire qp_start_ready, qp_done, qp_error;
    reg qp_data_valid = 0, qp_scale_valid = 0;
    reg [255:0] qp_data = 0;
    reg [7:0] qp_scale = 0;
    wire qp_data_ready, qp_scale_ready;
    wire qp_fill_valid, qp_fill_last;
    wire [6:0] qp_fill_entry;
    wire [511:0] qp_fill_data;
    wire [15:0] qp_fill_scale;
    integer qp_fills = 0;

    dma_quant_buffer_packer u_quant (
        .clk(clk), .rst_n(rst_n), .start_valid(qp_start), .start_ready(qp_start_ready),
        .cfg_block_count(16'd3), .cfg_dst_is_weight(1'b0), .cfg_dst_bank(1'b1),
        .cfg_dst_entry(7'd8), .weight_active_bank(1'b0), .activation_active_bank(1'b0),
        .abort(1'b0), .busy(), .done_valid(qp_done), .error_valid(qp_error), .error_code(),
        .data_valid(qp_data_valid), .data_ready(qp_data_ready), .data(qp_data),
        .scale_valid(qp_scale_valid), .scale_ready(qp_scale_ready), .scale(qp_scale),
        .fill_valid(qp_fill_valid), .fill_is_weight(), .fill_bank(), .fill_entry(qp_fill_entry),
        .fill_data(qp_fill_data), .fill_scale(qp_fill_scale), .fill_last(qp_fill_last)
    );

    always @(posedge clk) begin
        if (qp_error) $fatal(1, "Quant packer reported an error");
        if (qp_fill_valid) begin
            case (qp_fills)
                0: begin
                    if (qp_fill_entry != 8 || qp_fill_last ||
                        qp_fill_data !== {code_value(5), code_value(4)} ||
                        qp_fill_scale !== {scale_value(5), scale_value(4)})
                        $fatal(1, "Quant entry 0 mismatch");
                end
                1: begin
                    if (qp_fill_entry != 9 || !qp_fill_last ||
                        qp_fill_data !== {256'd0, code_value(6)} ||
                        qp_fill_scale !== {8'd0, scale_value(6)})
                        $fatal(1, "Quant entry 1 mismatch");
                end
                default: $fatal(1, "Unexpected extra quant entry");
            endcase
            qp_fills <= qp_fills + 1;
        end
    end

    integer block;
    integer timeout;
    initial begin
        repeat (3) @(posedge clk);
        @(negedge clk); rst_n = 1; wa_start = 1;
        @(negedge clk); wa_start = 0;
        timeout = 0;
        while (!wa_done && timeout < 100) begin @(posedge clk); timeout = timeout + 1; end
        if (!wa_done || wa_fills != 2) $fatal(1, "Weight adapter did not finish cleanly");

        @(negedge clk); qp_start = 1;
        @(negedge clk); qp_start = 0;
        for (block = 0; block < 3; block = block + 1) begin
            @(negedge clk);
            while (!qp_data_ready || !qp_scale_ready) @(negedge clk);
            qp_data_valid = 1; qp_scale_valid = 1;
            qp_data = code_value(block + 4); qp_scale = scale_value(block + 4);
            @(negedge clk);
            qp_data_valid = 0; qp_scale_valid = 0;
        end
        timeout = 0;
        while (!qp_done && timeout < 100) begin @(posedge clk); timeout = timeout + 1; end
        if (!qp_done || qp_fills != 2) $fatal(1, "Quant packer did not finish cleanly");
        $display("DMA_ENTRY_PACKER_2X2_PASS: 528-bit entries and odd-tail zero padding match");
        $finish;
    end

    initial begin
        #20000;
        $fatal(1, "Testbench watchdog: wa_fills=%0d qp_fills=%0d data_count=%0d scale_count=%0d",
               wa_fills, qp_fills, u_quant.data_count, u_quant.scale_count);
    end
endmodule
