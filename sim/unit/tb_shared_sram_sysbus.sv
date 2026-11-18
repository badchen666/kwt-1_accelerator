`timescale 1ns/1ps
module tb_shared_sram_sysbus;
    reg clk = 0;
    reg rst_n = 0;
    always #5 clk = ~clk;

    reg mem_rd_req_valid = 0;
    wire mem_rd_req_ready;
    reg [31:0] mem_rd_req_addr = 0;
    reg [7:0] mem_rd_req_tag = 0;
    reg mem_rd_req_last = 0;
    wire mem_rd_resp_valid;
    wire [255:0] mem_rd_resp_data;
    wire [7:0] mem_rd_resp_tag;
    wire mem_rd_resp_last;
    wire rd_error_valid;
    wire [31:0] rd_error_addr;
    reg mem_wr_req_valid = 0;
    wire mem_wr_req_ready;
    reg [31:0] mem_wr_req_addr = 0;
    reg [255:0] mem_wr_req_data = 0;
    reg [31:0] mem_wr_req_strb = 0;
    wire wr_error_valid;
    wire [31:0] wr_error_addr;

    wire dma_cmd_valid, dma_cmd_ready, dma_cmd_read;
    wire [31:0] dma_cmd_addr, dma_cmd_wdata;
    wire [3:0] dma_cmd_wmask;
    wire dma_rsp_valid, dma_rsp_ready, dma_rsp_err;
    wire [31:0] dma_rsp_rdata;

    reg host_cmd_valid = 0;
    wire host_cmd_ready;
    reg host_cmd_read = 0;
    reg [31:0] host_cmd_addr = 0, host_cmd_wdata = 0;
    reg [3:0] host_cmd_wmask = 0;
    wire host_rsp_valid, host_rsp_err;
    reg host_rsp_ready = 1;
    wire [31:0] host_rsp_rdata;

    dma_sram_adapter u_adapter (
        .clk(clk), .rst_n(rst_n),
        .mem_rd_req_valid(mem_rd_req_valid), .mem_rd_req_ready(mem_rd_req_ready),
        .mem_rd_req_addr(mem_rd_req_addr), .mem_rd_req_tag(mem_rd_req_tag),
        .mem_rd_req_last(mem_rd_req_last), .mem_rd_resp_valid(mem_rd_resp_valid),
        .mem_rd_resp_data(mem_rd_resp_data), .mem_rd_resp_tag(mem_rd_resp_tag),
        .mem_rd_resp_last(mem_rd_resp_last), .rd_error_valid(rd_error_valid),
        .rd_error_addr(rd_error_addr), .mem_wr_req_valid(mem_wr_req_valid),
        .mem_wr_req_ready(mem_wr_req_ready), .mem_wr_req_addr(mem_wr_req_addr),
        .mem_wr_req_data(mem_wr_req_data), .mem_wr_req_strb(mem_wr_req_strb),
        .wr_error_valid(wr_error_valid), .wr_error_addr(wr_error_addr),
        .sysbus_cmd_valid(dma_cmd_valid), .sysbus_cmd_ready(dma_cmd_ready),
        .sysbus_cmd_read(dma_cmd_read), .sysbus_cmd_addr(dma_cmd_addr),
        .sysbus_cmd_wdata(dma_cmd_wdata), .sysbus_cmd_wmask(dma_cmd_wmask),
        .sysbus_rsp_valid(dma_rsp_valid), .sysbus_rsp_ready(dma_rsp_ready),
        .sysbus_rsp_rdata(dma_rsp_rdata), .sysbus_rsp_err(dma_rsp_err)
    );

    shared_sram_sysbus_bridge u_bridge (
        .clk(clk), .rst_n(rst_n),
        .dma_sysbus_cmd_valid(dma_cmd_valid), .dma_sysbus_cmd_ready(dma_cmd_ready),
        .dma_sysbus_cmd_read(dma_cmd_read), .dma_sysbus_cmd_addr(dma_cmd_addr),
        .dma_sysbus_cmd_wdata(dma_cmd_wdata), .dma_sysbus_cmd_wmask(dma_cmd_wmask),
        .dma_sysbus_rsp_valid(dma_rsp_valid), .dma_sysbus_rsp_ready(dma_rsp_ready),
        .dma_sysbus_rsp_rdata(dma_rsp_rdata), .dma_sysbus_rsp_err(dma_rsp_err),
        .host_sysbus_cmd_valid(host_cmd_valid), .host_sysbus_cmd_ready(host_cmd_ready),
        .host_sysbus_cmd_read(host_cmd_read), .host_sysbus_cmd_addr(host_cmd_addr),
        .host_sysbus_cmd_wdata(host_cmd_wdata), .host_sysbus_cmd_wmask(host_cmd_wmask),
        .host_sysbus_rsp_valid(host_rsp_valid), .host_sysbus_rsp_ready(host_rsp_ready),
        .host_sysbus_rsp_rdata(host_rsp_rdata), .host_sysbus_rsp_err(host_rsp_err)
    );

    task automatic wide_write(input [31:0] addr, input [255:0] data, input [31:0] strb);
        begin
            @(negedge clk);
            mem_wr_req_addr = addr; mem_wr_req_data = data; mem_wr_req_strb = strb;
            mem_wr_req_valid = 1;
            do @(posedge clk); while (!mem_wr_req_ready);
            @(negedge clk);
            mem_wr_req_valid = 0; mem_wr_req_strb = 0;
            while (u_adapter.busy) @(negedge clk);
        end
    endtask

    task automatic wide_read(input [31:0] addr, input [7:0] tag,
                             input last, output [255:0] data);
        begin
            @(negedge clk);
            mem_rd_req_addr = addr; mem_rd_req_tag = tag; mem_rd_req_last = last;
            mem_rd_req_valid = 1;
            do @(posedge clk); while (!mem_rd_req_ready);
            @(negedge clk);
            mem_rd_req_valid = 0;
            while (!mem_rd_resp_valid) @(negedge clk);
            data = mem_rd_resp_data;
            if (mem_rd_resp_tag !== tag || mem_rd_resp_last !== last)
                $fatal(1, "wide read tag/last mismatch");
        end
    endtask

    task automatic host_write(input [31:0] addr, input [31:0] data, input [3:0] mask);
        begin
            @(negedge clk);
            host_cmd_addr = addr; host_cmd_wdata = data; host_cmd_wmask = mask;
            host_cmd_read = 0; host_cmd_valid = 1;
            do @(posedge clk); while (!host_cmd_ready);
            @(negedge clk);
            host_cmd_valid = 0; host_cmd_wmask = 0;
            while (!host_rsp_valid) @(negedge clk);
            if (host_rsp_err) $fatal(1, "unexpected host write error");
        end
    endtask

    task automatic host_read(input [31:0] addr, output [31:0] data);
        begin
            @(negedge clk);
            host_cmd_addr = addr; host_cmd_read = 1; host_cmd_valid = 1;
            do @(posedge clk); while (!host_cmd_ready);
            @(negedge clk);
            host_cmd_valid = 0;
            while (!host_rsp_valid) @(negedge clk);
            data = host_rsp_rdata;
            if (host_rsp_err) $fatal(1, "unexpected host read error");
            @(negedge clk);
            host_cmd_read = 0;
        end
    endtask

    reg [255:0] pattern0, pattern1, expected, observed;
    reg [31:0] word, held_word;
    integer i;
    integer dma_write_cmd_count = 0;
    integer zero_mask_cmd_count = 0;
    integer before_count;
    always @(posedge clk) begin
        if (rst_n && dma_cmd_valid && dma_cmd_ready && !dma_cmd_read) begin
            dma_write_cmd_count <= dma_write_cmd_count + 1;
            if (dma_cmd_wmask == 4'd0)
                zero_mask_cmd_count <= zero_mask_cmd_count + 1;
        end
    end

    initial begin
        repeat (4) @(negedge clk);
        rst_n = 1;
        for (i = 0; i < 8; i = i + 1) begin
            pattern0[i*32 +: 32] = 32'h10203040 + i * 32'h01010101;
            pattern1[i*32 +: 32] = 32'hfff00000 + i;
        end

        before_count = dma_write_cmd_count;
        wide_write(32'h40, pattern0, 32'hffffffff);
        if (dma_write_cmd_count - before_count != 8)
            $fatal(1, "full write must issue eight words");
        wide_read(32'h40, 8'ha5, 1'b1, observed);
        if (observed !== pattern0) $fatal(1, "32B write/read mismatch: %h != %h", observed, pattern0);

        expected = pattern0;
        for (i = 0; i < 32; i = i + 1)
            if ((32'h00ff0f0f >> i) & 1) expected[i*8 +: 8] = pattern1[i*8 +: 8];
        before_count = dma_write_cmd_count;
        wide_write(32'h40, pattern1, 32'h00ff0f0f);
        if (dma_write_cmd_count - before_count != 4)
            $fatal(1, "sparse write must skip four zero-mask words");
        wide_read(32'h40, 8'h5a, 1'b0, observed);
        if (observed !== expected) $fatal(1, "partial wide write mismatch: %h != %h", observed, expected);

        before_count = dma_write_cmd_count;
        wide_write(32'h40, pattern1, 32'h00000000);
        if (dma_write_cmd_count - before_count != 0)
            $fatal(1, "all-zero write must not reach sysbus");
        wide_read(32'h40, 8'h5b, 1'b0, observed);
        if (observed !== expected) $fatal(1, "all-zero write changed memory");
        if (zero_mask_cmd_count != 0)
            $fatal(1, "zero-mask command reached sysbus: %0d", zero_mask_cmd_count);

        host_write(32'h104, 32'hdeadbeef, 4'hf);
        host_read(32'h104, word);
        if (word !== 32'hdeadbeef) $fatal(1, "host word mismatch: %h", word);
        host_write(32'h104, 32'h0000a55a, 4'b0101);
        host_read(32'h104, word);
        if (word !== 32'hde00be5a) $fatal(1, "host byte mask mismatch: %h", word);

        // Hold a host response for three cycles; no new command may overwrite it.
        @(negedge clk);
        host_rsp_ready = 0; host_cmd_read = 1; host_cmd_addr = 32'h104; host_cmd_valid = 1;
        do @(posedge clk); while (!host_cmd_ready);
        @(negedge clk);
        host_cmd_valid = 0;
        while (!host_rsp_valid) @(negedge clk);
        held_word = host_rsp_rdata;
        repeat (3) begin
            @(negedge clk);
            if (!host_rsp_valid || host_rsp_rdata !== held_word)
                $fatal(1, "response changed under backpressure");
        end
        host_rsp_ready = 1;
        @(negedge clk);
        host_cmd_read = 0;

        // Concurrent clients must both complete without losing the wide response.
        fork
            wide_read(32'h40, 8'h3c, 1'b1, observed);
            host_write(32'h180, 32'hc001d00d, 4'hf);
        join
        if (observed !== expected) $fatal(1, "concurrent wide read mismatch");
        host_read(32'h180, word);
        if (word !== 32'hc001d00d) $fatal(1, "concurrent host write lost");

        // Out-of-range accesses return an error rather than touching the macro.
        @(negedge clk);
        host_cmd_addr = 32'h00080000; host_cmd_read = 1; host_cmd_valid = 1;
        do @(posedge clk); while (!host_cmd_ready);
        @(negedge clk);
        host_cmd_valid = 0;
        while (!host_rsp_valid) @(negedge clk);
        if (!host_rsp_err) $fatal(1, "out-of-range error missing");
        @(negedge clk);

        $display("SHARED_SRAM_SYSBUS_TEST_PASS");
        $finish;
    end

    initial begin
        #200000;
        $display("TIMEOUT_STATE wide_rd=%b wide_wr=%b host_cmd=%b host_rsp=%b dma_cmd=%b busy=%b issue=%0d resp=%0d bridge_rsp=%b owner=%b",
                 mem_rd_req_valid, mem_wr_req_valid, host_cmd_valid, host_rsp_valid,
                 dma_cmd_valid, u_adapter.busy, u_adapter.issue_count,
                 u_adapter.response_count, u_bridge.rsp_valid, u_bridge.rsp_owner);
        $fatal(1, "sysbus unit test timeout");
    end
endmodule
