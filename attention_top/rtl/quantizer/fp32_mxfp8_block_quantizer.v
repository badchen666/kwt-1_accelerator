// FP32 -> MXFP8 independent block quantizer.
//
// Two 32xFP32 buffers (2 x 128 Byte = 256 Byte total), double-buffered.
// A block request reads 32 FP32 from the Cache model, masks the tail, computes
// absmax/E8M0/E4M3 with the retained v2 numeric modules, and writes one
// 256-bit MXFP8 data block plus one 8-bit E8M0 scale.  At most two block
// transactions are outstanding; completion is in request order.
`timescale 1ns/1ps

module fp32_mxfp8_block_quantizer (
    input  wire         clk,
    input  wire         rst_n,

    // block request
    input  wire         req_valid,
    output wire         req_ready,
    input  wire [31:0]  req_src_addr,
    input  wire [31:0]  req_dst_data_addr,
    input  wire [31:0]  req_dst_scale_addr,
    input  wire [5:0]   req_valid_len,
    input  wire [7:0]   req_block_id,
    input  wire         req_last,

    // DMA read request / response (one 128 B block = four 32 B beats)
    output wire         rd_req_valid,
    input  wire         rd_req_ready,
    output wire [31:0]  rd_req_addr,
    output wire         rd_req_buffer,
    input  wire         rd_resp_valid,
    output wire         rd_resp_ready,
    input  wire [255:0] rd_resp_data,
    input  wire         rd_resp_buffer,
    input  wire         rd_resp_last,

    // Cache write data / scale channels
    output wire         data_wr_valid,
    input  wire         data_wr_ready,
    output wire [31:0]  data_wr_addr,
    output wire [255:0] data_wr_data,
    output wire         scale_wr_valid,
    input  wire         scale_wr_ready,
    output wire [31:0]  scale_wr_addr,
    output wire [7:0]   scale_wr_data,

    // status
    output wire         busy,
    output wire         done_valid,
    output wire [7:0]   done_block_id,
    output wire         done_last,
    output wire         error,
    output wire [3:0]   error_code,
    output wire [1:0]   outstanding
);

    localparam S_FREE  = 2'd0;
    localparam S_FILL  = 2'd1;
    localparam S_READY = 2'd2;
    localparam S_WRITE = 2'd3;

    reg [1023:0] buf_data [0:1];
    reg [31:0]   buf_src [0:1];
    reg [31:0]   buf_daddr [0:1];
    reg [31:0]   buf_saddr [0:1];
    reg [5:0]    buf_len [0:1];
    reg [7:0]    buf_id [0:1];
    reg          buf_last [0:1];
    reg [1:0]    buf_state [0:1];
    reg          buf_rd_issued [0:1];
    reg [1:0]    buf_beat [0:1];
    reg          buf_seq [0:1];

    reg          next_seq;
    reg          expected_seq;
    reg          engine_busy;
    reg          wr_sel;

    reg          data_sent;
    reg          scale_sent;
    reg          done_r;
    reg [7:0]    done_id_r;
    reg          done_last_r;
    reg          error_r;
    reg [3:0]    err_code_r;

    reg [255:0]  wr_codes;
    reg [7:0]    wr_scale;
    reg [31:0]   wr_daddr;
    reg [31:0]   wr_saddr;
    reg [7:0]    wr_id;
    reg          wr_last;
    integer      i;

    wire free0 = (buf_state[0] == S_FREE);
    wire free1 = (buf_state[1] == S_FREE);
    assign req_ready = free0 || free1;

    wire sel0 = (buf_state[0] == S_READY) && (buf_seq[0] == expected_seq);
    wire sel1 = (buf_state[1] == S_READY) && (buf_seq[1] == expected_seq);
    wire sel_valid = sel0 || sel1;
    wire sel = sel0 ? 1'b0 : 1'b1;
    wire [1023:0] sel_data = sel0 ? buf_data[0] : buf_data[1];
    wire [31:0] sel_daddr = sel0 ? buf_daddr[0] : buf_daddr[1];
    wire [31:0] sel_saddr = sel0 ? buf_saddr[0] : buf_saddr[1];
    wire [7:0]  sel_id = sel0 ? buf_id[0] : buf_id[1];
    wire        sel_last = sel0 ? buf_last[0] : buf_last[1];

    wire [255:0] q_codes;
    wire [7:0]   q_scale;
    wire [31:0]  q_absmax;

    quant_block32 u_quant (
        .elems  (sel_data),
        .codes  (q_codes),
        .scale  (q_scale),
        .absmax (q_absmax)
    );

    assign rd_req_valid = (buf_state[0] == S_FILL && !buf_rd_issued[0]) ||
                          (buf_state[1] == S_FILL && !buf_rd_issued[1]);
    assign rd_req_addr  = (buf_state[0] == S_FILL && !buf_rd_issued[0]) ?
                          buf_src[0] : buf_src[1];
    assign rd_req_buffer = (buf_state[0] == S_FILL && !buf_rd_issued[0]) ? 1'b0 : 1'b1;
    assign rd_resp_ready = ((rd_resp_buffer == 1'b0) &&
                            (buf_state[0] == S_FILL) && buf_rd_issued[0]) ||
                           ((rd_resp_buffer == 1'b1) &&
                            (buf_state[1] == S_FILL) && buf_rd_issued[1]);

    assign data_wr_valid  = (buf_state[wr_sel] == S_WRITE) && !data_sent;
    assign data_wr_addr   = wr_daddr;
    assign data_wr_data   = wr_codes;
    assign scale_wr_valid = (buf_state[wr_sel] == S_WRITE) && !scale_sent;
    assign scale_wr_addr  = wr_saddr;
    assign scale_wr_data  = wr_scale;

    assign busy = (buf_state[0] != S_FREE) || (buf_state[1] != S_FREE) ||
                  engine_busy || done_r;
    assign done_valid = done_r;
    assign done_block_id = done_id_r;
    assign done_last = done_last_r;
    assign error = error_r;
    assign error_code = err_code_r;
    assign outstanding = ((buf_state[0] != S_FREE) ? 2'd1 : 2'd0) +
                         ((buf_state[1] != S_FREE) ? 2'd1 : 2'd0);

    task set_error;
        input [3:0] code;
        begin
            error_r   <= 1'b1;
            err_code_r<= code;
        end
    endtask

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            next_seq      <= 1'b0;
            expected_seq  <= 1'b0;
            engine_busy   <= 1'b0;
            wr_sel        <= 1'b0;
            data_sent     <= 1'b0;
            scale_sent    <= 1'b0;
            done_r        <= 1'b0;
            done_id_r     <= 8'd0;
            done_last_r   <= 1'b0;
            error_r       <= 1'b0;
            err_code_r    <= 4'd0;
            wr_codes      <= 256'd0;
            wr_scale      <= 8'd0;
            wr_daddr      <= 32'd0;
            wr_saddr      <= 32'd0;
            wr_id         <= 8'd0;
            wr_last       <= 1'b0;
            for (i = 0; i < 2; i = i + 1) begin
                buf_data[i]      <= 1024'd0;
                buf_src[i]       <= 32'd0;
                buf_daddr[i]     <= 32'd0;
                buf_saddr[i]     <= 32'd0;
                buf_len[i]       <= 6'd0;
                buf_id[i]        <= 8'd0;
                buf_last[i]      <= 1'b0;
                buf_state[i]     <= S_FREE;
                buf_rd_issued[i] <= 1'b0;
                buf_beat[i]      <= 2'd0;
                buf_seq[i]       <= 1'b0;
            end
        end else begin
            done_r <= 1'b0;

            // request acceptance
            if (req_valid && req_ready) begin
                if (req_valid_len == 6'd0 || req_valid_len > 6'd32) begin
                    set_error(4'd1);
                end else begin
                    if (free0) begin
                        buf_src[0]       <= req_src_addr;
                        buf_daddr[0]     <= req_dst_data_addr;
                        buf_saddr[0]     <= req_dst_scale_addr;
                        buf_len[0]       <= req_valid_len;
                        buf_id[0]        <= req_block_id;
                        buf_last[0]      <= req_last;
                        buf_state[0]     <= S_FILL;
                        buf_rd_issued[0] <= 1'b0;
                        buf_beat[0]      <= 2'd0;
                        buf_seq[0]       <= next_seq;
                    end else begin
                        buf_src[1]       <= req_src_addr;
                        buf_daddr[1]     <= req_dst_data_addr;
                        buf_saddr[1]     <= req_dst_scale_addr;
                        buf_len[1]       <= req_valid_len;
                        buf_id[1]        <= req_block_id;
                        buf_last[1]      <= req_last;
                        buf_state[1]     <= S_FILL;
                        buf_rd_issued[1] <= 1'b0;
                        buf_beat[1]      <= 2'd0;
                        buf_seq[1]       <= next_seq;
                    end
                    next_seq <= ~next_seq;
                end
            end

            // read request issue (one per cycle, buffer 0 first)
            if (rd_req_valid && rd_req_ready) begin
                if (buf_state[0] == S_FILL && !buf_rd_issued[0])
                    buf_rd_issued[0] <= 1'b1;
                else
                    buf_rd_issued[1] <= 1'b1;
            end

            // DMA response: each accepted beat writes eight FP32 words.
            // Responses for the two buffers may interleave; each has a beat counter.
            if (rd_resp_valid && rd_resp_ready) begin
                if (rd_resp_buffer == 1'b0) begin
                    for (i = 0; i < 8; i = i + 1)
                        buf_data[0][buf_beat[0]*256 + i*32 +: 32] <=
                            ((buf_beat[0]*8 + i) < buf_len[0]) ?
                            rd_resp_data[i*32 +: 32] : 32'd0;
                    if (rd_resp_last && (buf_beat[0] != 2'd3))
                        set_error(4'd3);       // early last
                    if (buf_beat[0] == 2'd3) begin
                        if (!rd_resp_last)
                            set_error(4'd4);   // missing last
                        buf_beat[0]  <= 2'd0;
                        buf_state[0] <= S_READY;
                    end else begin
                        buf_beat[0] <= buf_beat[0] + 2'd1;
                    end
                end else begin
                    for (i = 0; i < 8; i = i + 1)
                        buf_data[1][buf_beat[1]*256 + i*32 +: 32] <=
                            ((buf_beat[1]*8 + i) < buf_len[1]) ?
                            rd_resp_data[i*32 +: 32] : 32'd0;
                    if (rd_resp_last && (buf_beat[1] != 2'd3))
                        set_error(4'd3);       // early last
                    if (buf_beat[1] == 2'd3) begin
                        if (!rd_resp_last)
                            set_error(4'd4);   // missing last
                        buf_beat[1]  <= 2'd0;
                        buf_state[1] <= S_READY;
                    end else begin
                        buf_beat[1] <= buf_beat[1] + 2'd1;
                    end
                end
            end else if (rd_resp_valid) begin
                set_error(4'd2);               // invalid buffer or no read issued
            end

            // numeric engine: start a READY block in request order
            if (!engine_busy && sel_valid) begin
                wr_codes   <= q_codes;
                wr_scale   <= q_scale;
                wr_daddr   <= sel_daddr;
                wr_saddr   <= sel_saddr;
                wr_id      <= sel_id;
                wr_last    <= sel_last;
                data_sent  <= 1'b0;
                scale_sent <= 1'b0;
                engine_busy<= 1'b1;
                wr_sel     <= sel;
                if (sel0)
                    buf_state[0] <= S_WRITE;
                else
                    buf_state[1] <= S_WRITE;
            end

            // write channels: data and scale may complete in either order
            if (engine_busy) begin
                if (data_wr_valid && data_wr_ready)
                    data_sent <= 1'b1;
                if (scale_wr_valid && scale_wr_ready)
                    scale_sent <= 1'b1;
                if ((data_sent || (data_wr_valid && data_wr_ready)) &&
                    (scale_sent || (scale_wr_valid && scale_wr_ready))) begin
                    done_r       <= 1'b1;
                    done_id_r    <= wr_id;
                    done_last_r  <= wr_last;
                    engine_busy  <= 1'b0;
                    expected_seq <= ~expected_seq;
                    if (wr_sel == 1'b0)
                        buf_state[0] <= S_FREE;
                    else
                        buf_state[1] <= S_FREE;
                end
            end
        end
    end

endmodule
