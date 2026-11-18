// Real E203 + shared-SRAM task sequencer + complete Encoder RTL integration.
// The testbench owns init writes only while the sequencer is idle.  After the
// E203 DOORBELL, no testbench signal participates in engine scheduling.
module encoder_e203_top (
    input wire host_dtcm_cmd_valid,
    output wire host_dtcm_cmd_ready,
    input wire [31:0] host_dtcm_cmd_addr,
    input wire [31:0] host_dtcm_cmd_wdata,
    output wire host_dtcm_rsp_valid,
    input wire host_dtcm_rsp_ready,
    output wire dbg_cpu_copy_fire,
    output wire [31:0] dbg_cpu_copy_addr,
    output wire [31:0] dbg_cpu_copy_data,
    output wire [3:0] dbg_cpu_copy_mask,

    input  wire         clk,
    input  wire         rst_n,
    input  wire         cpu_rst_n,
    input  wire         tb_init_valid,
    output wire         tb_init_ready,
    input  wire [31:0]  tb_init_addr,
    input  wire [255:0] tb_init_data,
    input  wire [31:0]  tb_init_strb,

    output wire         dbg_desc_rd_valid,
    output wire         dbg_desc_rd_ready,
    output wire         dbg_desc_rd_resp_valid,
    output wire [31:0]  dbg_desc_rd_addr,

    output wire         seq_busy,
    output wire         seq_done,
    output wire         seq_error,
    output wire [7:0]   seq_error_code,
    output wire [7:0]   seq_stage,
    output wire         doorbell_pulse,
    output wire         core_start_pulse,
    output wire [63:0]  doorbell_cycles,
    output wire [63:0]  core_cycles,
    output wire [31:0]  dbg_gemm_issue,
    output wire [31:0]  dbg_gemm_received,
    output wire [31:0]  dbg_writer_completed,
    output wire [31:0]  dbg_writer_available,
    output wire [31:0]  dbg_quant_submitted,
    output wire [31:0]  dbg_quant_completed,
    output wire [31:0]  dbg_softmax_entries,
    output wire [7:0]   dbg_writer_occupancy,
    output wire         dbg_sram_wr_valid,
    output wire         dbg_sram_wr_ready,
    output wire [31:0]  dbg_sram_wr_addr,
    output wire [31:0]  dbg_sram_wr_strb,
    output wire [255:0] dbg_sram_wr_data,
    output wire [511:0] dbg_softmax_fill_data,
    output wire [15:0]  dbg_softmax_fill_scale,
    output wire         dbg_p_fill_valid,
    output wire [6:0]   dbg_p_fill_entry,

    output wire         n6_dbg_y_valid,
    output wire [63:0]  n6_dbg_y_data,
    output wire [5:0]   n6_dbg_y_row_group,
    output wire [4:0]   n6_dbg_y_pair_index,
    output wire [1:0]   n6_dbg_y_row_valid,
    output wire         n6_dbg_y_last,
    output wire [3:0]   n6_dbg_y_error,
    output wire         n6_dbg_fill_valid,
    output wire         n6_dbg_fill_bank,
    output wire [6:0]   n6_dbg_fill_entry,
    output wire [511:0] n6_dbg_fill_data,
    output wire [15:0]  n6_dbg_fill_scale,
    output wire         n6_dbg_fill_last,
    output wire [31:0]  n6_wb_y_writes,
    output wire [31:0]  n6_wb_entry_writes,
    output wire [31:0]  n6_dbg_acc_received,
    output wire [31:0]  n6_dbg_residual_beats,
    output wire [31:0]  n6_dbg_tile_drops,
    output wire [31:0]  ffn1_dbg_tile_drops,

    output wire [31:0]  inspect_pc,
    output wire         complete_write_pulse,
    output wire [31:0]  complete_write_data,
    output wire         complete_accepted
);
    // E203 external memory bus.  NICE CSR commands and the final firmware
    // completion store share this real CPU master interface.
    wire        mem_cmd_valid, mem_cmd_ready, mem_cmd_read;
    wire [31:0] mem_cmd_addr, mem_cmd_wdata;
    wire [3:0]  mem_cmd_wmask;
    wire        mem_rsp_valid, mem_rsp_ready, mem_rsp_err;
    wire [31:0] mem_rsp_rdata;
    // The CPU's native 32-bit ICB is also the host sysbus.  No width expansion
    // or private SRAM write port remains in the DTCM-to-shared-SRAM copy path.
    // The bridge arbitrates host writes with sequencer traffic.  Data readiness
    // is provided by the counted-prefix firmware schedule, not by freezing the
    // host port for the whole compute window.
    wire cpu_copy_selected = mem_cmd_addr >= 32'ha1000000 && mem_cmd_addr < 32'ha1080000;
    wire host_sysbus_cmd_valid = mem_cmd_valid && cpu_copy_selected;
    wire host_sysbus_cmd_ready;
    wire host_sysbus_rsp_valid, host_sysbus_rsp_err;
    wire [31:0] host_sysbus_rsp_rdata;
    wire host_sysbus_rsp_ready = mem_rsp_ready;
    wire [31:0] cpu_copy_offset = mem_cmd_addr - 32'ha1000000;
    wire cpu_copy_ready = host_sysbus_cmd_ready;
    wire [7:0] descriptor_commit_index = (cpu_copy_offset - 32'h00001000) >> 7;
    wire descriptor_commit_valid = dbg_cpu_copy_fire && !mem_cmd_read &&
        cpu_copy_offset >= 32'h00001000 && cpu_copy_offset < 32'h00005280 &&
        cpu_copy_offset[6:0] == 7'h7c && mem_cmd_wmask == 4'hf &&
        mem_cmd_wdata == {24'd0, descriptor_commit_index};
    assign dbg_cpu_copy_fire = mem_cmd_valid && cpu_copy_selected && mem_cmd_ready;
    assign dbg_cpu_copy_addr = cpu_copy_offset;
    assign dbg_cpu_copy_data = mem_cmd_wdata;
    assign dbg_cpu_copy_mask = mem_cmd_wmask;
    wire seq_csr_selected = mem_cmd_addr == 32'ha007ffe0 || mem_cmd_addr == 32'ha007ffe4;
    wire complete_selected = mem_cmd_addr == 32'ha007fff0 && !mem_cmd_read;

    wire        seq_csr_cmd_valid, seq_csr_cmd_ready, seq_csr_cmd_read;
    wire [31:0] seq_csr_cmd_addr, seq_csr_cmd_wdata;
    wire        seq_csr_rsp_valid, seq_csr_rsp_ready, seq_csr_rsp_err;
    wire [31:0] seq_csr_rsp_rdata;
    reg         complete_rsp_valid;
    reg [31:0]  complete_rsp_data;

    assign seq_csr_cmd_valid = mem_cmd_valid && seq_csr_selected;
    assign seq_csr_cmd_addr = mem_cmd_addr;
    assign seq_csr_cmd_read = mem_cmd_read;
    assign seq_csr_cmd_wdata = mem_cmd_wdata;
    assign mem_cmd_ready = seq_csr_selected ? seq_csr_cmd_ready :
                           complete_selected ? !complete_rsp_valid : cpu_copy_selected ? cpu_copy_ready : 1'b0;
    assign mem_rsp_valid = seq_csr_rsp_valid || complete_rsp_valid || host_sysbus_rsp_valid;
    assign mem_rsp_rdata = host_sysbus_rsp_valid ? host_sysbus_rsp_rdata :
                           complete_rsp_valid ? complete_rsp_data : seq_csr_rsp_rdata;
    assign mem_rsp_err = host_sysbus_rsp_valid ? host_sysbus_rsp_err :
                         complete_rsp_valid ? 1'b0 : seq_csr_rsp_err;
    assign seq_csr_rsp_ready = mem_rsp_ready && !complete_rsp_valid && !host_sysbus_rsp_valid;
    assign complete_write_pulse = mem_cmd_valid && mem_cmd_ready && complete_selected;
    assign complete_write_data = complete_rsp_data;
    assign complete_accepted = complete_rsp_valid && mem_rsp_ready;

    always @(posedge clk or negedge cpu_rst_n) begin
        if (!cpu_rst_n) begin
            complete_rsp_valid <= 1'b0;
            complete_rsp_data <= 32'd0;
        end else begin
            if (complete_rsp_valid && mem_rsp_ready) complete_rsp_valid <= 1'b0;
            if (complete_write_pulse) begin
                complete_rsp_valid <= 1'b1;
                complete_rsp_data <= mem_cmd_wdata;
            end
        end
    end

    e203_cpu_top u_e203_cpu_top (
        .pc_rtvec(32'h80000000),
        .dcsr_r(32'd0), .dpc_r(32'd0), .dscratch_r(32'd0),
        .dbg_mode(1'b0), .dbg_halt_r(1'b0), .dbg_step_r(1'b0),
        .dbg_ebreakm_r(1'b0), .dbg_stopcycle(1'b0), .dbg_irq_a(1'b0),
        .core_mhartid(1'b0), .ext_irq_a(seq_done || seq_error), .sft_irq_a(1'b0), .tmr_irq_a(1'b0),
        .tcm_sd(1'b0), .tcm_ds(1'b0),
        .ext2itcm_icb_cmd_valid(1'b0), .ext2itcm_icb_cmd_addr(16'd0),
        .ext2itcm_icb_cmd_read(1'b0), .ext2itcm_icb_cmd_wdata(32'd0),
        .ext2itcm_icb_cmd_wmask(4'd0), .ext2itcm_icb_rsp_ready(1'b0),
        .ext2dtcm_icb_cmd_valid(host_dtcm_cmd_valid), .ext2dtcm_icb_cmd_addr(host_dtcm_cmd_addr[15:0]),
        .ext2dtcm_icb_cmd_read(1'b0), .ext2dtcm_icb_cmd_wdata(host_dtcm_cmd_wdata),
        .ext2dtcm_icb_cmd_wmask(4'hf), .ext2dtcm_icb_rsp_ready(host_dtcm_rsp_ready),
        .ppi_icb_cmd_ready(1'b0), .ppi_icb_rsp_valid(1'b0),
        .ppi_icb_rsp_err(1'b0), .ppi_icb_rsp_rdata(32'd0),
        .clint_icb_cmd_ready(1'b0), .clint_icb_rsp_valid(1'b0),
        .clint_icb_rsp_err(1'b0), .clint_icb_rsp_rdata(32'd0),
        .plic_icb_cmd_ready(1'b0), .plic_icb_rsp_valid(1'b0),
        .plic_icb_rsp_err(1'b0), .plic_icb_rsp_rdata(32'd0),
        .fio_icb_cmd_ready(1'b0), .fio_icb_rsp_valid(1'b0),
        .fio_icb_rsp_err(1'b0), .fio_icb_rsp_rdata(32'd0),
        .mem_icb_cmd_ready(mem_cmd_ready), .mem_icb_rsp_valid(mem_rsp_valid),
        .mem_icb_rsp_err(mem_rsp_err), .mem_icb_rsp_rdata(mem_rsp_rdata),
        .test_mode(1'b0), .clk(clk), .rst_n(cpu_rst_n), .inspect_pc(inspect_pc),
        .mem_icb_cmd_valid(mem_cmd_valid), .mem_icb_cmd_read(mem_cmd_read),
        .mem_icb_cmd_addr(mem_cmd_addr), .mem_icb_cmd_wdata(mem_cmd_wdata),
        .mem_icb_cmd_wmask(mem_cmd_wmask), .mem_icb_rsp_ready(mem_rsp_ready),
        .nice_icb_cmd_valid(), .nice_icb_cmd_ready(), .nice_icb_cmd_addr(),
        .nice_icb_cmd_read(), .nice_icb_cmd_wdata(), .nice_icb_cmd_size(),
        .nice_icb_rsp_valid(), .nice_icb_rsp_ready(), .nice_icb_rsp_rdata(),
        .nice_icb_rsp_err(),
        .inspect_dbg_irq(), .inspect_mem_cmd_valid(), .inspect_mem_cmd_ready(),
        .inspect_mem_rsp_valid(), .inspect_mem_rsp_ready(), .inspect_core_clk(),
        .core_csr_clk(), .core_wfi(), .tm_stop(), .dbg_irq_r(), .cmt_dpc(),
        .cmt_dpc_ena(), .cmt_dcause(), .cmt_dcause_ena(), .wr_dcsr_ena(),
        .wr_dpc_ena(), .wr_dscratch_ena(), .wr_csr_nxt(),
        .ext2itcm_icb_cmd_ready(), .ext2itcm_icb_rsp_valid(),
        .ext2itcm_icb_rsp_err(), .ext2itcm_icb_rsp_rdata(),
        .ext2dtcm_icb_cmd_ready(host_dtcm_cmd_ready), .ext2dtcm_icb_rsp_valid(host_dtcm_rsp_valid),
        .ext2dtcm_icb_rsp_err(), .ext2dtcm_icb_rsp_rdata(),
        .ppi_icb_cmd_valid(), .ppi_icb_cmd_addr(), .ppi_icb_cmd_read(),
        .ppi_icb_cmd_wdata(), .ppi_icb_cmd_wmask(), .ppi_icb_rsp_ready(),
        .clint_icb_cmd_valid(), .clint_icb_cmd_addr(), .clint_icb_cmd_read(),
        .clint_icb_cmd_wdata(), .clint_icb_cmd_wmask(), .clint_icb_rsp_ready(),
        .plic_icb_cmd_valid(), .plic_icb_cmd_addr(), .plic_icb_cmd_read(),
        .plic_icb_cmd_wdata(), .plic_icb_cmd_wmask(), .plic_icb_rsp_ready(),
        .fio_icb_cmd_valid(), .fio_icb_cmd_addr(), .fio_icb_cmd_read(),
        .fio_icb_cmd_wdata(), .fio_icb_cmd_wmask(), .fio_icb_rsp_ready()
    );

    // Descriptor read channel through the existing seven-client SRAM arbiter.
    wire seq_rd_valid, seq_rd_ready, seq_rd_resp_valid;
    wire [31:0] seq_rd_addr;
    wire [255:0] seq_rd_resp_data;
    assign dbg_desc_rd_valid = seq_rd_valid;
    assign dbg_desc_rd_ready = seq_rd_ready;
    assign dbg_desc_rd_resp_valid = seq_rd_resp_valid;
    assign dbg_desc_rd_addr = seq_rd_addr;
    wire seq_wr_valid /* verilator public_flat_rd */;
    wire seq_wr_ready /* verilator public_flat_rd */;
    wire [31:0] seq_wr_addr /* verilator public_flat_rd */;
    wire [31:0] seq_wr_strb /* verilator public_flat_rd */;
    wire [255:0] seq_wr_data /* verilator public_flat_rd */;

    wire init_wr_ready;
    wire init_wr_valid = seq_busy ? seq_wr_valid : tb_init_valid;
    wire [31:0] init_wr_addr = seq_busy ? seq_wr_addr : tb_init_addr;
    wire [255:0] init_wr_data = seq_busy ? seq_wr_data : tb_init_data;
    wire [31:0] init_wr_strb = seq_busy ? seq_wr_strb : tb_init_strb;
    assign seq_wr_ready = seq_busy && init_wr_ready;
    assign tb_init_ready = !seq_busy && init_wr_ready;

    wire weight_start_valid, weight_start_ready, weight_dst_bank;
    wire [31:0] weight_src_base, weight_src_stride;
    wire [15:0] weight_block_count;
    wire [6:0] weight_dst_entry;
    wire [1:0] weight_priority;
    wire weight_abort, weight_busy, weight_done_valid, weight_error_valid;
    wire activation_start_valid, activation_start_ready, activation_dst_bank;
    wire [31:0] activation_src_base, activation_src_stride;
    wire [15:0] activation_block_count;
    wire [6:0] activation_dst_entry;
    wire [1:0] activation_priority;
    wire activation_abort, activation_busy, activation_done_valid, activation_error_valid;

    wire quant_req_valid, quant_req_ready, quant_req_last;
    wire [31:0] quant_req_src_addr, quant_req_dst_data_addr, quant_req_dst_scale_addr;
    wire [5:0] quant_req_valid_len;
    wire [7:0] quant_req_block_id, quant_done_block_id;
    wire [1:0] quant_rd_priority;
    wire quant_done_valid, quant_done_last, quant_error, quant_adapter_error;
    wire pack_start_valid, pack_start_ready, pack_dst_is_weight, pack_dst_bank;
    wire [15:0] pack_block_count;
    wire [6:0] pack_dst_entry;
    wire pack_abort, pack_done_valid, pack_error_valid, pack_fill_collision;

    wire mxe_valid_in, mxe_last_in, activation_reuse_buffer_bank, weight_reuse_buffer_bank;
    wire trace_ab_wr_valid, trace_ab_wr_bank, trace_wb_wr_valid, trace_wb_wr_bank;
    wire [6:0] activation_reuse_buffer_rd_base, weight_reuse_buffer_rd_base;
    wire [127:0] mxe_data_out;
    wire [1:0] mxe_valid_out;
    wire mxe_cmd_valid, mxe_cmd_ready, mxe_result_fmt;
    wire [5:0] mxe_tile_row_group;
    wire [5:0] mxe_tile_col_tile;
    wire [3:0] mxe_tile_row_valid, mxe_tile_col_valid;
    wire mxe_tile_last, softmax_group_cmd_valid, softmax_group_cmd_ready, softmax_dst_bank;
    wire [5:0] softmax_group_cmd_row_group;
    wire softmax_error, dbg_fx_result_valid, dbg_softmax_fill_valid, dbg_softmax_fill_last;
    wire [3:0] dbg_fx_result_error_mask;
    wire [6:0] dbg_softmax_fill_entry;
    assign dbg_p_fill_valid = dbg_softmax_fill_valid;
    assign dbg_p_fill_entry = dbg_softmax_fill_entry;
    wire dbg_mxe_acc65_valid;
    wire adapter_rd_error, adapter_wr_error, error_pending;

    wire n6_start_valid, n6_start_ready, n6_params_ready, n6_issue_ready;
    wire n6_busy, n6_done_valid, n6_error_valid, n6_dbg_acc_q88_valid;
    wire [31:0] n6_param_base, n6_x_base, n6_y_dst_base, n6_entry_dst_base;
    wire n6_entry_to_sram, n6_dst_bank, n6_wb_protocol_error;
    wire n6_dbg_stream_error, n6_dbg_ln_protocol_error;

    wire ffn1_start_valid, ffn1_start_ready, ffn1_g_sram_mode, ffn1_acc_direct_mode;
    wire [31:0] ffn1_bias_base, ffn1_spill_base, ffn1_g_sram_base;
    wire ffn1_busy, ffn1_done_valid, ffn1_error_valid, ffn1_issue_ready;
    wire [31:0] ffn1_dbg_output_count;
    wire [5:0] ffn1_row_group_base;
    wire ffn1_dst_bank, ffn1_fill_enable;
    wire [6:0] ffn1_dst_entry;
    wire [7:0] ffn1_entry_count;
    wire [6:0] ffn1_col_tile_count;
    wire [8:0] ffn1_sram_entry_base;
    wire [1:0] ffn1_dbg_chain_error;

    encoder_task_sequencer #(.DESCRIPTOR_RELEASE(1)) u_task_sequencer (.*);

    dma_parallel_top u_engine (
        .clk(clk), .rst_n(rst_n),
        .nice_req_valid(1'b0), .nice_req_inst(32'd0), .nice_req_rs1(32'd0), .nice_req_rs2(32'd0),
        .nice_rsp_ready(1'b0), .irq_enable(1'b0),
        .weight_start_valid(weight_start_valid), .weight_start_ready(weight_start_ready),
        .weight_src_base(weight_src_base), .weight_src_stride(weight_src_stride),
        .weight_block_count(weight_block_count), .weight_dst_bank(weight_dst_bank),
        .weight_dst_entry(weight_dst_entry), .weight_priority(weight_priority),
        .weight_abort(weight_abort), .weight_busy(weight_busy),
        .weight_done_valid(weight_done_valid), .weight_error_valid(weight_error_valid),
        .weight_error_code(), .weight_error_addr(),
        .activation_start_valid(activation_start_valid), .activation_start_ready(activation_start_ready),
        .activation_src_base(activation_src_base), .activation_src_stride(activation_src_stride),
        .activation_block_count(activation_block_count), .activation_dst_bank(activation_dst_bank),
        .activation_dst_entry(activation_dst_entry), .activation_priority(activation_priority),
        .activation_abort(activation_abort), .activation_busy(activation_busy),
        .activation_done_valid(activation_done_valid), .activation_error_valid(activation_error_valid),
        .activation_error_code(), .activation_error_addr(),
        .quant_req_valid(quant_req_valid), .quant_req_ready(quant_req_ready),
        .quant_req_src_addr(quant_req_src_addr), .quant_req_dst_data_addr(quant_req_dst_data_addr),
        .quant_req_dst_scale_addr(quant_req_dst_scale_addr), .quant_req_valid_len(quant_req_valid_len),
        .quant_req_block_id(quant_req_block_id), .quant_req_last(quant_req_last),
        .quant_rd_priority(quant_rd_priority), .quant_busy(), .quant_done_valid(quant_done_valid),
        .quant_done_block_id(quant_done_block_id), .quant_done_last(quant_done_last),
        .quant_error(quant_error), .quant_error_code(), .quant_outstanding(),
        .quant_adapter_error(quant_adapter_error),
        .pack_start_valid(pack_start_valid), .pack_start_ready(pack_start_ready),
        .pack_block_count(pack_block_count), .pack_dst_is_weight(pack_dst_is_weight),
        .pack_dst_bank(pack_dst_bank), .pack_dst_entry(pack_dst_entry), .pack_abort(pack_abort),
        .pack_busy(), .pack_done_valid(pack_done_valid), .pack_error_valid(pack_error_valid),
        .pack_error_code(), .pack_fill_collision(pack_fill_collision),
        .mxe_valid_in(mxe_valid_in), .mxe_last_in(mxe_last_in),
        .activation_reuse_buffer_bank(activation_reuse_buffer_bank),
        .activation_reuse_buffer_rd_base(activation_reuse_buffer_rd_base),
        .weight_reuse_buffer_bank(weight_reuse_buffer_bank),
        .weight_reuse_buffer_rd_base(weight_reuse_buffer_rd_base),
        .mxe_data_out(mxe_data_out), .mxe_valid_out(mxe_valid_out),
        .mxe_cmd_valid(mxe_cmd_valid), .mxe_cmd_ready(mxe_cmd_ready),
        .mxe_result_fmt(mxe_result_fmt), .mxe_tile_row_group(mxe_tile_row_group),
        .mxe_tile_col_tile({1'b0,mxe_tile_col_tile}), .mxe_tile_row_valid(mxe_tile_row_valid),
        .mxe_tile_col_valid(mxe_tile_col_valid), .mxe_tile_last(mxe_tile_last),
        .softmax_group_cmd_valid(softmax_group_cmd_valid),
        .softmax_group_cmd_ready(softmax_group_cmd_ready),
        .softmax_group_cmd_row_group(softmax_group_cmd_row_group),
        .softmax_dst_bank(softmax_dst_bank), .softmax_busy(), .softmax_error(softmax_error),
        .dbg_softmax_error_flags(), .dbg_softmax_pipeline_events(), .softmax_credit_available(),
        .softmax_exp_fifo_occupancy(), .dbg_mxe_acc65_sum(), .dbg_mxe_acc65_is_nan(),
        .dbg_mxe_acc65_is_overflow(), .dbg_mxe_acc65_valid(dbg_mxe_acc65_valid),
        .dbg_fx_result_valid(dbg_fx_result_valid), .dbg_fx_result_data(),
        .dbg_fx_result_row_group(), .dbg_fx_result_col_tile(), .dbg_fx_result_row_valid(),
        .dbg_fx_result_col_valid(), .dbg_fx_result_error_mask(dbg_fx_result_error_mask),
        .dbg_softmax_fill_valid(dbg_softmax_fill_valid), .dbg_softmax_fill_bank(),
        .dbg_softmax_fill_entry(dbg_softmax_fill_entry), .dbg_softmax_fill_data(dbg_softmax_fill_data),
        .dbg_softmax_fill_scale(dbg_softmax_fill_scale), .dbg_softmax_fill_last(dbg_softmax_fill_last),
        .gen_rd_valid(), .gen_rd_ready(1'b0), .gen_rd_data(), .gen_rd_keep(), .gen_rd_last(),
        .gen_wr_valid(1'b0), .gen_wr_ready(), .gen_wr_data(256'd0), .gen_wr_strb(32'd0),
        .gen_wr_last(1'b0), .init_wr_valid(init_wr_valid), .init_wr_ready(init_wr_ready),
        .init_wr_addr(init_wr_addr), .init_wr_data(init_wr_data), .init_wr_strb(init_wr_strb),
        .host_sysbus_cmd_valid(host_sysbus_cmd_valid), .host_sysbus_cmd_ready(host_sysbus_cmd_ready),
        .host_sysbus_cmd_read(mem_cmd_read), .host_sysbus_cmd_addr(cpu_copy_offset),
        .host_sysbus_cmd_wdata(mem_cmd_wdata), .host_sysbus_cmd_wmask(mem_cmd_wmask),
        .host_sysbus_rsp_valid(host_sysbus_rsp_valid), .host_sysbus_rsp_ready(host_sysbus_rsp_ready),
        .host_sysbus_rsp_rdata(host_sysbus_rsp_rdata), .host_sysbus_rsp_err(host_sysbus_rsp_err),
        .seq_rd_valid(seq_rd_valid), .seq_rd_ready(seq_rd_ready), .seq_rd_addr(seq_rd_addr),
        .seq_rd_resp_valid(seq_rd_resp_valid), .seq_rd_resp_data(seq_rd_resp_data),
        .adapter_rd_error(adapter_rd_error), .adapter_wr_error(adapter_wr_error),
        .dbg_mem_rd_valid(), .dbg_mem_rd_ready(), .dbg_mem_rd_addr(),
        .dbg_mem_wr_valid(dbg_sram_wr_valid), .dbg_mem_wr_ready(dbg_sram_wr_ready),
        .dbg_mem_wr_addr(dbg_sram_wr_addr), .dbg_mem_wr_strb(dbg_sram_wr_strb),
        .dbg_mem_wr_data(dbg_sram_wr_data), .dbg_quant_data_valid(),
        .dbg_quant_data_ready(), .dbg_quant_data_addr(), .dbg_quant_data(),
        .dbg_quant_scale_valid(), .dbg_quant_scale_ready(), .dbg_quant_scale_addr(),
        .dbg_quant_scale(), .nice_req_ready(), .nice_rsp_valid(), .nice_rsp_rdat(),
        .nice_rsp_err(), .nice_active(), .nice_mem_holdup(), .dma_busy(),
        .done_pending(), .error_pending(error_pending), .abort_pending(), .irq(),
        .n6_start_valid(n6_start_valid), .n6_start_ready(n6_start_ready),
        .n6_param_base(n6_param_base), .n6_x_base(n6_x_base),
        .n6_params_ready(n6_params_ready), .n6_issue_ready(n6_issue_ready),
        .n6_busy(n6_busy), .n6_done_valid(n6_done_valid), .n6_error_valid(n6_error_valid),
        .n6_dbg_acc_q88_valid(n6_dbg_acc_q88_valid), .n6_dbg_acc_q88_data(),
        .n6_dbg_acc_q88_row_group(), .n6_dbg_acc_q88_col_tile(), .n6_dbg_acc_q88_error(),
        .n6_dbg_residual_valid(), .n6_dbg_residual_data(), .n6_dbg_residual_tag(),
        .n6_dbg_residual_error(), .n6_dbg_y_valid(n6_dbg_y_valid),
        .n6_dbg_y_data(n6_dbg_y_data), .n6_dbg_y_row_group(n6_dbg_y_row_group),
        .n6_dbg_y_pair_index(n6_dbg_y_pair_index), .n6_dbg_y_row_valid(n6_dbg_y_row_valid),
        .n6_dbg_y_last(n6_dbg_y_last), .n6_dbg_y_error(n6_dbg_y_error),
        .n6_dbg_fill_valid(n6_dbg_fill_valid), .n6_dbg_fill_bank(n6_dbg_fill_bank),
        .n6_dbg_fill_entry(n6_dbg_fill_entry), .n6_dbg_fill_data(n6_dbg_fill_data),
        .n6_dbg_fill_scale(n6_dbg_fill_scale), .n6_dbg_fill_last(n6_dbg_fill_last),
        .n6_dbg_acc_received(n6_dbg_acc_received), .n6_dbg_x_lines(),
        .n6_dbg_residual_beats(n6_dbg_residual_beats), .n6_dbg_tile_drops(n6_dbg_tile_drops),
        .n6_dbg_max_credit_used(), .n6_dbg_credit_used(),
        .n6_y_dst_base(n6_y_dst_base), .n6_entry_dst_base(n6_entry_dst_base),
        .n6_entry_to_sram(n6_entry_to_sram), .n6_dst_bank(n6_dst_bank),
        .n6_wb_done_valid(), .n6_wb_protocol_error(n6_wb_protocol_error),
        .n6_dbg_stream_error(n6_dbg_stream_error),
        .n6_dbg_ln_protocol_error(n6_dbg_ln_protocol_error),
        .n6_wb_y_writes(n6_wb_y_writes), .n6_wb_entry_writes(n6_wb_entry_writes),
        .ffn1_start_valid(ffn1_start_valid), .ffn1_start_ready(ffn1_start_ready),
        .ffn1_bias_base(ffn1_bias_base), .ffn1_spill_base(ffn1_spill_base),
        .ffn1_g_sram_mode(ffn1_g_sram_mode), .ffn1_acc_direct_mode(ffn1_acc_direct_mode),
        .ffn1_g_sram_base(ffn1_g_sram_base),
        .ffn1_busy(ffn1_busy), .ffn1_done_valid(ffn1_done_valid),
        .ffn1_error_valid(ffn1_error_valid), .ffn1_dbg_valid(), .ffn1_dbg_fp32(),
        .ffn1_dbg_error(), .ffn1_dbg_tag(), .ffn1_dbg_last(),
        .ffn1_dbg_tile_drops(ffn1_dbg_tile_drops), .ffn1_dbg_output_count(ffn1_dbg_output_count),
        .ffn1_row_group_base(ffn1_row_group_base), .ffn1_dst_bank(ffn1_dst_bank),
        .ffn1_dst_entry(ffn1_dst_entry), .ffn1_entry_count(ffn1_entry_count),
        .ffn1_col_tile_count(ffn1_col_tile_count), .ffn1_sram_entry_base(ffn1_sram_entry_base),
        .ffn1_fill_enable(ffn1_fill_enable), .ffn1_issue_ready(ffn1_issue_ready),
        .ffn1_dbg_fill_valid(), .ffn1_dbg_fill_bank(), .ffn1_dbg_fill_entry(),
        .ffn1_dbg_fill_data(), .ffn1_dbg_fill_scale(), .ffn1_dbg_fill_last(),
        .ffn1_dbg_gelu_valid(), .ffn1_dbg_gelu_accept(), .ffn1_dbg_gelu_data(),
        .ffn1_dbg_gelu_row_group(), .ffn1_dbg_gelu_pair_index(),
        .ffn1_dbg_chain_error(ffn1_dbg_chain_error), .dbg_ab_wr_valid(trace_ab_wr_valid),
        .dbg_ab_wr_bank(trace_ab_wr_bank), .dbg_wb_wr_valid(trace_wb_wr_valid),
        .dbg_wb_wr_bank(trace_wb_wr_bank)
    );
endmodule
