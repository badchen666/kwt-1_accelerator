// Online GENERIC transfer pipeline: address generation, read-response FIFO,
// outstanding accounting and write-beat checking.
module dma_online_pipeline (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         start_valid,
    output wire         start_ready,
    input  wire         abort,
    input  wire [31:0]  cfg_w0,
    input  wire [31:0]  cfg_w1,
    input  wire [31:0]  cfg_w2,
    input  wire [31:0]  cfg_w3,
    input  wire [31:0]  cfg_w4,
    input  wire [31:0]  cfg_w5,
    output reg          busy,
    output reg          done_valid,
    output reg          error_valid,
    output reg  [7:0]   error_code,
    output reg  [31:0]  error_addr,

    output reg          gen_rd_req_valid,
    input  wire         gen_rd_req_ready,
    output reg  [31:0]  gen_rd_req_addr,
    output reg          gen_rd_req_last,
    output reg  [1:0]   gen_rd_req_priority,
    output reg          gen_rd_req_credit,
    input  wire         gen_rd_resp_valid,
    input  wire [255:0] gen_rd_resp_data,
    input  wire         gen_rd_resp_last,
    output reg          gen_rd_valid,
    input  wire         gen_rd_ready,
    output reg  [255:0] gen_rd_data,
    output reg  [31:0]  gen_rd_keep,
    output reg          gen_rd_last,

    output reg          wr_active,
    output reg  [31:0]  wr_addr,
    output reg          wr_last,
    output reg  [1:0]   wr_priority,
    input  wire         wr_beat_fire,
    input  wire [31:0]  gen_wr_strb,
    input  wire         gen_wr_last
);
    localparam S_IDLE  = 3'd0;
    localparam S_SETUP = 3'd1;
    localparam S_XFER  = 3'd2;
    localparam S_DRAIN = 3'd3;
    localparam S_DONE  = 3'd4;
    localparam S_ERROR = 3'd5;
    localparam S_ABORT = 3'd6;
    localparam ERR_RESP = 8'h06;
    localparam ERR_FIFO = 8'h07;

    reg [2:0] state;
    reg [2:0] gen_outstanding;
    reg [31:0] req_row_addr, req_cur_addr;
    reg [15:0] req_row_index;
    reg [31:0] req_beat_index, req_beats_per_row;
    reg [15:0] resp_row_index;
    reg [31:0] resp_beat_index;
    reg [255:0] fifo_data [0:3];
    reg [31:0] fifo_keep [0:3];
    reg fifo_last [0:3];
    reg [1:0] fifo_rd_ptr, fifo_wr_ptr;
    reg [2:0] fifo_count;
    integer i;

    wire [15:0] row_len = cfg_w2[15:0];
    wire [15:0] row_count = cfg_w2[31:16];
    wire [31:0] row_len_32 = {16'd0, row_len};
    wire [31:0] src_stride_eff = cfg_w3 == 0 ? row_len_32 : cfg_w3;
    wire [31:0] dst_stride_eff = cfg_w4 == 0 ? row_len_32 : cfg_w4;
    wire [31:0] beats_per_row = (row_len_32 + 32'd31) >> 5;
    wire request_row_last = req_beat_index == req_beats_per_row - 1;
    wire request_final_beat = request_row_last && req_row_index == row_count - 1;
    wire response_row_last = resp_beat_index == req_beats_per_row - 1;
    wire response_final_beat = response_row_last && resp_row_index == row_count - 1;
    wire [31:0] partial_keep = (32'h1 << row_len[4:0]) - 1'b1;
    wire [31:0] request_keep = request_row_last && row_len[4:0] != 0 ?
                               partial_keep : 32'hffffffff;
    wire [31:0] response_keep = response_row_last && row_len[4:0] != 0 ?
                                partial_keep : 32'hffffffff;
    wire gen_req_fire = gen_rd_req_valid && gen_rd_req_ready;
    wire fifo_pop = gen_rd_valid && gen_rd_ready;
    wire draining = state == S_ERROR || state == S_ABORT;
    wire fifo_push = gen_rd_resp_valid && !draining;

    assign start_ready = state == S_IDLE;

    task fail;
        input [7:0] code;
        input [31:0] addr;
        begin
            error_valid <= 1'b1;
            error_code <= code;
            error_addr <= addr;
            state <= S_ERROR;
        end
    endtask

    always @* begin
        gen_rd_req_valid = state == S_XFER && !cfg_w5[3];
        gen_rd_req_addr = req_cur_addr;
        gen_rd_req_last = request_final_beat;
        gen_rd_req_priority = cfg_w5[8:7];
        gen_rd_req_credit = ({1'b0, fifo_count} + {1'b0, gen_outstanding}) < 4;
        gen_rd_valid = fifo_count != 0 && !draining;
        gen_rd_data = fifo_data[fifo_rd_ptr];
        gen_rd_keep = fifo_keep[fifo_rd_ptr];
        gen_rd_last = fifo_last[fifo_rd_ptr];
        wr_active = state == S_XFER && cfg_w5[3];
        wr_addr = req_cur_addr;
        wr_last = request_final_beat;
        wr_priority = cfg_w5[8:7];
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= S_IDLE;
            busy <= 1'b0;
            done_valid <= 1'b0;
            error_valid <= 1'b0;
            error_code <= 8'd0;
            error_addr <= 32'd0;
            gen_outstanding <= 3'd0;
            req_row_addr <= 32'd0;
            req_cur_addr <= 32'd0;
            req_row_index <= 16'd0;
            req_beat_index <= 32'd0;
            req_beats_per_row <= 32'd0;
            resp_row_index <= 16'd0;
            resp_beat_index <= 32'd0;
            fifo_rd_ptr <= 2'd0;
            fifo_wr_ptr <= 2'd0;
            fifo_count <= 3'd0;
            for (i = 0; i < 4; i = i + 1) begin
                fifo_data[i] <= 256'd0;
                fifo_keep[i] <= 32'd0;
                fifo_last[i] <= 1'b0;
            end
        end else begin
            done_valid <= 1'b0;
            error_valid <= 1'b0;

            case ({gen_req_fire, gen_rd_resp_valid})
                2'b10: gen_outstanding <= gen_outstanding + 1'b1;
                2'b01: gen_outstanding <= gen_outstanding - 1'b1;
                default: begin end
            endcase

            if (fifo_push) begin
                if (fifo_count == 3'd4 && !fifo_pop) begin
                    fail(ERR_FIFO, req_cur_addr);
                end else begin
                    fifo_data[fifo_wr_ptr] <= gen_rd_resp_data;
                    fifo_keep[fifo_wr_ptr] <= response_keep;
                    fifo_last[fifo_wr_ptr] <= response_final_beat;
                    fifo_wr_ptr <= fifo_wr_ptr + 1'b1;
                end
            end
            if (fifo_pop)
                fifo_rd_ptr <= fifo_rd_ptr + 1'b1;
            case ({fifo_push && !(fifo_count == 3'd4 && !fifo_pop), fifo_pop})
                2'b10: fifo_count <= fifo_count + 1'b1;
                2'b01: fifo_count <= fifo_count - 1'b1;
                default: begin end
            endcase

            if (gen_rd_resp_valid && !draining) begin
                if (gen_rd_resp_last != response_final_beat)
                    fail(ERR_RESP, req_cur_addr);
                if (response_row_last) begin
                    resp_beat_index <= 32'd0;
                    resp_row_index <= resp_row_index + 1'b1;
                end else begin
                    resp_beat_index <= resp_beat_index + 1'b1;
                end
            end

            case (state)
                S_IDLE: begin
                    if (start_valid) begin
                        busy <= 1'b1;
                        state <= S_SETUP;
                    end
                end
                S_SETUP: begin
                    req_row_addr <= cfg_w5[3] ? cfg_w1 : cfg_w0;
                    req_cur_addr <= cfg_w5[3] ? cfg_w1 : cfg_w0;
                    req_row_index <= 16'd0;
                    req_beat_index <= 32'd0;
                    req_beats_per_row <= beats_per_row;
                    resp_row_index <= 16'd0;
                    resp_beat_index <= 32'd0;
                    fifo_rd_ptr <= 2'd0;
                    fifo_wr_ptr <= 2'd0;
                    fifo_count <= 3'd0;
                    state <= S_XFER;
                end
                S_XFER: begin
                    if (gen_req_fire || wr_beat_fire) begin
                        if (wr_beat_fire &&
                            (gen_wr_strb != request_keep || gen_wr_last != request_final_beat))
                            fail(ERR_RESP, req_cur_addr);
                        if (request_final_beat) begin
                            state <= S_DRAIN;
                        end else if (request_row_last) begin
                            req_beat_index <= 32'd0;
                            req_row_index <= req_row_index + 1'b1;
                            req_row_addr <= req_row_addr +
                                            (cfg_w5[3] ? dst_stride_eff : src_stride_eff);
                            req_cur_addr <= req_row_addr +
                                            (cfg_w5[3] ? dst_stride_eff : src_stride_eff);
                        end else begin
                            req_beat_index <= req_beat_index + 1'b1;
                            req_cur_addr <= req_cur_addr + 32'd32;
                        end
                    end
                end
                S_DRAIN: begin
                    if (gen_outstanding == 0 && fifo_count == 0)
                        state <= S_DONE;
                end
                S_DONE: begin
                    done_valid <= 1'b1;
                    busy <= 1'b0;
                    state <= S_IDLE;
                end
                S_ERROR, S_ABORT: begin
                    fifo_rd_ptr <= 2'd0;
                    fifo_wr_ptr <= 2'd0;
                    fifo_count <= 3'd0;
                    if (gen_outstanding == 0) begin
                        busy <= 1'b0;
                        state <= S_IDLE;
                    end
                end
                default: state <= S_ERROR;
            endcase

            if (abort && state != S_IDLE)
                state <= S_ABORT;
        end
    end
endmodule
