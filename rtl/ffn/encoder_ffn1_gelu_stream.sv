// Full-Encoder FFN1 scheduler using shared SRAM Q8.8 spill and shared S Vector.
// Raw ACC65 is converted before a 32-byte SRAM write.  Two 2 KiB group slots
// replace the former 32-entry raw-ACC65 FIFO; an 8-entry Q8.8 response queue
// decouples the in-order DMA read responses from S Vector backpressure.
module encoder_ffn1_gelu_stream (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          start_valid,
    output wire          start_ready,
    input  wire [31:0]   cfg_bias_base,
    input  wire [31:0]   cfg_spill_base,
    input  wire [4:0]    cfg_row_group_base,
    input  wire          cfg_dst_bank,
    input  wire [6:0]    cfg_dst_entry,
    input  wire [7:0]    cfg_entry_count,
    output reg           busy,
    output reg           done_valid,
    output reg           error_valid,

    input  wire          mxe_issue_valid,
    input  wire          mxe_issue_last,
    input  wire [4:0]    mxe_issue_row_group,
    output wire          mxe_issue_ready,
    input  wire          acc_valid,
    input  wire [16*65-1:0] acc_sum,
    input  wire [15:0]   acc_is_nan,
    input  wire [15:0]   acc_is_overflow,
    input  wire [4:0]    acc_row_group,
    input  wire [5:0]    acc_col_tile,
    input  wire [3:0]    acc_row_valid,
    input  wire [3:0]    acc_col_valid,
    input  wire          acc_last,

    output wire          mem_rd_req_valid,
    input  wire          mem_rd_req_ready,
    output wire [31:0]   mem_rd_req_addr,
    output wire [7:0]    mem_rd_req_tag,
    output wire          mem_rd_req_last,
    output wire [1:0]    mem_rd_req_priority,
    output wire          mem_rd_req_credit,
    input  wire          mem_rd_resp_valid,
    input  wire [255:0]  mem_rd_resp_data,
    input  wire [7:0]    mem_rd_resp_tag,
    input  wire          mem_rd_resp_last,

    output wire          mem_wr_req_valid,
    input  wire          mem_wr_req_ready,
    output wire [31:0]   mem_wr_req_addr,
    output wire [255:0]  mem_wr_req_data,
    output wire [31:0]   mem_wr_req_strb,
    output wire          mem_wr_req_last,
    output wire [1:0]    mem_wr_req_priority,

    output wire          hidden_valid,
    input  wire          hidden_ready,
    output wire [255:0]  hidden_data,
    output wire [15:0]   hidden_error_mask,
    output wire [4:0]    hidden_row_group,
    output wire [5:0]    hidden_col_tile,
    output wire [3:0]    hidden_row_valid,
    output wire [3:0]    hidden_col_valid,
    output wire          hidden_last,

    input  wire          s_valid,
    output wire          s_ready,
    input  wire [127:0]  s_data,
    input  wire [7:0]    s_valid_mask,
    input  wire [4:0]    s_row_group,
    input  wire [6:0]    s_pair_index,
    input  wire          s_last,

    output wire          quant_valid,
    input  wire          quant_ready,
    output wire [127:0]  quant_data,
    output wire [4:0]    quant_row_group,
    output wire [3:0]    quant_row_valid,
    output wire [6:0]    quant_pair_index,
    output wire          quant_last,

    input  wire          shared_fill_valid,
    output wire          shared_fill_ready,
    input  wire          shared_fill_bank,
    input  wire [7:0]    shared_fill_entry,
    input  wire [1023:0] shared_fill_data,
    input  wire [31:0]   shared_fill_scale,
    input  wire          shared_fill_last,

    output wire          fill_valid,
    input  wire          fill_ready,
    output wire          fill_bank,
    output wire [6:0]    fill_entry,
    output wire [1023:0] fill_data,
    output wire [31:0]   fill_scale,
    output wire          fill_last,

    output wire          dbg_gelu_valid,
    output wire          dbg_gelu_accept,
    output wire [127:0]  dbg_gelu_data,
    output wire [4:0]    dbg_gelu_row_group,
    output wire [6:0]    dbg_gelu_pair_index,
    output reg  [31:0]   dbg_tile_drops,
    output reg  [31:0]   dbg_output_count,
    output wire [31:0]   dbg_stream_status,
    output wire [1:0]    dbg_chain_error
);
    localparam integer RESPONSE_DEPTH = 8;

    reg active;
    reg [31:0] bias_base, spill_base;
    reg [4:0] row_group_base;
    reg dst_bank;
    reg [6:0] dst_entry;
    reg [7:0] expected_entries;
    reg bias_loaded;
    reg [4:0] bias_req_count, bias_resp_count;
    reg [2:0] bias_outstanding;
    reg [255:0] bias_mem [0:15];

    assign start_ready = !active;

    // Convert at the SRAM write boundary.  The 256-bit converted tile is exactly
    // one shared-SRAM line; conversion flags remain in a small sideband array.
    wire [255:0] converted_acc;
    wire [31:0] converted_acc_error;
    genvar converter_lane;
    generate
        for (converter_lane = 0; converter_lane < 16; converter_lane = converter_lane + 1) begin : g_spill_q88
            acc65_to_q88 converter (
                .acc_sum(acc_sum[converter_lane*65 +: 65]),
                .acc_is_nan(acc_is_nan[converter_lane]),
                .acc_is_overflow(acc_is_overflow[converter_lane]),
                .q88(converted_acc[converter_lane*16 +: 16]),
                .convert_error(converted_acc_error[converter_lane*2 +: 2])
            );
        end
    endgenerate

    wire [4:0] acc_local_group = acc_row_group - row_group_base;
    wire acc_slot = acc_local_group[0];
    wire acc_write_fire = acc_valid && active && mem_wr_req_ready;
    assign mem_wr_req_valid = acc_valid && active;
    assign mem_wr_req_addr = spill_base + (acc_slot ? 32'h800 : 32'd0) +
                             {21'd0, acc_col_tile, 5'd0};
    assign mem_wr_req_data = converted_acc;
    assign mem_wr_req_strb = 32'hFFFF_FFFF;
    assign mem_wr_req_last = acc_last;
    assign mem_wr_req_priority = 2'd3;

    reg [31:0] spill_error [0:127];
    reg [3:0] spill_col_valid [0:127];
    reg [3:0] spill_row_valid [0:1];
    reg [6:0] group_write_count [0:1];

    // Only two consecutive four-row groups may be in flight.  The issue side
    // counts final-K tile issues, so all 64 tiles of a group are accounted for.
    reg [3:0] issue_group_count, release_group_count;
    reg [6:0] issue_tile_count;
    wire [4:0] groups_in_flight = {1'b0, issue_group_count} - {1'b0, release_group_count};
    wire issue_tile_accept = active && mxe_issue_valid && mxe_issue_last;
    // The host drives the row-group tag after sampling ready, so ready must
    // depend only on credits.  ACC-side counts validate the resulting order.
    assign mxe_issue_ready = active && bias_loaded && (groups_in_flight < 2);

    // Bias reads precede all spill reads.  Tag bit 4 survives the system read
    // arbiter and distinguishes the two response classes unambiguously.
    wire bias_request = active && !bias_loaded && (bias_req_count < 16) &&
                        (bias_outstanding < 4);
    wire bias_req_fire = bias_request && mem_rd_req_ready;
    wire bias_response = mem_rd_resp_valid && active && !mem_rd_resp_tag[4] &&
                         !bias_loaded && (bias_resp_count < 16);

    reg [4:0] read_group;
    reg [6:0] read_req_count, read_resp_count, core_accept_count;
    reg [2:0] spill_outstanding;
    wire read_slot = read_group[0];
    // A read may follow only a tile already accepted by the SRAM write port.
    // The registered write count gives one cycle of read-first separation and
    // removes the former wait for all 64 tiles of the four-row group.
    wire current_group_has_data = group_write_count[read_slot] > read_req_count;

    reg [255:0] response_data [0:RESPONSE_DEPTH-1];
    reg [31:0] response_error [0:RESPONSE_DEPTH-1];
    reg [4:0] response_group [0:RESPONSE_DEPTH-1];
    reg [5:0] response_col [0:RESPONSE_DEPTH-1];
    reg [3:0] response_row_valid [0:RESPONSE_DEPTH-1];
    reg [3:0] response_col_valid [0:RESPONSE_DEPTH-1];
    reg response_last [0:RESPONSE_DEPTH-1];
    reg [2:0] response_rd_ptr, response_wr_ptr;
    reg [3:0] response_count;
    wire chain_acc_ready;
    wire response_pop = (response_count != 0) && chain_acc_ready;
    wire [4:0] response_credit_used = {1'b0, response_count} + {2'd0, spill_outstanding};
    wire spill_request = active && bias_loaded && current_group_has_data &&
                         (read_req_count < 64) && (response_credit_used < RESPONSE_DEPTH);
    wire spill_req_fire = spill_request && mem_rd_req_ready;
    wire spill_response = mem_rd_resp_valid && active && mem_rd_resp_tag[4] && bias_loaded;
    wire response_push = spill_response && ((response_count < RESPONSE_DEPTH) || response_pop);

    assign mem_rd_req_valid = bias_request || spill_request;
    assign mem_rd_req_addr = bias_request ?
                             (bias_base + {22'd0, bias_req_count, 5'd0}) :
                             (spill_base + (read_slot ? 32'h800 : 32'd0) +
                              {20'd0, read_req_count, 5'd0});
    assign mem_rd_req_tag = bias_request ? 8'h00 : 8'h10;
    assign mem_rd_req_last = bias_request ? (bias_req_count == 15) : (read_req_count == 63);
    assign mem_rd_req_priority = 2'd3;
    assign mem_rd_req_credit = 1'b1;

    wire [4095:0] bias_flat;
    genvar bias_index;
    generate
        for (bias_index = 0; bias_index < 16; bias_index = bias_index + 1) begin : g_bias
            assign bias_flat[bias_index*256 +: 256] = bias_mem[bias_index];
        end
    endgenerate

    wire chain_rst_n = rst_n && !start_valid;
    wire chain_numeric_error, chain_busy;
    wire [255:0] dbg_hidden_data;
    wire [31:0] dbg_hidden_error;
    wire dbg_hidden_valid;

    ffn1_q88_gelu_core u_chain (
        .clk(clk), .rst_n(chain_rst_n),
        .acc_valid(response_count != 0), .acc_ready(chain_acc_ready),
        .acc_sum({784'd0, response_data[response_rd_ptr]}),
        .acc_is_nan(response_error[response_rd_ptr][15:0]),
        .acc_is_overflow(response_error[response_rd_ptr][31:16]),
        .acc_row_group(response_group[response_rd_ptr]),
        .acc_col_tile(response_col[response_rd_ptr]),
        .acc_row_valid(response_row_valid[response_rd_ptr]),
        .acc_col_valid(response_col_valid[response_rd_ptr]),
        .acc_last(response_last[response_rd_ptr]), .acc_q88_mode(1'b1),
        .bias_flat(bias_flat),
        .hidden_valid(hidden_valid), .hidden_ready(hidden_ready), .hidden_data(hidden_data),
        .hidden_error_mask(hidden_error_mask), .hidden_row_group(hidden_row_group),
        .hidden_col_tile(hidden_col_tile), .hidden_row_valid(hidden_row_valid),
        .hidden_col_valid(hidden_col_valid), .hidden_last(hidden_last),
        .s_valid(s_valid), .s_ready(s_ready), .s_data(s_data),
        .s_valid_mask(s_valid_mask), .s_row_group(s_row_group),
        .s_pair_index(s_pair_index), .s_last(s_last),
        .quant_valid(quant_valid), .quant_ready(quant_ready), .quant_data(quant_data),
        .quant_row_group(quant_row_group), .quant_row_valid(quant_row_valid),
        .quant_pair_index(quant_pair_index), .quant_last(quant_last),
        .numeric_error(chain_numeric_error), .busy(chain_busy),
        .dbg_hidden_valid(dbg_hidden_valid), .dbg_hidden_data(dbg_hidden_data),
        .dbg_hidden_error(dbg_hidden_error), .dbg_gelu_valid(dbg_gelu_valid),
        .dbg_gelu_accept(dbg_gelu_accept), .dbg_gelu_data(dbg_gelu_data),
        .dbg_gelu_row_group(dbg_gelu_row_group), .dbg_gelu_pair_index(dbg_gelu_pair_index)
    );

    assign fill_valid = shared_fill_valid && active;
    assign shared_fill_ready = fill_ready && active;
    assign fill_bank = dst_bank;
    assign fill_entry = dst_entry + shared_fill_entry[6:0];
    assign fill_data = shared_fill_data;
    assign fill_scale = shared_fill_scale;
    assign fill_last = shared_fill_last;
    wire fill_fire = fill_valid && fill_ready;

    integer index;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            active <= 1'b0;
            busy <= 1'b0;
            done_valid <= 1'b0;
            error_valid <= 1'b0;
            bias_base <= 32'd0;
            spill_base <= 32'd0;
            row_group_base <= 5'd0;
            dst_bank <= 1'b0;
            dst_entry <= 7'd0;
            expected_entries <= 8'd0;
            bias_loaded <= 1'b0;
            bias_req_count <= 5'd0;
            bias_resp_count <= 5'd0;
            bias_outstanding <= 3'd0;
            issue_group_count <= 4'd0;
            release_group_count <= 4'd0;
            issue_tile_count <= 7'd0;
            read_group <= 5'd0;
            read_req_count <= 7'd0;
            read_resp_count <= 7'd0;
            core_accept_count <= 7'd0;
            spill_outstanding <= 3'd0;
            response_rd_ptr <= 3'd0;
            response_wr_ptr <= 3'd0;
            response_count <= 4'd0;
            group_write_count[0] <= 7'd0;
            group_write_count[1] <= 7'd0;
            spill_row_valid[0] <= 4'd0;
            spill_row_valid[1] <= 4'd0;
            dbg_tile_drops <= 32'd0;
            dbg_output_count <= 32'd0;
        end else begin
            done_valid <= 1'b0;
            if (chain_numeric_error)
                error_valid <= 1'b1;
            if (start_valid && start_ready) begin
                active <= 1'b1;
                busy <= 1'b1;
                error_valid <= 1'b0;
                bias_base <= cfg_bias_base;
                spill_base <= cfg_spill_base;
                row_group_base <= cfg_row_group_base;
                dst_bank <= cfg_dst_bank;
                dst_entry <= cfg_dst_entry;
                expected_entries <= cfg_entry_count;
                // All eleven FFN1 tasks use the same b1.  Keep its 512-byte
                // local copy across tasks; invalidate it only after reset or
                // when the caller selects a different bias base address.
                if (!bias_loaded || (bias_base != cfg_bias_base)) begin
                    bias_loaded <= 1'b0;
                    bias_req_count <= 5'd0;
                    bias_resp_count <= 5'd0;
                    bias_outstanding <= 3'd0;
                end else begin
                    bias_req_count <= 5'd16;
                    bias_resp_count <= 5'd16;
                    bias_outstanding <= 3'd0;
                end
                issue_group_count <= 4'd0;
                release_group_count <= 4'd0;
                issue_tile_count <= 7'd0;
                read_group <= 5'd0;
                read_req_count <= 7'd0;
                read_resp_count <= 7'd0;
                core_accept_count <= 7'd0;
                spill_outstanding <= 3'd0;
                response_rd_ptr <= 3'd0;
                response_wr_ptr <= 3'd0;
                response_count <= 4'd0;
                group_write_count[0] <= 7'd0;
                group_write_count[1] <= 7'd0;
                spill_row_valid[0] <= 4'd0;
                spill_row_valid[1] <= 4'd0;
                dbg_tile_drops <= 32'd0;
                dbg_output_count <= 32'd0;
            end else if (active) begin
                if (bias_req_fire)
                    bias_req_count <= bias_req_count + 1'b1;
                case ({bias_req_fire, bias_response})
                    2'b10: bias_outstanding <= bias_outstanding + 1'b1;
                    2'b01: bias_outstanding <= bias_outstanding - 1'b1;
                    default: begin end
                endcase
                if (bias_response) begin
                    bias_mem[bias_resp_count[3:0]] <= mem_rd_resp_data;
                    bias_resp_count <= bias_resp_count + 1'b1;
                    if (bias_resp_count == 15)
                        bias_loaded <= 1'b1;
                end

                if (issue_tile_accept) begin
                    if (issue_tile_count == 63) begin
                        issue_tile_count <= 7'd0;
                        issue_group_count <= issue_group_count + 1'b1;
                    end else begin
                        issue_tile_count <= issue_tile_count + 1'b1;
                    end
                end

                if (acc_write_fire) begin
                    if (group_write_count[acc_slot] >= 64 || acc_col_tile != group_write_count[acc_slot][5:0]) begin
                        error_valid <= 1'b1;
                        dbg_tile_drops <= dbg_tile_drops + 1'b1;
                    end else begin
                        spill_error[{acc_slot, acc_col_tile}] <= converted_acc_error;
                        spill_col_valid[{acc_slot, acc_col_tile}] <= acc_col_valid;
                        spill_row_valid[acc_slot] <= acc_row_valid;
                        group_write_count[acc_slot] <= group_write_count[acc_slot] + 1'b1;
                    end
                end
                if (acc_valid && !mem_wr_req_ready) begin
                    error_valid <= 1'b1;
                    dbg_tile_drops <= dbg_tile_drops + 1'b1;
                end

                if (spill_req_fire)
                    read_req_count <= read_req_count + 1'b1;
                case ({spill_req_fire, spill_response})
                    2'b10: spill_outstanding <= spill_outstanding + 1'b1;
                    2'b01: spill_outstanding <= spill_outstanding - 1'b1;
                    default: begin end
                endcase
                if (spill_response) begin
                    if (read_resp_count >= 64 || response_count == RESPONSE_DEPTH) begin
                        error_valid <= 1'b1;
                        dbg_tile_drops <= dbg_tile_drops + 1'b1;
                    end
                    read_resp_count <= read_resp_count + 1'b1;
                end
                if (response_push) begin
                    response_data[response_wr_ptr] <= mem_rd_resp_data;
                    response_error[response_wr_ptr] <= spill_error[{read_slot, read_resp_count[5:0]}];
                    response_group[response_wr_ptr] <= read_group;
                    response_col[response_wr_ptr] <= read_resp_count[5:0];
                    response_row_valid[response_wr_ptr] <= spill_row_valid[read_slot];
                    response_col_valid[response_wr_ptr] <= spill_col_valid[{read_slot, read_resp_count[5:0]}];
                    response_last[response_wr_ptr] <= read_resp_count == 63;
                    response_wr_ptr <= response_wr_ptr + 1'b1;
                end
                if (response_pop)
                    response_rd_ptr <= response_rd_ptr + 1'b1;
                case ({response_push, response_pop})
                    2'b10: response_count <= response_count + 1'b1;
                    2'b01: response_count <= response_count - 1'b1;
                    default: begin end
                endcase

                if (response_pop) begin
                    if (core_accept_count == 63) begin
                        core_accept_count <= 7'd0;
                        read_req_count <= 7'd0;
                        read_resp_count <= 7'd0;
                        group_write_count[read_slot] <= 7'd0;
                        read_group <= read_group + 1'b1;
                        release_group_count <= release_group_count + 1'b1;
                    end else begin
                        core_accept_count <= core_accept_count + 1'b1;
                    end
                end

                if (mem_rd_resp_valid &&
                    !((!mem_rd_resp_tag[4] && !bias_loaded && bias_resp_count < 16) ||
                      (mem_rd_resp_tag[4] && bias_loaded)))
                    error_valid <= 1'b1;

                if (fill_fire) begin
                    dbg_output_count <= dbg_output_count + 1'b1;
                    if (shared_fill_entry >= expected_entries)
                        error_valid <= 1'b1;
                    if (dbg_output_count + 1'b1 == expected_entries) begin
                        active <= 1'b0;
                        busy <= 1'b0;
                        done_valid <= 1'b1;
                    end
                end
            end
        end
    end

    assign dbg_stream_status = {mem_rd_resp_valid, mem_rd_req_valid,
                                current_group_has_data, response_count,
                                spill_outstanding, release_group_count,
                                issue_group_count, bias_resp_count,
                                bias_req_count, mxe_issue_ready, bias_loaded,
                                busy, active};
    assign dbg_chain_error = {chain_numeric_error, 1'b0};

    wire unused_status = &{1'b0, mem_rd_resp_last, acc_local_group[4:1],
                           dbg_hidden_valid, dbg_hidden_data, dbg_hidden_error,
                           chain_busy, shared_fill_bank, index};
endmodule
