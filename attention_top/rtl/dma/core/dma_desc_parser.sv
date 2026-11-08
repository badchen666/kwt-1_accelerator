// Descriptor fetch, register capture and R1 legality checks.
module dma_desc_parser #(
    parameter SRAM_SIZE = 32'd524288,
    parameter MAX_DESC_PER_CHAIN = 6'd16
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         start_valid,
    output wire         start_ready,
    input  wire [31:0]  start_addr,
    input  wire [5:0]   chain_count,
    input  wire         abort,
    output reg          busy,
    output reg          result_valid,
    output reg  [31:0]  d_w0,
    output reg  [31:0]  d_w1,
    output reg  [31:0]  d_w2,
    output reg  [31:0]  d_w3,
    output reg  [31:0]  d_w4,
    output reg  [31:0]  d_w5,
    output reg  [31:0]  d_w6,
    output reg  [31:0]  d_w7,
    output reg          error_valid,
    output reg  [7:0]   error_code,
    output reg  [15:0]  error_desc_id,
    output reg  [31:0]  error_addr,
    output reg          mem_req_valid,
    input  wire         mem_req_ready,
    output reg  [31:0]  mem_req_addr,
    input  wire         mem_resp_valid,
    input  wire [255:0] mem_resp_data
);
    localparam S_IDLE  = 2'd0;
    localparam S_FETCH = 2'd1;
    localparam S_CHECK = 2'd2;
    localparam S_DRAIN = 2'd3;
    localparam ERR_DESC_ADDR   = 8'h01;
    localparam ERR_DESC_FIELD  = 8'h02;
    localparam ERR_UNSUPPORTED = 8'h03;
    localparam ERR_ALIGN       = 8'h04;
    localparam ERR_RANGE       = 8'h05;
    localparam ERR_CHAIN       = 8'h0a;

    reg [1:0] state;
    reg [31:0] current_addr;
    reg desc_outstanding;

    wire [15:0] row_len = d_w2[15:0];
    wire [15:0] row_count = d_w2[31:16];
    wire [31:0] row_len_32 = {16'd0, row_len};
    wire [31:0] src_stride_eff = d_w3 == 0 ? row_len_32 : d_w3;
    wire [31:0] dst_stride_eff = d_w4 == 0 ? row_len_32 : d_w4;
    wire [31:0] beats_per_row = (row_len_32 + 32'd31) >> 5;
    wire [63:0] padded_row_len = {32'd0, beats_per_row} << 5;
    wire [63:0] src_last_row = {32'd0, d_w0} +
                               ({48'd0, row_count} - 64'd1) * {32'd0, src_stride_eff};
    wire [63:0] dst_last_row = {32'd0, d_w1} +
                               ({48'd0, row_count} - 64'd1) * {32'd0, dst_stride_eff};
    wire [63:0] src_access_end = src_last_row + padded_row_len;
    wire [63:0] dst_access_end = dst_last_row + padded_row_len;
    wire req_fire = mem_req_valid && mem_req_ready;

    assign start_ready = state == S_IDLE;

    task fail;
        input [7:0] code;
        input [31:0] addr;
        begin
            error_valid <= 1'b1;
            error_code <= code;
            error_desc_id <= d_w5[31:16];
            error_addr <= addr;
            state <= S_DRAIN;
        end
    endtask

    always @* begin
        mem_req_valid = state == S_FETCH && !desc_outstanding &&
                        current_addr[4:0] == 0 && current_addr < SRAM_SIZE;
        mem_req_addr = current_addr;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= S_IDLE;
            current_addr <= 32'd0;
            desc_outstanding <= 1'b0;
            busy <= 1'b0;
            result_valid <= 1'b0;
            error_valid <= 1'b0;
            error_code <= 8'd0;
            error_desc_id <= 16'd0;
            error_addr <= 32'd0;
            d_w0 <= 0; d_w1 <= 0; d_w2 <= 0; d_w3 <= 0;
            d_w4 <= 0; d_w5 <= 0; d_w6 <= 0; d_w7 <= 0;
        end else begin
            result_valid <= 1'b0;
            error_valid <= 1'b0;

            case ({req_fire, mem_resp_valid})
                2'b10: desc_outstanding <= 1'b1;
                2'b01: desc_outstanding <= 1'b0;
                default: begin end
            endcase

            case (state)
                S_IDLE: begin
                    if (start_valid) begin
                        current_addr <= start_addr;
                        busy <= 1'b1;
                        state <= S_FETCH;
                    end
                end

                S_FETCH: begin
                    if (current_addr[4:0] != 0 || current_addr >= SRAM_SIZE) begin
                        error_valid <= 1'b1;
                        error_code <= ERR_DESC_ADDR;
                        error_desc_id <= 16'd0;
                        error_addr <= current_addr;
                        state <= S_DRAIN;
                    end else if (mem_resp_valid) begin
                        d_w0 <= mem_resp_data[31:0];
                        d_w1 <= mem_resp_data[63:32];
                        d_w2 <= mem_resp_data[95:64];
                        d_w3 <= mem_resp_data[127:96];
                        d_w4 <= mem_resp_data[159:128];
                        d_w5 <= mem_resp_data[191:160];
                        d_w6 <= mem_resp_data[223:192];
                        d_w7 <= mem_resp_data[255:224];
                        state <= S_CHECK;
                    end
                end

                S_CHECK: begin
                    if (!d_w5[6] || d_w5[15:9] != 0 || d_w7 != 0)
                        fail(ERR_DESC_FIELD, current_addr);
                    else if (d_w5[2:0] != 0)
                        fail(ERR_UNSUPPORTED, current_addr);
                    else if (row_len == 0 || row_count == 0)
                        fail(ERR_DESC_FIELD, current_addr);
                    else if (chain_count >= MAX_DESC_PER_CHAIN)
                        fail(ERR_CHAIN, current_addr);
                    else if (d_w5[5] && d_w6 != 0)
                        fail(ERR_DESC_FIELD, current_addr);
                    else if (!d_w5[5] && (d_w6 == 0 || d_w6[4:0] != 0 || d_w6 >= SRAM_SIZE))
                        fail(ERR_DESC_ADDR, d_w6);
                    else if (!d_w5[5] && d_w6 == current_addr)
                        fail(ERR_CHAIN, current_addr);
                    else if (!d_w5[3] && (d_w1 != 0 || d_w4 != 0))
                        fail(ERR_DESC_FIELD, current_addr);
                    else if (d_w5[3] && (d_w0 != 0 || d_w3 != 0))
                        fail(ERR_DESC_FIELD, current_addr);
                    else if (!d_w5[3] && d_w0[4:0] != 0)
                        fail(ERR_ALIGN, d_w0);
                    else if (d_w5[3] && d_w1[4:0] != 0)
                        fail(ERR_ALIGN, d_w1);
                    else if (!d_w5[3] && ((d_w3 != 0 && d_w3[4:0] != 0) ||
                             (row_count > 1 && src_stride_eff[4:0] != 0)))
                        fail(ERR_ALIGN, d_w0);
                    else if (d_w5[3] && ((d_w4 != 0 && d_w4[4:0] != 0) ||
                             (row_count > 1 && dst_stride_eff[4:0] != 0)))
                        fail(ERR_ALIGN, d_w1);
                    else if (!d_w5[3] && row_count > 1 && src_stride_eff < row_len_32)
                        fail(ERR_RANGE, d_w0);
                    else if (d_w5[3] && row_count > 1 && dst_stride_eff < row_len_32)
                        fail(ERR_RANGE, d_w1);
                    else if (!d_w5[3] && src_access_end > {32'd0, SRAM_SIZE})
                        fail(ERR_RANGE, d_w0);
                    else if (d_w5[3] && dst_access_end > {32'd0, SRAM_SIZE})
                        fail(ERR_RANGE, d_w1);
                    else begin
                        result_valid <= 1'b1;
                        busy <= 1'b0;
                        state <= S_IDLE;
                    end
                end

                S_DRAIN: begin
                    if (!desc_outstanding) begin
                        busy <= 1'b0;
                        state <= S_IDLE;
                    end
                end
            endcase

            if (abort && state != S_IDLE)
                state <= S_DRAIN;
        end
    end
endmodule
