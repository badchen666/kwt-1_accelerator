// Shared-SRAM descriptor driven KWT-1 Encoder task sequencer.
// Once DOORBELL is accepted, all engine control is generated here; the host is
// limited to STATUS reads.  Four 32-byte reads fetch each 128-byte descriptor.
module encoder_task_sequencer #(
    parameter DESCRIPTOR_RELEASE = 0
) (
    input  wire         clk,
    input  wire         rst_n,

    // Optional data-before-descriptor publication.  The copy platform pulses
    // commit only after the final ID word of a descriptor reaches shared SRAM.
    input  wire         descriptor_commit_valid,
    input  wire [7:0]   descriptor_commit_index,

    input  wire         seq_csr_cmd_valid,
    output wire         seq_csr_cmd_ready,
    input  wire [31:0]  seq_csr_cmd_addr,
    input  wire         seq_csr_cmd_read,
    input  wire [31:0]  seq_csr_cmd_wdata,
    output reg          seq_csr_rsp_valid,
    input  wire         seq_csr_rsp_ready,
    output reg  [31:0]  seq_csr_rsp_rdata,
    output reg          seq_csr_rsp_err,

    output reg          seq_rd_valid,
    input  wire         seq_rd_ready,
    output reg  [31:0]  seq_rd_addr,
    input  wire         seq_rd_resp_valid,
    input  wire [255:0] seq_rd_resp_data,

    output reg          seq_wr_valid,
    input  wire         seq_wr_ready,
    output reg  [31:0]  seq_wr_addr,
    output reg  [255:0] seq_wr_data,
    output reg  [31:0]  seq_wr_strb,

    output reg          weight_start_valid,
    input  wire         weight_start_ready,
    output reg  [31:0]  weight_src_base,
    output wire [31:0]  weight_src_stride,
    output reg  [15:0]  weight_block_count,
    output reg          weight_dst_bank,
    output reg  [6:0]   weight_dst_entry,
    output wire [1:0]   weight_priority,
    output wire         weight_abort,
    input  wire         weight_busy,
    input  wire         weight_done_valid,
    input  wire         weight_error_valid,

    output reg          activation_start_valid,
    input  wire         activation_start_ready,
    output reg  [31:0]  activation_src_base,
    output wire [31:0]  activation_src_stride,
    output reg  [15:0]  activation_block_count,
    output reg          activation_dst_bank,
    output reg  [6:0]   activation_dst_entry,
    output wire [1:0]   activation_priority,
    output wire         activation_abort,
    input  wire         activation_busy,
    input  wire         activation_done_valid,
    input  wire         activation_error_valid,

    output reg          quant_req_valid,
    input  wire         quant_req_ready,
    output reg  [31:0]  quant_req_src_addr,
    output reg  [31:0]  quant_req_dst_data_addr,
    output reg  [31:0]  quant_req_dst_scale_addr,
    output wire [5:0]   quant_req_valid_len,
    output reg  [7:0]   quant_req_block_id,
    output wire         quant_req_last,
    output wire [1:0]   quant_rd_priority,
    input  wire         quant_done_valid,
    input  wire [7:0]   quant_done_block_id,
    input  wire         quant_done_last,
    input  wire         quant_error,
    input  wire         quant_adapter_error,

    output reg          pack_start_valid,
    input  wire         pack_start_ready,
    output reg  [15:0]  pack_block_count,
    output reg          pack_dst_is_weight,
    output reg          pack_dst_bank,
    output reg  [6:0]   pack_dst_entry,
    output wire         pack_abort,
    input  wire         pack_done_valid,
    input  wire         pack_error_valid,
    input  wire         pack_fill_collision,

    output reg          mxe_valid_in,
    output reg          mxe_last_in,
    output reg          activation_reuse_buffer_bank,
    output reg  [6:0]   activation_reuse_buffer_rd_base,
    output reg          weight_reuse_buffer_bank,
    output reg  [6:0]   weight_reuse_buffer_rd_base,
    input  wire [127:0] mxe_data_out,
    input  wire [1:0]   mxe_valid_out,
    output reg          mxe_cmd_valid,
    input  wire         mxe_cmd_ready,
    output reg          mxe_result_fmt,
    output reg  [5:0]   mxe_tile_row_group,
    output reg  [5:0]   mxe_tile_col_tile,
    output reg  [3:0]   mxe_tile_row_valid,
    output reg  [3:0]   mxe_tile_col_valid,
    output reg          mxe_tile_last,
    output reg          softmax_group_cmd_valid,
    input  wire         softmax_group_cmd_ready,
    output reg  [5:0]   softmax_group_cmd_row_group,
    output wire         softmax_dst_bank,
    input  wire         softmax_error,
    input  wire         dbg_fx_result_valid,
    input  wire [3:0]   dbg_fx_result_error_mask,
    input  wire         dbg_softmax_fill_valid,
    input  wire [6:0]   dbg_softmax_fill_entry,
    input  wire         dbg_softmax_fill_last,
    input  wire         dbg_mxe_acc65_valid,

    input  wire         adapter_rd_error,
    input  wire         adapter_wr_error,
    input  wire         error_pending,

    output reg          n6_start_valid,
    input  wire         n6_start_ready,
    output reg  [31:0]  n6_param_base,
    output reg  [31:0]  n6_x_base,
    input  wire         n6_params_ready,
    input  wire         n6_issue_ready,
    input  wire         n6_busy,
    input  wire         n6_done_valid,
    input  wire         n6_error_valid,
    input  wire         n6_dbg_acc_q88_valid,
    input  wire         n6_dbg_fill_valid,
    output reg  [31:0]  n6_y_dst_base,
    output reg  [31:0]  n6_entry_dst_base,
    output reg          n6_entry_to_sram,
    output reg          n6_dst_bank,
    input  wire         n6_wb_protocol_error,
    input  wire         n6_dbg_stream_error,
    input  wire         n6_dbg_ln_protocol_error,
    input  wire [31:0]  n6_wb_y_writes,
    input  wire [31:0]  n6_wb_entry_writes,

    output reg          ffn1_start_valid,
    input  wire         ffn1_start_ready,
    output reg  [31:0]  ffn1_bias_base,
    output reg  [31:0]  ffn1_spill_base,
    output reg          ffn1_g_sram_mode,
    output reg          ffn1_acc_direct_mode,
    output reg  [31:0]  ffn1_g_sram_base,
    input  wire         ffn1_busy,
    input  wire         ffn1_done_valid,
    input  wire         ffn1_error_valid,
    input  wire [31:0]  ffn1_dbg_tile_drops,
    input  wire [31:0]  ffn1_dbg_output_count,
    output reg  [5:0]   ffn1_row_group_base,
    output reg          ffn1_dst_bank,
    output reg  [6:0]   ffn1_dst_entry,
    output reg  [7:0]   ffn1_entry_count,
    output reg  [6:0]   ffn1_col_tile_count,
    output reg  [8:0]   ffn1_sram_entry_base,
    output reg          ffn1_fill_enable,
    input  wire         ffn1_issue_ready,
    input  wire [1:0]   ffn1_dbg_chain_error,

    output reg          seq_busy,
    output reg          seq_done,
    output reg          seq_error,
    output reg  [7:0]   seq_error_code,
    output reg  [7:0]   seq_stage,
    output reg          doorbell_pulse,
    output reg          core_start_pulse,
    output reg  [63:0]  doorbell_cycles,
    output reg  [63:0]  core_cycles,
    output wire [31:0]  dbg_gemm_issue,
    output wire [31:0]  dbg_gemm_received,
    output wire [31:0]  dbg_writer_completed,
    output wire [31:0]  dbg_writer_available,
    output wire [31:0]  dbg_quant_submitted,
    output wire [31:0]  dbg_quant_completed,
    output wire [31:0]  dbg_softmax_entries,
    output wire [7:0]   dbg_writer_occupancy
);
    localparam ST_IDLE = 3'd0, ST_DESC_REQ = 3'd1, ST_DESC_WAIT = 3'd2;
    localparam ST_CONFIG = 3'd3, ST_RUN = 3'd4, ST_DONE = 3'd5, ST_ERROR = 3'd6;
    localparam ZERO_FP32 = 32'h00008000;

    reg [2:0] state;
    reg [31:0] descriptor_base;
    reg [1:0] descriptor_beat;
    reg [31:0] desc [0:31];
    reg [132:0] descriptor_valid;
    wire [31:0] ctrl = desc[0];
    // KWT-1 uses M/N <= 128 and K <= 256.  Keep the descriptor-start
    // arithmetic at its actual width instead of building a generic 32-bit
    // multiply chain for tile counts that are stored in 8/16-bit registers.
    wire [8:0] desc_m_plus_one = {1'b0, desc[1][7:0]} + 9'd1;
    wire [8:0] desc_n_plus_one = {1'b0, desc[1][23:16]} + 9'd1;
    wire [9:0] desc_k_plus_31 = {1'b0, desc[2][8:0]} + 10'd31;
    wire [7:0] desc_row_groups = desc_m_plus_one[8:1];
    wire [7:0] desc_col_tiles = desc_n_plus_one[8:1];
    wire [7:0] desc_kblocks = {3'd0, desc_k_plus_31[9:5]};
    wire [15:0] desc_total_tiles = desc_row_groups * desc_col_tiles;
    wire [15:0] desc_total_issues = desc_total_tiles * desc_kblocks;

    // A descriptor is a release token: the copy stream writes its source data
    // first and its matching ID word last.  Until then the sequencer leaves the
    // read channel idle instead of executing stale or partially written words.
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            descriptor_valid <= 133'd0;
        else if (DESCRIPTOR_RELEASE && descriptor_commit_valid &&
                 descriptor_commit_index < 133)
            descriptor_valid[descriptor_commit_index] <= 1'b1;
    end

    reg gemm_active, gemm_cmd_started, gemm_done_flag;
    reg gemm_use_n6, gemm_use_ffn1;
    reg [15:0] gemm_m, gemm_n, gemm_k;
    reg [6:0] gemm_activation_offset;
    reg [5:0] gemm_row_group_offset;
    reg [5:0] gemm_col_tile_offset;
    reg [15:0] gemm_issue_count, gemm_total_issues;
    reg [31:0] gemm_received_count, gemm_total_tiles;
    reg [7:0] gemm_row_groups, gemm_col_tiles, gemm_kblocks;
    // Issue coordinates are maintained incrementally.  Dividing gemm_issue_count
    // by the runtime tile dimensions creates a long combinational divider path.
    reg [15:0] current_rg_reg, current_nt_reg, current_kb_reg;
    reg [31:0] writer_available_bytes;

    reg writer_active, writer_done_flag, writer_v_layout;
    reg [31:0] writer_base, writer_expected_bytes;
    reg [31:0] writer_completed_tiles;
    reg writer_beat;
    reg [3:0] writer_credit_count;
    reg [511:0] writer_data_fifo [0:7];
    reg [5:0] writer_rg_fifo [0:7];
    reg [5:0] writer_nt_fifo [0:7];
    reg [2:0] writer_read_ptr, writer_write_ptr;
    reg [3:0] writer_count;
    reg [5:0] tag_rg_fifo [0:7];
    reg [5:0] tag_nt_fifo [0:7];
    reg [2:0] tag_read_ptr, tag_write_ptr;
    reg [3:0] tag_count;

    reg quant_active, quant_pack_started, quant_pack_done, quant_done_flag;
    reg quant_weight, quant_wait_writer;
    reg [31:0] quant_source_base, quant_virtual_base, quant_source_offset;
    reg [15:0] quant_rows, quant_kblocks, quant_total_requests;
    reg [31:0] quant_submitted_count, quant_completed_count;
    reg [15:0] quant_group_reg, quant_kb_reg;

    reg weight_fill_active, weight_fill_started, weight_fill_done;
    reg activation_fill_active, activation_fill_started, activation_fill_done;
    reg n6_start_done, n6_done_flag;
    reg [31:0] n6_y_target_count, n6_entry_target_count;
    reg [31:0] n6_fill_count;
    reg ffn1_start_done, ffn1_done_flag;
    reg [31:0] softmax_entry_count;
    reg softmax_p_lo_ready, softmax_p_hi_ready;
    reg core_started;

    assign weight_src_stride = 32'd128;
    assign activation_src_stride = 32'd128;
    assign weight_priority = 2'd0;
    assign activation_priority = 2'd0;
    assign weight_abort = 1'b0;
    assign activation_abort = 1'b0;
    assign pack_abort = 1'b0;
    assign quant_req_valid_len = 6'd32;
    assign quant_req_last = 1'b1;
    assign quant_rd_priority = 2'd0;
    assign softmax_dst_bank = 1'b0;
    assign dbg_gemm_issue = {16'd0, gemm_issue_count};
    assign dbg_gemm_received = gemm_received_count;
    assign dbg_writer_completed = writer_completed_tiles;
    assign dbg_writer_available = writer_available_bytes;
    assign dbg_quant_submitted = quant_submitted_count;
    assign dbg_quant_completed = quant_completed_count;
    assign dbg_softmax_entries = softmax_entry_count;
    assign dbg_writer_occupancy = {4'd0, writer_count};

    wire [31:0] status_word = {seq_error_code, 8'd0, seq_stage, 3'd0,
                               seq_error, seq_done, seq_busy};
    assign seq_csr_cmd_ready = !seq_csr_rsp_valid &&
                               (seq_csr_cmd_read || state == ST_IDLE);

    wire [15:0] current_rg = current_rg_reg;
    wire [15:0] current_nt = current_nt_reg;
    wire [15:0] current_kb = current_kb_reg;
    wire current_last_kb = current_kb + 1'b1 == gemm_kblocks;
    wire current_last_issue = gemm_issue_count + 1'b1 == gemm_total_issues;
    wire [15:0] rows_left = gemm_m - current_rg * 2;
    wire [15:0] cols_left = gemm_n - current_nt * 2;
    wire [1:0] valid_rows = rows_left >= 2 ? 2'd2 : rows_left[1:0];
    wire [1:0] valid_cols = cols_left >= 2 ? 2'd2 : cols_left[1:0];

    wire gemm_output_valid = gemm_active &&
        (writer_active ? (&mxe_valid_out[1:0]) :
         gemm_use_n6 ? n6_dbg_acc_q88_valid :
         gemm_use_ffn1 ? dbg_mxe_acc65_valid : dbg_fx_result_valid);
    wire gemm_issue_fire = mxe_valid_in;
    wire tag_push = gemm_issue_fire && writer_active && current_last_kb;
    wire tag_pop = gemm_output_valid && writer_active;
    wire writer_push = tag_pop;
    wire writer_last_beat = writer_beat;
    wire writer_pop = seq_wr_valid && seq_wr_ready && writer_last_beat;
    // Two horizontally adjacent 2x2 tiles form four columns (16 B) per row.
    wire writer_pair_mode = !writer_v_layout && !gemm_col_tiles[0];
    wire [2:0] writer_pair_read_ptr = writer_read_ptr + 3'd1;
    wire [5:0] writer_last_nt = writer_pair_mode ?
        writer_nt_fifo[writer_pair_read_ptr] : writer_nt_fifo[writer_read_ptr];

    wire [15:0] quant_group = quant_group_reg;
    wire [15:0] quant_kb = quant_kb_reg;
    wire [15:0] quant_lane = {15'd0, quant_submitted_count[0]};
    wire [15:0] quant_line = quant_group * 2 + quant_lane;
    wire quant_real_line = quant_line < quant_rows;
    wire [15:0] quant_group_rows = (quant_group + 1'b1) * 2 >= quant_rows ?
                                   quant_rows : (quant_group + 1'b1) * 2;
    wire [31:0] quant_required = quant_weight ?
        (quant_kb + 1'b1) * quant_rows * 128 :
        quant_group_rows * quant_kblocks * 128 + quant_source_offset;
    wire quant_source_ready = !quant_wait_writer || !quant_real_line ||
                              writer_available_bytes >= quant_required;

    reg [31:0] writer_target_addr;
    reg [63:0] writer_row_data;
    reg [63:0] writer_pair_row_data;
    reg [63:0] writer_v_column_data;
    reg [31:0] writer_row_index;
    always @* begin
        writer_row_index = writer_rg_fifo[writer_read_ptr] * 2 +
                           (writer_v_layout ? 32'd0 : {31'd0, writer_beat});
        writer_row_data = writer_data_fifo[writer_read_ptr][writer_beat*64 +: 64];
        writer_pair_row_data = writer_data_fifo[writer_pair_read_ptr][writer_beat*64 +: 64];
        // Gather the selected column from both rows of the 2x2 tile.
        writer_v_column_data = {
            writer_data_fifo[writer_read_ptr][64 + writer_beat*32 +: 32],
            writer_data_fifo[writer_read_ptr][writer_beat*32 +: 32]};
        if (writer_v_layout) begin
            writer_target_addr = writer_base +
                ((writer_row_index / 32) * gemm_n +
                 (gemm_col_tile_offset + writer_nt_fifo[writer_read_ptr]) * 2 + writer_beat) * 128 +
                (writer_row_index % 32) * 4;
            seq_wr_data = {4{writer_v_column_data}};
            seq_wr_strb = 32'h000000ff << {writer_target_addr[4:3], 3'd0};
        end else begin
            writer_target_addr = writer_base +
                (writer_row_index * gemm_n + writer_nt_fifo[writer_read_ptr] * 2) * 4;
            if (writer_pair_mode) begin
                seq_wr_data = {2{writer_pair_row_data, writer_row_data}};
                seq_wr_strb = writer_target_addr[4] ? 32'hffff0000 : 32'h0000ffff;
            end else begin
                seq_wr_data = {4{writer_row_data}};
                seq_wr_strb = 32'h000000ff << {writer_target_addr[4:3], 3'd0};
            end
            // Odd-M GEMMs still emit a two-row tile.  Retire the padded row
            // for flow control, but never write outside the logical matrix.
            if (writer_row_index >= gemm_m) seq_wr_strb = 32'd0;
        end
        seq_wr_valid = writer_active &&
                       (writer_pair_mode ? writer_count >= 2 : writer_count != 0);
        seq_wr_addr = {writer_target_addr[31:5], 5'd0};
    end

    always @* begin
        seq_rd_valid = state == ST_DESC_REQ &&
                       (!DESCRIPTOR_RELEASE || descriptor_valid[seq_stage]);
        seq_rd_addr = descriptor_base + seq_stage * 128 + descriptor_beat * 32;

        weight_start_valid = weight_fill_active && !weight_fill_started && !weight_fill_done;
        activation_start_valid = activation_fill_active && !activation_fill_started && !activation_fill_done;
        n6_start_valid = ctrl[6] && !n6_start_done && state == ST_RUN;
        ffn1_start_valid = ctrl[8] && !ffn1_start_done && state == ST_RUN;

        pack_start_valid = quant_active && !quant_pack_started && !quant_done_flag;
        quant_req_valid = quant_active && quant_pack_started && !quant_done_flag &&
                          quant_submitted_count < quant_total_requests && quant_source_ready;
        quant_req_block_id = quant_submitted_count[7:0];
        quant_req_dst_data_addr = quant_virtual_base + quant_submitted_count * 128;
        quant_req_dst_scale_addr = quant_req_dst_data_addr + 64;
        if (!quant_real_line) begin
            quant_req_src_addr = ZERO_FP32;
        end else if (quant_weight) begin
            quant_req_src_addr = quant_source_base + (quant_kb * quant_rows + quant_line) * 128;
        end else begin
            quant_req_src_addr = quant_source_base + (quant_line * quant_kblocks + quant_kb) * 128;
        end

        mxe_cmd_valid = gemm_active && !gemm_cmd_started && !gemm_done_flag;
        mxe_result_fmt = !writer_active;
        mxe_valid_in = 1'b0;
        mxe_last_in = 1'b0;
        mxe_tile_last = 1'b0;
        softmax_group_cmd_valid = 1'b0;
        softmax_group_cmd_row_group = gemm_row_group_offset + current_rg[5:0];
        activation_reuse_buffer_rd_base = gemm_activation_offset + current_rg * gemm_kblocks;
        weight_reuse_buffer_rd_base = (gemm_col_tile_offset + current_nt) * gemm_kblocks;
        mxe_tile_row_group = gemm_row_group_offset + current_rg[5:0];
        mxe_tile_col_tile = gemm_col_tile_offset + current_nt[5:0];
        mxe_tile_row_valid = (4'd1 << valid_rows) - 1'b1;
        mxe_tile_col_valid = (4'd1 << valid_cols) - 1'b1;
        if (gemm_active && gemm_cmd_started && !gemm_done_flag &&
            gemm_issue_count < gemm_total_issues) begin
            mxe_valid_in = 1'b1;
            mxe_last_in = current_last_kb;
            mxe_tile_last = current_last_issue;
            if (ctrl[9] && current_nt == 0 && current_kb == 0) begin
                softmax_group_cmd_valid = 1'b1;
                if (!softmax_group_cmd_ready) mxe_valid_in = 1'b0;
            end
            if (gemm_use_n6 && current_kb == 0 && !n6_issue_ready) mxe_valid_in = 1'b0;
            if (gemm_use_ffn1 && current_kb == 0 && !ffn1_issue_ready) mxe_valid_in = 1'b0;
            if (writer_active && current_last_kb && writer_credit_count >= 8) mxe_valid_in = 1'b0;
        end
    end

    reg stage_complete;
    always @* begin
        stage_complete = 1'b1;
        if (ctrl[0] && !gemm_done_flag) stage_complete = 1'b0;
        if (ctrl[1] && !writer_done_flag) stage_complete = 1'b0;
        if (ctrl[3] && !quant_done_flag) stage_complete = 1'b0;
        if (ctrl[4] && !weight_fill_done) stage_complete = 1'b0;
        if (ctrl[5] && !activation_fill_done) stage_complete = 1'b0;
        if (ctrl[7]) begin
            if (!n6_done_flag || n6_busy) stage_complete = 1'b0;
            if (ctrl[18]) begin
                // Targets are captured at stage start.  Runtime completion uses
                // equality only, keeping two 32-bit subtractors off the
                // stage_complete -> seq_stage critical path.
                if (n6_wb_y_writes != n6_y_target_count ||
                    n6_wb_entry_writes != n6_entry_target_count)
                    stage_complete = 1'b0;
            end else begin
                if (n6_wb_y_writes != n6_y_target_count || n6_fill_count != 100)
                    stage_complete = 1'b0;
            end
        end
        if (ctrl[8] && (!ffn1_done_flag || ffn1_busy ||
                        ffn1_dbg_output_count != {24'd0, ffn1_entry_count}))
            stage_complete = 1'b0;
        if (ctrl[10] && softmax_entry_count != 200) stage_complete = 1'b0;
        if (ctrl[11] && !softmax_p_hi_ready) stage_complete = 1'b0;
        if (ctrl[28] && !softmax_p_lo_ready) stage_complete = 1'b0;
    end

    wire hardware_error = quant_error || quant_adapter_error || pack_error_valid ||
        pack_fill_collision || weight_error_valid || activation_error_valid ||
        softmax_error || adapter_rd_error || adapter_wr_error || error_pending ||
        n6_error_valid || n6_wb_protocol_error || n6_dbg_stream_error ||
        n6_dbg_ln_protocol_error || ffn1_error_valid || (|ffn1_dbg_chain_error) ||
        (|ffn1_dbg_tile_drops) || (|dbg_fx_result_error_mask && gemm_active && ctrl[9]);
    reg [7:0] hardware_error_code;
    always @* begin
        if (quant_error) hardware_error_code = 8'd40;
        else if (quant_adapter_error) hardware_error_code = 8'd41;
        else if (pack_error_valid) hardware_error_code = 8'd42;
        else if (pack_fill_collision) hardware_error_code = 8'd43;
        else if (weight_error_valid) hardware_error_code = 8'd44;
        else if (activation_error_valid) hardware_error_code = 8'd45;
        else if (softmax_error) hardware_error_code = 8'd46;
        else if (adapter_rd_error) hardware_error_code = 8'd47;
        else if (adapter_wr_error) hardware_error_code = 8'd48;
        else if (error_pending) hardware_error_code = 8'd49;
        else if (n6_error_valid) hardware_error_code = 8'd50;
        else if (n6_wb_protocol_error) hardware_error_code = 8'd51;
        else if (n6_dbg_stream_error) hardware_error_code = 8'd52;
        else if (n6_dbg_ln_protocol_error) hardware_error_code = 8'd53;
        else if (ffn1_error_valid) hardware_error_code = 8'd54;
        else if (|ffn1_dbg_chain_error) hardware_error_code = 8'd55;
        else if (|ffn1_dbg_tile_drops) hardware_error_code = 8'd56;
        else hardware_error_code = 8'd57;
    end

    integer word_index;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= ST_IDLE;
            descriptor_base <= 32'h00001000;
            descriptor_beat <= 0;
            seq_csr_rsp_valid <= 0;
            seq_csr_rsp_rdata <= 0;
            seq_csr_rsp_err <= 0;
            seq_busy <= 0;
            seq_done <= 0;
            seq_error <= 0;
            seq_error_code <= 0;
            seq_stage <= 0;
            doorbell_pulse <= 0;
            core_start_pulse <= 0;
            doorbell_cycles <= 0;
            core_cycles <= 0;
            core_started <= 0;
            gemm_active <= 0;
            gemm_cmd_started <= 0;
            gemm_done_flag <= 0;
            gemm_use_n6 <= 0;
            gemm_use_ffn1 <= 0;
            gemm_m <= 0; gemm_n <= 0; gemm_k <= 0;
            gemm_activation_offset <= 0; gemm_row_group_offset <= 0; gemm_col_tile_offset <= 0;
            gemm_issue_count <= 0; current_rg_reg <= 0; current_nt_reg <= 0; current_kb_reg <= 0; gemm_total_issues <= 0;
            gemm_received_count <= 0; gemm_total_tiles <= 0;
            gemm_row_groups <= 0; gemm_col_tiles <= 0; gemm_kblocks <= 0;
            activation_reuse_buffer_bank <= 0;
            weight_reuse_buffer_bank <= 0;
            writer_active <= 0; writer_done_flag <= 0; writer_v_layout <= 0;
            writer_base <= 0; writer_expected_bytes <= 0;
            writer_completed_tiles <= 0; writer_available_bytes <= 0;
            writer_beat <= 0; writer_credit_count <= 0;
            writer_read_ptr <= 0; writer_write_ptr <= 0; writer_count <= 0;
            tag_read_ptr <= 0; tag_write_ptr <= 0; tag_count <= 0;
            quant_active <= 0; quant_pack_started <= 0; quant_pack_done <= 0;
            quant_done_flag <= 0; quant_weight <= 0; quant_wait_writer <= 0;
            quant_source_base <= 0; quant_virtual_base <= 0; quant_source_offset <= 0;
            quant_rows <= 0; quant_kblocks <= 0; quant_total_requests <= 0;
            quant_submitted_count <= 0; quant_completed_count <= 0; quant_group_reg <= 0; quant_kb_reg <= 0;
            pack_block_count <= 0; pack_dst_is_weight <= 0; pack_dst_bank <= 0; pack_dst_entry <= 0;
            weight_fill_active <= 0; weight_fill_started <= 0; weight_fill_done <= 0;
            activation_fill_active <= 0; activation_fill_started <= 0; activation_fill_done <= 0;
            weight_src_base <= 0; weight_block_count <= 0; weight_dst_bank <= 0; weight_dst_entry <= 0;
            activation_src_base <= 0; activation_block_count <= 0; activation_dst_bank <= 0; activation_dst_entry <= 0;
            n6_start_done <= 0; n6_done_flag <= 0; n6_fill_count <= 0;
            n6_y_target_count <= 0; n6_entry_target_count <= 0;
            n6_param_base <= 0; n6_x_base <= 0; n6_y_dst_base <= 0; n6_entry_dst_base <= 0;
            n6_entry_to_sram <= 0; n6_dst_bank <= 0;
            ffn1_start_done <= 0; ffn1_done_flag <= 0;
            ffn1_bias_base <= 0; ffn1_spill_base <= 0; ffn1_g_sram_mode <= 0; ffn1_acc_direct_mode <= 0; ffn1_g_sram_base <= 0;
            ffn1_row_group_base <= 0; ffn1_dst_bank <= 0; ffn1_dst_entry <= 0;
            ffn1_entry_count <= 0; ffn1_col_tile_count <= 0; ffn1_sram_entry_base <= 0;
            ffn1_fill_enable <= 0;
            softmax_entry_count <= 0; softmax_p_lo_ready <= 0; softmax_p_hi_ready <= 0;
        end else begin
            doorbell_pulse <= 1'b0;
            core_start_pulse <= 1'b0;

            if (seq_csr_rsp_valid && seq_csr_rsp_ready) seq_csr_rsp_valid <= 1'b0;
            if (seq_csr_cmd_valid && seq_csr_cmd_ready) begin
                seq_csr_rsp_valid <= 1'b1;
                seq_csr_rsp_err <= 1'b0;
                if (seq_csr_cmd_read) begin
                    seq_csr_rsp_rdata <= status_word;
                end else if (seq_csr_cmd_addr == 32'ha007ffe0 && state == ST_IDLE) begin
                    seq_csr_rsp_rdata <= 32'd0;
                    descriptor_base <= seq_csr_cmd_wdata;
                    descriptor_beat <= 0;
                    seq_stage <= 0;
                    seq_busy <= 1'b1;
                    seq_done <= 1'b0;
                    seq_error <= 1'b0;
                    seq_error_code <= 0;
                    doorbell_cycles <= 0;
                    core_cycles <= 0;
                    core_started <= 0;
                    softmax_entry_count <= 0;
                    softmax_p_lo_ready <= 0;
                    softmax_p_hi_ready <= 0;
                    quant_active <= 0;
                    writer_active <= 0;
                    gemm_active <= 0;
                    weight_fill_active <= 0;
                    activation_fill_active <= 0;
                    doorbell_pulse <= 1'b1;
                    state <= ST_DESC_REQ;
                end else begin
                    seq_csr_rsp_rdata <= 32'd16;
                    seq_csr_rsp_err <= 1'b1;
                end
            end

            // Split the 64-bit diagnostic counters at bit 32.  This preserves
            // the exact count while avoiding a 64-bit ripple-carry timing path.
            if (seq_busy) begin
                doorbell_cycles[31:0] <= doorbell_cycles[31:0] + 1'b1;
                if (&doorbell_cycles[31:0])
                    doorbell_cycles[63:32] <= doorbell_cycles[63:32] + 1'b1;
            end
            if (core_started && seq_busy) begin
                core_cycles[31:0] <= core_cycles[31:0] + 1'b1;
                if (&core_cycles[31:0])
                    core_cycles[63:32] <= core_cycles[63:32] + 1'b1;
            end

            if (weight_start_valid && weight_start_ready) weight_fill_started <= 1'b1;
            if (activation_start_valid && activation_start_ready) activation_fill_started <= 1'b1;
            if (weight_done_valid && weight_fill_active) weight_fill_done <= 1'b1;
            if (activation_done_valid && activation_fill_active) activation_fill_done <= 1'b1;
            if (n6_start_valid && n6_start_ready) n6_start_done <= 1'b1;
            if (n6_done_valid) n6_done_flag <= 1'b1;
            if (n6_dbg_fill_valid && ctrl[6]) n6_fill_count <= n6_fill_count + 1'b1;
            if (ffn1_start_valid && ffn1_start_ready) ffn1_start_done <= 1'b1;
            if (ffn1_done_valid) ffn1_done_flag <= 1'b1;

            if (dbg_softmax_fill_valid) begin
                if (softmax_entry_count >= 200) begin
                    seq_error <= 1'b1; seq_error_code <= 8'd31; state <= ST_ERROR;
                end else begin
                    softmax_entry_count <= softmax_entry_count + 1'b1;
                    // P_hi intentionally reuses physical Entries 0..71 after
                    // PV_lo consumes P_lo.  Track the global stream position,
                    // not the wrapped 7-bit physical address.
                    if (softmax_entry_count == 127 && dbg_softmax_fill_last)
                        softmax_p_lo_ready <= 1'b1;
                    if (softmax_entry_count == 199 && dbg_softmax_fill_last)
                        softmax_p_hi_ready <= 1'b1;
                end
            end

            if (mxe_cmd_valid && mxe_cmd_ready) gemm_cmd_started <= 1'b1;
            if (gemm_issue_fire) begin
                gemm_issue_count <= gemm_issue_count + 1'b1;
                if (current_kb + 1'b1 == gemm_kblocks) begin
                    current_kb_reg <= 0;
                    if (current_nt + 1'b1 == gemm_col_tiles) begin
                        current_nt_reg <= 0;
                        current_rg_reg <= current_rg_reg + 1'b1;
                    end else begin
                        current_nt_reg <= current_nt_reg + 1'b1;
                    end
                end else begin
                    current_kb_reg <= current_kb_reg + 1'b1;
                end
            end
            if (gemm_output_valid) begin
                if (gemm_received_count >= gemm_total_tiles) begin
                    seq_error <= 1'b1; seq_error_code <= 8'd32; state <= ST_ERROR;
                end else gemm_received_count <= gemm_received_count + 1'b1;
                if (writer_active && mxe_valid_out[1:0] != 2'b11 && |mxe_valid_out[1:0]) begin
                    seq_error <= 1'b1; seq_error_code <= 8'd33; state <= ST_ERROR;
                end
            end
            if (gemm_active && gemm_issue_count == gemm_total_issues &&
                gemm_received_count == gemm_total_tiles) gemm_done_flag <= 1'b1;

            case ({tag_push, tag_pop})
                2'b10: tag_count <= tag_count + 1'b1;
                2'b01: tag_count <= tag_count - 1'b1;
                default: tag_count <= tag_count;
            endcase
            if (tag_push) begin
                if (tag_count >= 8 && !tag_pop) begin
                    seq_error <= 1'b1; seq_error_code <= 8'd34; state <= ST_ERROR;
                end else begin
                    tag_rg_fifo[tag_write_ptr] <= current_rg[5:0];
                    tag_nt_fifo[tag_write_ptr] <= current_nt[5:0];
                    tag_write_ptr <= tag_write_ptr + 1'b1;
                end
            end
            if (tag_pop) begin
                if (tag_count == 0) begin
                    seq_error <= 1'b1; seq_error_code <= 8'd35; state <= ST_ERROR;
                end else begin
                    if (writer_count >= 8 && !writer_pop) begin
                        seq_error <= 1'b1; seq_error_code <= 8'd36; state <= ST_ERROR;
                    end else begin
                        writer_data_fifo[writer_write_ptr] <= mxe_data_out;
                        writer_rg_fifo[writer_write_ptr] <= tag_rg_fifo[tag_read_ptr];
                        writer_nt_fifo[writer_write_ptr] <= tag_nt_fifo[tag_read_ptr];
                        writer_write_ptr <= writer_write_ptr + 1'b1;
                    end
                    tag_read_ptr <= tag_read_ptr + 1'b1;
                end
            end
            case ({writer_push, writer_pop})
                2'b10: writer_count <= writer_count + 1'b1;
                2'b01: writer_count <= writer_count -
                    (writer_pair_mode ? 4'd2 : 4'd1);
                2'b11: begin
                    if (writer_pair_mode) writer_count <= writer_count - 1'b1;
                end
                default: writer_count <= writer_count;
            endcase
            case ({tag_push, writer_pop})
                2'b10: writer_credit_count <= writer_credit_count + 1'b1;
                2'b01: writer_credit_count <= writer_credit_count -
                    (writer_pair_mode ? 4'd2 : 4'd1);
                2'b11: begin
                    if (writer_pair_mode) writer_credit_count <= writer_credit_count - 1'b1;
                end
                default: writer_credit_count <= writer_credit_count;
            endcase
            if (seq_wr_valid && seq_wr_ready) begin
                if (writer_last_beat) begin
                    writer_beat <= 0;
                    writer_read_ptr <= writer_read_ptr +
                        (writer_pair_mode ? 3'd2 : 3'd1);
                    writer_completed_tiles <= writer_completed_tiles +
                        (writer_pair_mode ? 32'd2 : 32'd1);
                    if (writer_last_nt + 1'b1 == gemm_col_tiles) begin
                        if (writer_v_layout) begin
                            if (writer_completed_tiles +
                                (writer_pair_mode ? 32'd2 : 32'd1) == gemm_total_tiles ||
                                writer_rg_fifo[writer_read_ptr] + 1'b1 == gemm_row_groups)
                                writer_available_bytes <= ((gemm_m + 31) / 32) * gemm_n * 128;
                            else
                                writer_available_bytes <= ((writer_rg_fifo[writer_read_ptr] + 1'b1) / 16) * gemm_n * 128;
                        end else begin
                            // The completed-tile count is the authoritative final
                            // watermark.  FIFO read pointers may already advance
                            // on the last paired write and must not suppress credit.
                            if (writer_completed_tiles +
                                (writer_pair_mode ? 32'd2 : 32'd1) == gemm_total_tiles)
                                writer_available_bytes <= gemm_m * gemm_n * 4;
                            else if ((writer_rg_fifo[writer_read_ptr] + 1'b1) * 2 >= gemm_m)
                                writer_available_bytes <= gemm_m * gemm_n * 4;
                            else
                                writer_available_bytes <= (writer_rg_fifo[writer_read_ptr] + 1'b1) * 2 * gemm_n * 4;
                        end
                    end
                end else writer_beat <= writer_beat + 1'b1;
            end
            if (writer_active && writer_completed_tiles == gemm_total_tiles && writer_count == 0)
                writer_done_flag <= 1'b1;

            if (pack_start_valid && pack_start_ready) quant_pack_started <= 1'b1;
            if (quant_req_valid && quant_req_ready) begin
                quant_submitted_count <= quant_submitted_count + 1'b1;
                if (quant_submitted_count[0]) begin
                    if (quant_kb_reg + 1'b1 == quant_kblocks) begin
                        quant_kb_reg <= 0;
                        quant_group_reg <= quant_group_reg + 1'b1;
                    end else begin
                        quant_kb_reg <= quant_kb_reg + 1'b1;
                    end
                end
            end
            if (quant_done_valid && quant_active) begin
                if (quant_done_block_id != quant_completed_count[7:0] || !quant_done_last ||
                    quant_completed_count >= quant_total_requests) begin
                    seq_error <= 1'b1; seq_error_code <= 8'd37; state <= ST_ERROR;
                end else quant_completed_count <= quant_completed_count + 1'b1;
            end
            if (pack_done_valid && quant_active) quant_pack_done <= 1'b1;
            if (quant_active && quant_completed_count == quant_total_requests && quant_pack_done)
                quant_done_flag <= 1'b1;

            case (state)
                ST_DESC_REQ: begin
                    if (seq_rd_valid && seq_rd_ready) state <= ST_DESC_WAIT;
                end
                ST_DESC_WAIT: begin
                    if (seq_rd_resp_valid) begin
                        for (word_index = 0; word_index < 8; word_index = word_index + 1)
                            desc[descriptor_beat*8 + word_index] <= seq_rd_resp_data[word_index*32 +: 32];
                        if (descriptor_beat == 3) state <= ST_CONFIG;
                        else begin
                            descriptor_beat <= descriptor_beat + 1'b1;
                            state <= ST_DESC_REQ;
                        end
                    end
                end
                ST_CONFIG: begin
                    descriptor_beat <= 0;
                    gemm_active <= ctrl[0];
                    gemm_done_flag <= !ctrl[0];
                    gemm_cmd_started <= 1'b0;
                    gemm_issue_count <= 0; current_rg_reg <= 0; current_nt_reg <= 0; current_kb_reg <= 0;
                    gemm_received_count <= 0;
                    if (ctrl[0]) begin
                        gemm_m <= desc[1][15:0]; gemm_n <= desc[1][31:16]; gemm_k <= desc[2][15:0];
                        gemm_activation_offset <= desc[2][22:16];
                        gemm_row_group_offset <= desc[3][5:0];
                        gemm_col_tile_offset <= desc[22][5:0];
                        gemm_row_groups <= desc_row_groups;
                        gemm_col_tiles <= desc_col_tiles;
                        gemm_kblocks <= desc_kblocks;
                        gemm_total_issues <= desc_total_issues;
                        gemm_total_tiles <= {16'd0, desc_total_tiles};
                        activation_reuse_buffer_bank <= ctrl[25];
                        weight_reuse_buffer_bank <= ctrl[26];
                        gemm_use_n6 <= ctrl[27];
                        gemm_use_ffn1 <= ctrl[8];
                    end
                    if (ctrl[13]) begin
                        activation_reuse_buffer_bank <= ctrl[25];
                        weight_reuse_buffer_bank <= ctrl[26];
                    end
                    writer_active <= ctrl[1];
                    if (ctrl[1]) begin
                        writer_done_flag <= 1'b0;
                        writer_base <= desc[4];
                        writer_expected_bytes <= desc[5];
                        writer_v_layout <= ctrl[24];
                        writer_completed_tiles <= 0;
                        writer_available_bytes <= 0;
                        writer_beat <= 0; writer_credit_count <= 0;
                        writer_read_ptr <= 0; writer_write_ptr <= 0; writer_count <= 0;
                        tag_read_ptr <= 0; tag_write_ptr <= 0; tag_count <= 0;
                    end else writer_done_flag <= 1'b1;
                    quant_active <= ctrl[2];
                    if (ctrl[2]) begin
                        quant_pack_started <= 0; quant_pack_done <= 0; quant_done_flag <= 0;
                        quant_weight <= ctrl[14];
                        quant_wait_writer <= ctrl[17];
                        quant_source_base <= desc[6];
                        quant_rows <= desc[7][15:0]; quant_kblocks <= desc[7][31:16];
                        quant_total_requests <= ((desc[7][15:0] + 1) / 2) * 2 * desc[7][31:16];
                        quant_source_offset <= desc[8]; quant_virtual_base <= desc[9];
                        quant_submitted_count <= 0; quant_completed_count <= 0; quant_group_reg <= 0; quant_kb_reg <= 0;
                        pack_block_count <= ((desc[7][15:0] + 1) / 2) * 2 * desc[7][31:16];
                        pack_dst_is_weight <= ctrl[15]; pack_dst_bank <= ctrl[16];
                        pack_dst_entry <= desc[3][22:16];
                    end else quant_done_flag <= 1'b1;
                    weight_fill_active <= ctrl[4];
                    weight_fill_started <= 0; weight_fill_done <= !ctrl[4];
                    if (ctrl[4]) begin
                        weight_src_base <= desc[10]; weight_block_count <= desc[11][15:0];
                        weight_dst_entry <= desc[11][22:16]; weight_dst_bank <= desc[11][24];
                    end
                    activation_fill_active <= ctrl[5];
                    activation_fill_started <= 0; activation_fill_done <= !ctrl[5];
                    if (ctrl[5]) begin
                        activation_src_base <= desc[12]; activation_block_count <= desc[13][15:0];
                        activation_dst_entry <= desc[13][22:16]; activation_dst_bank <= desc[13][24];
                    end
                    if (ctrl[6]) begin
                        n6_start_done <= 0; n6_done_flag <= 0; n6_fill_count <= 0;
                        // 400 paired Y writes and 100 entry writes per N6 stage.
                        n6_y_target_count <= n6_wb_y_writes + 32'd400;
                        n6_entry_target_count <= n6_wb_entry_writes + 32'd100;
                        n6_param_base <= desc[14]; n6_x_base <= desc[15];
                        n6_y_dst_base <= desc[16]; n6_entry_dst_base <= desc[17];
                        n6_entry_to_sram <= ctrl[18]; n6_dst_bank <= ctrl[19];
                    end else if (!ctrl[7]) n6_done_flag <= n6_done_flag;
                    if (ctrl[8]) begin
                        ffn1_start_done <= 0; ffn1_done_flag <= 0;
                        ffn1_bias_base <= desc[18]; ffn1_spill_base <= desc[19];
                        ffn1_g_sram_base <= desc[20]; ffn1_g_sram_mode <= ctrl[20];
                        ffn1_acc_direct_mode <= ctrl[29];
                        ffn1_row_group_base <= desc[21][5:0]; ffn1_dst_entry <= desc[21][14:8];
                        ffn1_entry_count <= desc[21][23:16];
                        ffn1_col_tile_count <= desc[23][6:0];
                        ffn1_sram_entry_base <= desc[23][24:16];
                        ffn1_dst_bank <= ctrl[21]; ffn1_fill_enable <= ctrl[22];
                    end
                    state <= ST_RUN;
                end
                ST_RUN: begin
                    if (stage_complete) begin
                        gemm_active <= 1'b0;
                        weight_fill_active <= 1'b0;
                        activation_fill_active <= 1'b0;
                        if (seq_stage == 0 && !core_started) begin
                            core_started <= 1'b1;
                            core_start_pulse <= 1'b1;
                        end
                        if (ctrl[12]) begin
                            seq_busy <= 1'b0;
                            seq_done <= 1'b1;
                            state <= ST_DONE;
                        end else begin
                            seq_stage <= seq_stage + 1'b1;
                            state <= ST_DESC_REQ;
                        end
                    end
                end
                ST_DONE: begin
                    seq_busy <= 1'b0;
                    seq_done <= 1'b1;
                end
                ST_ERROR: begin
                    seq_busy <= 1'b0;
                    seq_error <= 1'b1;
                end
                default: begin end
            endcase

            if (seq_busy && hardware_error && state != ST_ERROR) begin
                seq_error <= 1'b1;
                if (seq_error_code == 0) seq_error_code <= hardware_error_code;
                seq_busy <= 1'b0;
                state <= ST_ERROR;
            end
        end
    end
endmodule
