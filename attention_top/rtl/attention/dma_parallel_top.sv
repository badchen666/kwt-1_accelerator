// Parallel attention subsystem with direct quantizer-to-reuse-buffer packing.
// X/Wq/Wk/Wv remain ordinary offline-MXFP8 SRAM operands; only
// scheduler-submitted Q/K/V/P requests reach the internal quantizer.
module dma_parallel_top (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         nice_req_valid,
    output wire         nice_req_ready,
    input  wire [31:0]  nice_req_inst,
    input  wire [31:0]  nice_req_rs1,
    input  wire [31:0]  nice_req_rs2,
    output wire         nice_rsp_valid,
    input  wire         nice_rsp_ready,
    output wire [31:0]  nice_rsp_rdat,
    output wire         nice_rsp_err,
    output wire         nice_active,
    output wire         nice_mem_holdup,
    output wire         dma_busy,
    output wire         done_pending,
    output wire         error_pending,
    output wire         abort_pending,
    input  wire         irq_enable,
    output wire         irq,

    input  wire         weight_start_valid,
    output wire         weight_start_ready,
    input  wire [31:0]  weight_src_base,
    input  wire [31:0]  weight_src_stride,
    input  wire [15:0]  weight_block_count,
    input  wire         weight_dst_bank,
    input  wire [6:0]   weight_dst_entry,
    input  wire [1:0]   weight_priority,
    input  wire         weight_abort,
    output wire         weight_busy,
    output wire         weight_done_valid,
    output wire         weight_error_valid,
    output wire [7:0]   weight_error_code,
    output wire [31:0]  weight_error_addr,

    input  wire         activation_start_valid,
    output wire         activation_start_ready,
    input  wire [31:0]  activation_src_base,
    input  wire [31:0]  activation_src_stride,
    input  wire [15:0]  activation_block_count,
    input  wire         activation_dst_bank,
    input  wire [6:0]   activation_dst_entry,
    input  wire [1:0]   activation_priority,
    input  wire         activation_abort,
    output wire         activation_busy,
    output wire         activation_done_valid,
    output wire         activation_error_valid,
    output wire [7:0]   activation_error_code,
    output wire [31:0]  activation_error_addr,

    input  wire         quant_req_valid,
    output wire         quant_req_ready,
    input  wire [31:0]  quant_req_src_addr,
    input  wire [31:0]  quant_req_dst_data_addr,
    input  wire [31:0]  quant_req_dst_scale_addr,
    input  wire [5:0]   quant_req_valid_len,
    input  wire [7:0]   quant_req_block_id,
    input  wire         quant_req_last,
    input  wire [1:0]   quant_rd_priority,
    output wire         quant_busy,
    output wire         quant_done_valid,
    output wire [7:0]   quant_done_block_id,
    output wire         quant_done_last,
    output wire         quant_error,
    output wire [3:0]   quant_error_code,
    output wire [1:0]   quant_outstanding,
    output wire         quant_adapter_error,

    input  wire         pack_start_valid,
    output wire         pack_start_ready,
    input  wire [15:0]  pack_block_count,
    input  wire         pack_dst_is_weight,
    input  wire         pack_dst_bank,
    input  wire [6:0]   pack_dst_entry,
    input  wire         pack_abort,
    output wire         pack_busy,
    output wire         pack_done_valid,
    output wire         pack_error_valid,
    output wire [7:0]   pack_error_code,
    output wire         pack_fill_collision,

    input  wire         mxe_valid_in,
    input  wire         mxe_last_in,
    input  wire         activation_reuse_buffer_bank,
    input  wire [6:0]   activation_reuse_buffer_rd_base,
    input  wire         weight_reuse_buffer_bank,
    input  wire [6:0]   weight_reuse_buffer_rd_base,
    output wire [127:0] mxe_data_out,
    output wire [1:0]   mxe_valid_out,
    input  wire         mxe_cmd_valid,
    output wire         mxe_cmd_ready,
    input  wire         mxe_result_fmt,
    input  wire [5:0]   mxe_tile_row_group,
    input  wire [6:0]   mxe_tile_col_tile,
    input  wire [3:0]   mxe_tile_row_valid,
    input  wire [3:0]   mxe_tile_col_valid,
    input  wire         mxe_tile_last,
    input  wire         softmax_group_cmd_valid,
    output wire         softmax_group_cmd_ready,
    input  wire [5:0]   softmax_group_cmd_row_group,
    input  wire         softmax_dst_bank,
    output wire         softmax_busy,
    output wire         softmax_error,
    output wire [15:0]  dbg_softmax_error_flags,
    output wire [15:0]  dbg_softmax_pipeline_events,
    output wire [7:0]   softmax_credit_available,
    output wire [8:0]   softmax_exp_fifo_occupancy,
    output wire [4*65-1:0] dbg_mxe_acc65_sum,
    output wire [3:0]   dbg_mxe_acc65_is_nan,
    output wire [3:0]   dbg_mxe_acc65_is_overflow,
    output wire         dbg_mxe_acc65_valid,
    output wire         dbg_fx_result_valid,
    output wire [63:0]  dbg_fx_result_data,
    output wire [5:0]   dbg_fx_result_row_group,
    output wire [5:0]   dbg_fx_result_col_tile,
    output wire [3:0]   dbg_fx_result_row_valid,
    output wire [3:0]   dbg_fx_result_col_valid,
    output wire [3:0]   dbg_fx_result_error_mask,
    output wire         dbg_softmax_fill_valid,
    output wire         dbg_softmax_fill_bank,
    output wire [6:0]   dbg_softmax_fill_entry,
    output wire [511:0] dbg_softmax_fill_data,
    output wire [15:0]  dbg_softmax_fill_scale,
    output wire         dbg_softmax_fill_last,

    output wire         gen_rd_valid,
    input  wire         gen_rd_ready,
    output wire [255:0] gen_rd_data,
    output wire [31:0]  gen_rd_keep,
    output wire         gen_rd_last,
    input  wire         gen_wr_valid,
    output wire         gen_wr_ready,
    input  wire [255:0] gen_wr_data,
    input  wire [31:0]  gen_wr_strb,
    input  wire         gen_wr_last,

    input  wire         init_wr_valid,
    output wire         init_wr_ready,
    input  wire [31:0]  init_wr_addr,
    input  wire [255:0] init_wr_data,
    input  wire [31:0]  init_wr_strb,
    input  wire         host_sysbus_cmd_valid,
    output wire         host_sysbus_cmd_ready,
    input  wire         host_sysbus_cmd_read,
    input  wire [31:0]  host_sysbus_cmd_addr,
    input  wire [31:0]  host_sysbus_cmd_wdata,
    input  wire [3:0]   host_sysbus_cmd_wmask,
    output wire         host_sysbus_rsp_valid,
    input  wire         host_sysbus_rsp_ready,
    output wire [31:0]  host_sysbus_rsp_rdata,
    output wire         host_sysbus_rsp_err,
`ifdef ENCODER_N6
    input  wire         seq_rd_valid,
    output wire         seq_rd_ready,
    input  wire [31:0]  seq_rd_addr,
    output wire         seq_rd_resp_valid,
    output wire [255:0] seq_rd_resp_data,
`endif
    output wire         adapter_rd_error,
    output wire         adapter_wr_error,

    output wire         dbg_mem_rd_valid,
    output wire         dbg_mem_rd_ready,
    output wire [31:0]  dbg_mem_rd_addr,
    output wire         dbg_mem_wr_valid,
    output wire         dbg_mem_wr_ready,
    output wire [31:0]  dbg_mem_wr_addr,
    output wire [31:0]  dbg_mem_wr_strb,
    output wire [255:0] dbg_mem_wr_data,
    output wire         dbg_quant_data_valid,
    output wire         dbg_quant_data_ready,
    output wire [31:0]  dbg_quant_data_addr,
    output wire [255:0] dbg_quant_data,
    output wire         dbg_quant_scale_valid,
    output wire         dbg_quant_scale_ready,
    output wire [31:0]  dbg_quant_scale_addr,
    output wire [7:0]   dbg_quant_scale
`ifdef ENCODER_E1
    ,
    input  wire         e1_start_valid,
    output wire         e1_start_ready,
    input  wire [31:0]  e1_bias_base,
    input  wire [31:0]  e1_residual_base,
    input  wire [31:0]  e1_dst_base,
    input  wire         e1_residual_fx16,
    output wire         e1_busy,
    output wire         e1_done_valid,
    output wire         e1_error_valid,
    output wire         e1_dbg_valid,
    output wire [255:0] e1_dbg_bias_sum,
    output wire [255:0] e1_dbg_fp32,
    output wire [127:0] e1_dbg_fx16,
    output wire [15:0]  e1_dbg_error,
    output wire [31:0]  e1_dbg_tag,
    output wire         e1_dbg_last,
    output wire [31:0]  e1_dbg_tile_drops,
    output wire [31:0]  e1_dbg_output_count
`endif
`ifdef ENCODER_N6
    ,
    input  wire         n6_start_valid,
    output wire         n6_start_ready,
    input  wire [31:0]  n6_param_base,
    input  wire [31:0]  n6_x_base,
    output wire         n6_params_ready,
    output wire         n6_issue_ready,
    output wire         n6_busy,
    output wire         n6_done_valid,
    output wire         n6_error_valid,
    output wire         n6_dbg_acc_q88_valid,
    output wire [63:0]  n6_dbg_acc_q88_data,
    output wire [5:0]   n6_dbg_acc_q88_row_group,
    output wire [5:0]   n6_dbg_acc_q88_col_tile,
    output wire [7:0]   n6_dbg_acc_q88_error,
    output wire         n6_dbg_residual_valid,
    output wire [63:0]  n6_dbg_residual_data,
    output wire [10:0]  n6_dbg_residual_tag,
    output wire [3:0]   n6_dbg_residual_error,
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
    output wire [31:0]  n6_dbg_acc_received,
    output wire [31:0]  n6_dbg_x_lines,
    output wire [31:0]  n6_dbg_residual_beats,
    output wire [31:0]  n6_dbg_tile_drops,
    output wire [5:0]   n6_dbg_max_credit_used,
    output wire [5:0]   n6_dbg_credit_used
`endif
`ifdef ENCODER_FULL
    ,
    input  wire [31:0]  n6_y_dst_base,
    input  wire [31:0]  n6_entry_dst_base,
    input  wire         n6_entry_to_sram,
    input  wire         n6_dst_bank,
    output wire         n6_wb_done_valid,
    output wire         n6_wb_protocol_error,
    output wire         n6_dbg_stream_error,
    output wire         n6_dbg_ln_protocol_error,
    output wire [31:0]  n6_wb_y_writes,
    output wire [31:0]  n6_wb_entry_writes,
    input  wire         ffn1_start_valid,
    output wire         ffn1_start_ready,
    input  wire [31:0]  ffn1_bias_base,
`ifdef ENCODER_GELU_RTL
    input  wire [31:0]  ffn1_spill_base,
    input  wire         ffn1_g_sram_mode,
    input  wire         ffn1_acc_direct_mode,
    input  wire [31:0]  ffn1_g_sram_base,
`endif
    output wire         ffn1_busy,
    output wire         ffn1_done_valid,
    output wire         ffn1_error_valid,
    output wire         ffn1_dbg_valid,
    output wire [255:0] ffn1_dbg_fp32,
    output wire [15:0]  ffn1_dbg_error,
    output wire [31:0]  ffn1_dbg_tag,
    output wire         ffn1_dbg_last,
    output wire [31:0]  ffn1_dbg_tile_drops,
    output wire [31:0]  ffn1_dbg_output_count,
`ifdef ENCODER_GELU_RTL
    input  wire [5:0]   ffn1_row_group_base,
    input  wire         ffn1_dst_bank,
    input  wire [6:0]   ffn1_dst_entry,
    input  wire [7:0]   ffn1_entry_count,
    input  wire [6:0]   ffn1_col_tile_count,
    input  wire [8:0]   ffn1_sram_entry_base,
    // Low chunks may stream into the inactive AB bank.  High in-place groups
    // hold Entry writes until all AB0 source reads have retired.
    input  wire         ffn1_fill_enable,
    output wire         ffn1_issue_ready,
    output wire         ffn1_dbg_fill_valid,
    output wire         ffn1_dbg_fill_bank,
    output wire [6:0]   ffn1_dbg_fill_entry,
    output wire [511:0] ffn1_dbg_fill_data,
    output wire [15:0]  ffn1_dbg_fill_scale,
    output wire         ffn1_dbg_fill_last,
    output wire         ffn1_dbg_gelu_valid,
    output wire         ffn1_dbg_gelu_accept,
    output wire [63:0]  ffn1_dbg_gelu_data,
    output wire [5:0]   ffn1_dbg_gelu_row_group,
    output wire [6:0]   ffn1_dbg_gelu_pair_index,
    output wire [1:0]   ffn1_dbg_chain_error,
`endif
    output wire         dbg_ab_wr_valid,
    output wire         dbg_ab_wr_bank,
    output wire         dbg_wb_wr_valid,
    output wire         dbg_wb_wr_bank
`endif
);
    wire dma_cmd_valid, dma_cmd_ready, dma_cmd_abort;
    wire [31:0] dma_cmd_desc_addr;
    wire [1:0] dma_cmd_priority;
    wire dma_done_valid, dma_done_chain, dma_error_valid;
    wire [15:0] dma_done_desc_id, dma_error_desc_id, dma_completed_desc_id;
    wire [7:0] dma_error_code;
    wire [31:0] dma_error_addr;

    wire weight_req_valid, weight_req_ready, weight_req_last, weight_req_credit;
    wire [31:0] weight_req_addr;
    wire [1:0] weight_req_priority;
    wire weight_adapter_fill_valid, weight_adapter_fill_bank, weight_adapter_fill_last;
    wire [6:0] weight_adapter_fill_entry;
    wire [511:0] weight_adapter_fill_data;
    wire [15:0] weight_adapter_fill_scale;
    wire activation_req_valid, activation_req_ready;
    wire activation_req_last, activation_req_credit;
    wire [31:0] activation_req_addr;
    wire [1:0] activation_req_priority;
    wire activation_adapter_fill_valid, activation_adapter_fill_bank, activation_adapter_fill_last;
    wire [6:0] activation_adapter_fill_entry;
    wire [511:0] activation_adapter_fill_data;
    wire [15:0] activation_adapter_fill_scale;

    wire q_block_rd_valid, q_block_rd_ready, q_block_rd_buffer;
    wire [31:0] q_block_rd_addr;
    wire q_resp_valid, q_resp_ready, q_resp_buffer, q_resp_last;
    wire [255:0] q_resp_data;
    wire quant_mem_valid, quant_mem_ready, quant_mem_last, quant_mem_buffer;
    wire [31:0] quant_mem_addr;
    wire [7:0] quant_mem_tag;
    wire [1:0] quant_mem_priority;
    wire quant_mem_credit;
    wire data_wr_valid, data_wr_ready, scale_wr_valid, scale_wr_ready;
    wire [31:0] data_wr_addr, scale_wr_addr;
    wire [255:0] data_wr_data;
    wire [7:0] scale_wr_data;

    wire pack_fill_valid, pack_fill_is_weight, pack_fill_bank, pack_fill_last;
    wire [6:0] pack_fill_entry;
    wire [511:0] pack_fill_data;
    wire [15:0] pack_fill_scale;
    wire weight_fill_valid = weight_adapter_fill_valid |
                             (pack_fill_valid && pack_fill_is_weight);
    wire weight_fill_bank = pack_fill_valid && pack_fill_is_weight ?
                            pack_fill_bank : weight_adapter_fill_bank;
    wire [6:0] weight_fill_entry = pack_fill_valid && pack_fill_is_weight ?
                                   pack_fill_entry : weight_adapter_fill_entry;
    wire [511:0] weight_fill_data = pack_fill_valid && pack_fill_is_weight ?
                                     pack_fill_data : weight_adapter_fill_data;
    wire [15:0] weight_fill_scale = pack_fill_valid && pack_fill_is_weight ?
                                    pack_fill_scale : weight_adapter_fill_scale;

    wire activation_fill_valid, activation_fill_bank, activation_fill_last;
    wire [6:0] activation_fill_entry /* verilator public_flat_rd */;
    wire [511:0] activation_fill_data /* verilator public_flat_rd */;
    wire [15:0] activation_fill_scale /* verilator public_flat_rd */;
`ifdef ENCODER_FULL
    assign dbg_ab_wr_valid = activation_fill_valid;
    assign dbg_ab_wr_bank = activation_fill_bank;
    assign dbg_wb_wr_valid = weight_fill_valid;
    assign dbg_wb_wr_bank = weight_fill_bank;
`endif
    wire activation_dma_ready, activation_pack_ready;
    wire softmax_fill_valid, softmax_fill_ready, softmax_fill_bank, softmax_fill_last;
    wire [6:0] softmax_fill_entry;
    wire [511:0] softmax_fill_data;
    wire [15:0] softmax_fill_scale;
    wire activation_active_bank_error;
    wire ordinary_activation_pack = pack_fill_valid && !pack_fill_is_weight;
    wire base_pack_fill_collision =
        (pack_fill_valid && pack_fill_is_weight && weight_adapter_fill_valid) ||
        (ordinary_activation_pack && !activation_pack_ready) ||
        (activation_adapter_fill_valid && !activation_dma_ready);
`ifdef ENCODER_N6
    wire n6_ln_mode,n6_ln_wr_valid,n6_ln_wr_ready,n6_ln_rd_valid,n6_ln_rd_ready;
    wire n6_ln_rd_data_valid,n6_ln_protocol_error;
    wire [6:0] n6_ln_wr_addr,n6_ln_rd_addr;
    wire [63:0] n6_ln_wr_data,n6_ln_rd_data;
    wire n6_group_valid,n6_group_ready,n6_ln_x_valid,n6_ln_x_ready;
    wire [5:0] n6_group_row_group; wire [1:0] n6_group_row_valid;
    wire [1:0] n6_group_slot; wire [63:0] n6_ln_x_data;
    wire [1023:0] n6_gamma_flat,n6_beta_flat;
    wire n6_fill_valid,n6_fill_ready,n6_fill_bank,n6_fill_last;
    wire [6:0] n6_fill_entry; wire [511:0] n6_fill_data; wire [15:0] n6_fill_scale;
    wire n6_result_done;
    wire n6_ln_protocol_error_core,n6_ln_busy;
    wire n6_rd_valid,n6_rd_ready,n6_rd_last,n6_rd_credit,n6_rd_resp_valid;
    wire n6_unused_wr_ready;
    wire [31:0] n6_rd_addr; wire [7:0] n6_rd_tag; wire [1:0] n6_rd_priority;
`ifdef ENCODER_FULL
    wire n6_stream_rd_valid,n6_stream_rd_ready,n6_stream_rd_last,n6_stream_rd_resp_valid;
    wire [31:0] n6_stream_rd_addr; wire [7:0] n6_stream_rd_tag;
    wire [1:0] n6_stream_rd_priority;
    wire ffn1_rd_valid,ffn1_rd_ready,ffn1_rd_last,ffn1_rd_resp_valid;
    wire [31:0] ffn1_rd_addr; wire [7:0] ffn1_rd_tag; wire [1:0] ffn1_rd_priority;
    wire n6_ln_y_ready,n6_wb_entry_ready,n6_wb_wr_valid,n6_wb_wr_ready,n6_wb_wr_last;
    wire [31:0] n6_wb_wr_addr,n6_wb_wr_strb; wire [255:0] n6_wb_wr_data;
    wire [1:0] n6_wb_wr_priority;
    wire ffn1_activation_fill_valid;
    wire aux1_wr_valid,aux1_wr_ready,aux1_wr_last;
    wire [31:0] aux1_wr_addr,aux1_wr_strb;
    wire [255:0] aux1_wr_data;
    wire [1:0] aux1_wr_priority;
`ifdef ENCODER_GELU_RTL
    wire ffn1_wr_valid,ffn1_wr_ready,ffn1_wr_last;
    wire [31:0] ffn1_wr_addr,ffn1_wr_strb;
    wire [255:0] ffn1_wr_data;
    wire [1:0] ffn1_wr_priority;
    assign aux1_wr_valid=ffn1_busy?ffn1_wr_valid:n6_wb_wr_valid;
    assign aux1_wr_addr=ffn1_busy?ffn1_wr_addr:n6_wb_wr_addr;
    assign aux1_wr_data=ffn1_busy?ffn1_wr_data:n6_wb_wr_data;
    assign aux1_wr_strb=ffn1_busy?ffn1_wr_strb:n6_wb_wr_strb;
    assign aux1_wr_last=ffn1_busy?ffn1_wr_last:n6_wb_wr_last;
    assign aux1_wr_priority=ffn1_busy?ffn1_wr_priority:n6_wb_wr_priority;
    assign ffn1_wr_ready=aux1_wr_ready&&ffn1_busy;
    assign n6_wb_wr_ready=aux1_wr_ready&&!ffn1_busy;
    wire ffn1_fill_valid,ffn1_fill_ready,ffn1_fill_bank,ffn1_fill_last;
    wire [6:0] ffn1_fill_entry;
    wire [511:0] ffn1_fill_data;
    wire [15:0] ffn1_fill_scale;
    assign ffn1_activation_fill_valid=ffn1_fill_valid&&ffn1_fill_enable;
    assign ffn1_fill_ready=activation_pack_ready&&ffn1_fill_enable;
    assign ffn1_dbg_fill_valid=ffn1_fill_valid&&ffn1_fill_ready;
    assign ffn1_dbg_fill_bank=ffn1_fill_bank;
    assign ffn1_dbg_fill_entry=ffn1_fill_entry;
    assign ffn1_dbg_fill_data=ffn1_fill_data;
    assign ffn1_dbg_fill_scale=ffn1_fill_scale;
    assign ffn1_dbg_fill_last=ffn1_fill_last;
`else
    assign ffn1_activation_fill_valid=1'b0;
    assign aux1_wr_valid=n6_wb_wr_valid;
    assign aux1_wr_addr=n6_wb_wr_addr;
    assign aux1_wr_data=n6_wb_wr_data;
    assign aux1_wr_strb=n6_wb_wr_strb;
    assign aux1_wr_last=n6_wb_wr_last;
    assign aux1_wr_priority=n6_wb_wr_priority;
    assign n6_wb_wr_ready=aux1_wr_ready;
`endif
    assign n6_rd_valid=n6_stream_rd_valid|ffn1_rd_valid;
    assign n6_rd_addr=ffn1_busy?ffn1_rd_addr:n6_stream_rd_addr;
    assign n6_rd_tag=ffn1_busy?ffn1_rd_tag:n6_stream_rd_tag;
    assign n6_rd_last=ffn1_busy?ffn1_rd_last:n6_stream_rd_last;
    assign n6_rd_priority=ffn1_busy?ffn1_rd_priority:n6_stream_rd_priority;
    assign n6_rd_credit=1'b1;
    assign n6_stream_rd_ready=n6_rd_ready;
    assign ffn1_rd_ready=n6_rd_ready;
    assign n6_stream_rd_resp_valid=n6_rd_resp_valid&&!ffn1_busy;
    assign ffn1_rd_resp_valid=n6_rd_resp_valid&&ffn1_busy;
    assign n6_fill_ready=n6_entry_to_sram?n6_wb_entry_ready:
        (activation_pack_ready&&!ordinary_activation_pack&&!ffn1_activation_fill_valid);
    assign n6_result_done=n6_entry_to_sram?n6_wb_done_valid:
        (n6_fill_valid&&n6_fill_ready&&n6_fill_last&&(n6_fill_entry==7'd99));
    assign pack_fill_collision=base_pack_fill_collision||(!n6_entry_to_sram&&
        ((n6_fill_valid&&(ordinary_activation_pack||ffn1_activation_fill_valid))||
         (n6_fill_valid&&!n6_fill_ready)))||
        (ffn1_activation_fill_valid&&(ordinary_activation_pack||!ffn1_fill_ready));
`else
    assign n6_fill_ready = activation_pack_ready && !ordinary_activation_pack;
    assign n6_result_done = n6_fill_valid && n6_fill_ready && n6_fill_last && (n6_fill_entry == 7'd99);
    assign pack_fill_collision = base_pack_fill_collision ||
        (n6_fill_valid && ordinary_activation_pack) || (n6_fill_valid && !n6_fill_ready);
`endif
    assign n6_dbg_fill_valid = n6_fill_valid && n6_fill_ready;
    assign n6_dbg_fill_bank = n6_fill_bank;
    assign n6_dbg_fill_entry = n6_fill_entry;
    assign n6_dbg_fill_data = n6_fill_data;
    assign n6_dbg_fill_scale = n6_fill_scale;
    assign n6_dbg_fill_last = n6_fill_last;
`else
    assign pack_fill_collision = base_pack_fill_collision;
`endif

    wire [2:0] aux_rd_ready, aux_rd_resp_valid, aux_wr_ready;
    wire [255:0] aux_rd_resp_data;
    wire [7:0] aux_rd_resp_tag;
    wire aux_rd_resp_last;
    wire unified_mem_rd_valid, unified_mem_rd_ready;
    wire [31:0] unified_mem_rd_addr;
    wire unified_mem_wr_valid, unified_mem_wr_ready;
    wire [31:0] unified_mem_wr_addr;
    wire [31:0] unified_mem_wr_strb;
    wire [255:0] unified_mem_wr_data;

    assign dbg_mem_rd_valid = unified_mem_rd_valid;
    assign dbg_mem_rd_ready = unified_mem_rd_ready;
    assign dbg_mem_rd_addr = unified_mem_rd_addr;
    assign dbg_mem_wr_valid = unified_mem_wr_valid;
    assign dbg_mem_wr_ready = unified_mem_wr_ready;
    assign dbg_mem_wr_addr = unified_mem_wr_addr;
    assign dbg_mem_wr_strb = unified_mem_wr_strb;
    assign dbg_mem_wr_data = unified_mem_wr_data;
    assign dbg_quant_data_valid = data_wr_valid;
    assign dbg_quant_data_ready = data_wr_ready;
    assign dbg_quant_data_addr = data_wr_addr;
    assign dbg_quant_data = data_wr_data;
    assign dbg_quant_scale_valid = scale_wr_valid;
    assign dbg_quant_scale_ready = scale_wr_ready;
    assign dbg_quant_scale_addr = scale_wr_addr;
    assign dbg_quant_scale = scale_wr_data;

    assign weight_req_ready = aux_rd_ready[0];
    assign activation_req_ready = aux_rd_ready[1];
    assign quant_mem_ready = aux_rd_ready[2];
    assign init_wr_ready = aux_wr_ready[0];

    e203_nice_dma_adapter u_nice_adapter (
        .clk(clk), .rst_n(rst_n),
        .nice_req_valid(nice_req_valid), .nice_req_ready(nice_req_ready),
        .nice_req_inst(nice_req_inst), .nice_req_rs1(nice_req_rs1),
        .nice_req_rs2(nice_req_rs2), .nice_rsp_valid(nice_rsp_valid),
        .nice_rsp_ready(nice_rsp_ready), .nice_rsp_rdat(nice_rsp_rdat),
        .nice_rsp_err(nice_rsp_err), .nice_active(nice_active),
        .nice_mem_holdup(nice_mem_holdup),
        .dma_cmd_valid(dma_cmd_valid), .dma_cmd_ready(dma_cmd_ready),
        .dma_cmd_desc_addr(dma_cmd_desc_addr), .dma_cmd_priority(dma_cmd_priority),
        .dma_cmd_abort(dma_cmd_abort), .dma_busy(dma_busy),
        .dma_done_valid(dma_done_valid), .dma_done_desc_id(dma_done_desc_id),
        .dma_done_chain(dma_done_chain), .dma_error_valid(dma_error_valid),
        .dma_error_code(dma_error_code), .dma_error_desc_id(dma_error_desc_id),
        .dma_error_addr(dma_error_addr), .dma_completed_desc_id(dma_completed_desc_id),
        .irq_enable(irq_enable), .irq(irq), .done_pending(done_pending),
        .error_pending(error_pending), .abort_pending(abort_pending)
    );

    dma_weight_adapter u_weight_adapter (
        .clk(clk), .rst_n(rst_n),
        .start_valid(weight_start_valid), .start_ready(weight_start_ready),
        .cfg_src_base(weight_src_base), .cfg_src_stride(weight_src_stride),
        .cfg_block_count(weight_block_count), .cfg_dst_bank(weight_dst_bank),
        .cfg_dst_entry(weight_dst_entry), .cfg_priority(weight_priority),
        .buffer_active_bank(weight_reuse_buffer_bank), .abort(weight_abort),
        .busy(weight_busy), .done_valid(weight_done_valid),
        .error_valid(weight_error_valid), .error_code(weight_error_code),
        .error_addr(weight_error_addr),
        .mem_rd_req_valid(weight_req_valid), .mem_rd_req_ready(weight_req_ready),
        .mem_rd_req_addr(weight_req_addr), .mem_rd_req_last(weight_req_last),
        .mem_rd_req_priority(weight_req_priority), .mem_rd_req_credit(weight_req_credit),
        .mem_rd_resp_valid(aux_rd_resp_valid[0]), .mem_rd_resp_data(aux_rd_resp_data),
        .mem_rd_resp_last(aux_rd_resp_last),
        .fill_valid(weight_adapter_fill_valid), .fill_bank(weight_adapter_fill_bank),
        .fill_entry(weight_adapter_fill_entry), .fill_data(weight_adapter_fill_data),
        .fill_scale(weight_adapter_fill_scale), .fill_last(weight_adapter_fill_last)
    );

    dma_activation_adapter u_activation_adapter (
        .clk(clk), .rst_n(rst_n),
        .start_valid(activation_start_valid), .start_ready(activation_start_ready),
        .cfg_src_base(activation_src_base), .cfg_src_stride(activation_src_stride),
        .cfg_block_count(activation_block_count), .cfg_dst_bank(activation_dst_bank),
        .cfg_dst_entry(activation_dst_entry), .cfg_priority(activation_priority),
        .buffer_active_bank(activation_reuse_buffer_bank), .abort(activation_abort),
        .busy(activation_busy), .done_valid(activation_done_valid),
        .error_valid(activation_error_valid), .error_code(activation_error_code),
        .error_addr(activation_error_addr),
        .mem_rd_req_valid(activation_req_valid), .mem_rd_req_ready(activation_req_ready),
        .mem_rd_req_addr(activation_req_addr), .mem_rd_req_last(activation_req_last),
        .mem_rd_req_priority(activation_req_priority), .mem_rd_req_credit(activation_req_credit),
        .mem_rd_resp_valid(aux_rd_resp_valid[1]), .mem_rd_resp_data(aux_rd_resp_data),
        .mem_rd_resp_last(aux_rd_resp_last),
        .fill_valid(activation_adapter_fill_valid), .fill_bank(activation_adapter_fill_bank),
        .fill_entry(activation_adapter_fill_entry), .fill_data(activation_adapter_fill_data),
        .fill_scale(activation_adapter_fill_scale), .fill_last(activation_adapter_fill_last)
    );

    dma_quant_read_adapter u_quant_read_adapter (
        .clk(clk), .rst_n(rst_n),
        .q_rd_req_valid(q_block_rd_valid), .q_rd_req_ready(q_block_rd_ready),
        .q_rd_req_addr(q_block_rd_addr), .q_rd_req_buffer(q_block_rd_buffer),
        .q_rd_resp_valid(q_resp_valid), .q_rd_resp_ready(q_resp_ready),
        .q_rd_resp_data(q_resp_data), .q_rd_resp_buffer(q_resp_buffer),
        .q_rd_resp_last(q_resp_last),
        .mem_rd_req_valid(quant_mem_valid), .mem_rd_req_ready(quant_mem_ready),
        .mem_rd_req_addr(quant_mem_addr), .mem_rd_req_tag(quant_mem_tag),
        .mem_rd_req_last(quant_mem_last), .mem_rd_req_buffer(quant_mem_buffer),
        .mem_rd_req_priority(quant_mem_priority), .mem_rd_req_credit(quant_mem_credit),
        .mem_rd_resp_valid(aux_rd_resp_valid[2]), .mem_rd_resp_data(aux_rd_resp_data),
        .mem_rd_resp_tag(aux_rd_resp_tag), .mem_rd_resp_last(aux_rd_resp_last),
        .cfg_priority(quant_rd_priority), .protocol_error(quant_adapter_error)
    );

    wire n6_stream_idle_clk,quant_pipeline_idle_clk;
    encoder_idle_gate_bundle u_idle_gate_bundle (
        .clk(clk),.rst_n(rst_n),.n6_start_valid(n6_start_valid),.n6_busy(n6_busy),
        .mxe_valid_in(mxe_valid_in),.acc_valid(dbg_mxe_acc65_valid),
        .n6_mem_resp_valid(n6_stream_rd_resp_valid),.n6_result_done(n6_result_done),.n6_done_valid(n6_done_valid),
        .quant_req_valid(quant_req_valid),.quant_busy(quant_busy),.quant_resp_valid(q_resp_valid),
        .data_wr_valid(data_wr_valid),.scale_wr_valid(scale_wr_valid),.quant_done_valid(quant_done_valid),
        .pack_start_valid(pack_start_valid),.pack_busy(pack_busy),.pack_abort(pack_abort),
        .pack_fill_valid(pack_fill_valid),.pack_done_valid(pack_done_valid),
        .n6_stream_clk(n6_stream_idle_clk),.quant_pipeline_clk(quant_pipeline_idle_clk));

    fp32_mxfp8_block_quantizer u_quantizer (
        .clk(quant_pipeline_idle_clk), .rst_n(rst_n),
        .req_valid(quant_req_valid), .req_ready(quant_req_ready),
        .req_src_addr(quant_req_src_addr), .req_dst_data_addr(quant_req_dst_data_addr),
        .req_dst_scale_addr(quant_req_dst_scale_addr), .req_valid_len(quant_req_valid_len),
        .req_block_id(quant_req_block_id), .req_last(quant_req_last),
        .rd_req_valid(q_block_rd_valid), .rd_req_ready(q_block_rd_ready),
        .rd_req_addr(q_block_rd_addr), .rd_req_buffer(q_block_rd_buffer),
        .rd_resp_valid(q_resp_valid), .rd_resp_ready(q_resp_ready),
        .rd_resp_data(q_resp_data), .rd_resp_buffer(q_resp_buffer), .rd_resp_last(q_resp_last),
        .data_wr_valid(data_wr_valid), .data_wr_ready(data_wr_ready),
        .data_wr_addr(data_wr_addr), .data_wr_data(data_wr_data),
        .scale_wr_valid(scale_wr_valid), .scale_wr_ready(scale_wr_ready),
        .scale_wr_addr(scale_wr_addr), .scale_wr_data(scale_wr_data),
        .busy(quant_busy), .done_valid(quant_done_valid),
        .done_block_id(quant_done_block_id), .done_last(quant_done_last),
        .error(quant_error), .error_code(quant_error_code), .outstanding(quant_outstanding)
    );

    dma_quant_buffer_packer u_packer (
        .clk(quant_pipeline_idle_clk), .rst_n(rst_n),
        .start_valid(pack_start_valid), .start_ready(pack_start_ready),
        .cfg_block_count(pack_block_count), .cfg_dst_is_weight(pack_dst_is_weight),
        .cfg_dst_bank(pack_dst_bank), .cfg_dst_entry(pack_dst_entry),
        .weight_active_bank(weight_reuse_buffer_bank),
        .activation_active_bank(activation_reuse_buffer_bank), .abort(pack_abort),
        .busy(pack_busy), .done_valid(pack_done_valid),
        .error_valid(pack_error_valid), .error_code(pack_error_code),
        .data_valid(data_wr_valid), .data_ready(data_wr_ready), .data(data_wr_data),
        .scale_valid(scale_wr_valid), .scale_ready(scale_wr_ready), .scale(scale_wr_data),
        .fill_valid(pack_fill_valid), .fill_is_weight(pack_fill_is_weight),
        .fill_bank(pack_fill_bank), .fill_entry(pack_fill_entry),
        .fill_data(pack_fill_data), .fill_scale(pack_fill_scale), .fill_last(pack_fill_last)
    );

`ifdef ENCODER_FULL
    wire n6_activation_fill_valid=n6_fill_valid&&!n6_entry_to_sram;
`elsif ENCODER_N6
    wire n6_activation_fill_valid=n6_fill_valid;
`endif
    activation_fill_arbiter u_activation_fill_arbiter (
        .clk(clk), .rst_n(rst_n), .active_bank(activation_reuse_buffer_bank),
        .dma_valid(activation_adapter_fill_valid), .dma_ready(activation_dma_ready),
        .dma_bank(activation_adapter_fill_bank), .dma_entry(activation_adapter_fill_entry),
        .dma_data(activation_adapter_fill_data), .dma_scale(activation_adapter_fill_scale),
        .dma_last(activation_adapter_fill_last),
`ifdef ENCODER_GELU_RTL
        .pack_valid(ffn1_activation_fill_valid || n6_activation_fill_valid || ordinary_activation_pack),
        .pack_ready(activation_pack_ready),
        .pack_bank(ffn1_activation_fill_valid ? ffn1_fill_bank :
                   (n6_activation_fill_valid ? n6_fill_bank : pack_fill_bank)),
        .pack_entry(ffn1_activation_fill_valid ? ffn1_fill_entry :
                    (n6_activation_fill_valid ? n6_fill_entry : pack_fill_entry)),
        .pack_data(ffn1_activation_fill_valid ? ffn1_fill_data :
                   (n6_activation_fill_valid ? n6_fill_data : pack_fill_data)),
        .pack_scale(ffn1_activation_fill_valid ? ffn1_fill_scale :
                    (n6_activation_fill_valid ? n6_fill_scale : pack_fill_scale)),
        .pack_last(ffn1_activation_fill_valid ? ffn1_fill_last :
                   (n6_activation_fill_valid ? n6_fill_last : pack_fill_last)),
`elsif ENCODER_N6
        .pack_valid(n6_activation_fill_valid || ordinary_activation_pack), .pack_ready(activation_pack_ready),
        .pack_bank(n6_activation_fill_valid ? n6_fill_bank : pack_fill_bank),
        .pack_entry(n6_activation_fill_valid ? n6_fill_entry : pack_fill_entry),
        .pack_data(n6_activation_fill_valid ? n6_fill_data : pack_fill_data),
        .pack_scale(n6_activation_fill_valid ? n6_fill_scale : pack_fill_scale),
        .pack_last(n6_activation_fill_valid ? n6_fill_last : pack_fill_last),
`else
        .pack_valid(ordinary_activation_pack), .pack_ready(activation_pack_ready),
        .pack_bank(pack_fill_bank), .pack_entry(pack_fill_entry),
        .pack_data(pack_fill_data), .pack_scale(pack_fill_scale), .pack_last(pack_fill_last),
`endif
        .softmax_valid(softmax_fill_valid), .softmax_ready(softmax_fill_ready),
        .softmax_bank(softmax_fill_bank), .softmax_entry(softmax_fill_entry),
        .softmax_data(softmax_fill_data), .softmax_scale(softmax_fill_scale),
        .softmax_last(softmax_fill_last),
        .fill_valid(activation_fill_valid), .fill_bank(activation_fill_bank),
        .fill_entry(activation_fill_entry), .fill_data(activation_fill_data),
        .fill_scale(activation_fill_scale), .fill_last(activation_fill_last),
        .active_bank_error(activation_active_bank_error)
    );
    assign dbg_softmax_fill_valid = softmax_fill_valid && softmax_fill_ready;
    assign dbg_softmax_fill_bank = softmax_fill_bank;
    assign dbg_softmax_fill_entry = softmax_fill_entry;
    assign dbg_softmax_fill_data = softmax_fill_data;
    assign dbg_softmax_fill_scale = softmax_fill_scale;
    assign dbg_softmax_fill_last = softmax_fill_last;

    reg mxe_mode;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) mxe_mode <= 1'b0;
        else if (mxe_cmd_valid && mxe_cmd_ready) mxe_mode <= mxe_result_fmt;
    end
    wire [5:0] mxe_acc65_row_group;
    wire [6:0] mxe_acc65_col_tile;
    wire [3:0] mxe_acc65_row_valid, mxe_acc65_col_valid;
    wire mxe_acc65_last;
    wire [5:0] mxe_fp32_row_group;
    wire [6:0] mxe_fp32_col_tile;
    wire [3:0] mxe_fp32_row_valid, mxe_fp32_col_valid;
    wire mxe_fp32_last;
    wire softmax_datapath_error;
    // Gate the complete MXE datapath and its reuse-buffer macros.  The drain
    // window covers the fixed ACC65/FP32 pipelines after the last issue beat.
    wire mxe_clk,mxe_clock_enabled;
    wire mxe_clk_wake = activation_fill_valid || weight_fill_valid || mxe_valid_in ||
        dbg_mxe_acc65_valid || (|mxe_valid_out);
    encoder_module_clk_gate #(.HOLD_CYCLES(16)) u_mxe_clk_gate (
        .clk(clk),.rst_n(rst_n),.test_en(1'b0),.wake(mxe_clk_wake),
        .gclk(mxe_clk),.clock_enabled(mxe_clock_enabled));

    mxfp8_4mxe_top #(.K_MAX(128), .N_MAX(64), .NUM_MXE(2), .MXE_LANES(2)) u_mxe (
        .clk(mxe_clk), .rst_n(rst_n), .valid_in(mxe_valid_in), .last_in(mxe_last_in),
        .activation_in(activation_fill_data), .scale_activation_in(activation_fill_scale),
        .activation_reuse_buffer_wr_en(activation_fill_valid),
        .activation_reuse_buffer_wr_bank(activation_fill_bank),
        .activation_reuse_buffer_wr_addr(activation_fill_entry),
        .activation_reuse_buffer_bank(activation_reuse_buffer_bank),
        .activation_reuse_buffer_rd_base(activation_reuse_buffer_rd_base),
        .weight_in(weight_fill_data), .scale_weight_in(weight_fill_scale),
        .weight_reuse_buffer_wr_en(weight_fill_valid),
        .weight_reuse_buffer_wr_bank(weight_fill_bank),
        .weight_reuse_buffer_wr_addr(weight_fill_entry),
        .weight_reuse_buffer_bank(weight_reuse_buffer_bank),
        .weight_reuse_buffer_rd_base(weight_reuse_buffer_rd_base),
        .result_fmt(mxe_mode),
        .tile_row_group(mxe_tile_row_group), .tile_col_tile(mxe_tile_col_tile),
        .tile_row_valid(mxe_tile_row_valid), .tile_col_valid(mxe_tile_col_valid),
        .tile_last(mxe_tile_last),
        .data_out(mxe_data_out), .valid_out(mxe_valid_out),
        .acc65_sum_out(dbg_mxe_acc65_sum), .acc65_is_nan(dbg_mxe_acc65_is_nan),
        .acc65_is_overflow(dbg_mxe_acc65_is_overflow),
        .acc65_valid_out(dbg_mxe_acc65_valid),
        .acc65_row_group(mxe_acc65_row_group), .acc65_col_tile(mxe_acc65_col_tile),
        .acc65_row_valid(mxe_acc65_row_valid), .acc65_col_valid(mxe_acc65_col_valid),
        .acc65_last(mxe_acc65_last),
        .fp32_row_group(mxe_fp32_row_group), .fp32_col_tile(mxe_fp32_col_tile),
        .fp32_row_valid(mxe_fp32_row_valid), .fp32_col_valid(mxe_fp32_col_valid),
        .fp32_last(mxe_fp32_last)
    );

`ifdef ENCODER_GELU_RTL
    wire ffn_hidden_valid,ffn_hidden_ready,ffn_hidden_last;
    wire [63:0] ffn_hidden_data; wire [3:0] ffn_hidden_error_mask;
    wire [5:0] ffn_hidden_row_group; wire [6:0] ffn_hidden_col_tile;
    wire [3:0] ffn_hidden_row_valid,ffn_hidden_col_valid;
    wire ffn_s_valid,ffn_s_ready,ffn_s_last;
    wire [63:0] ffn_s_data; wire [3:0] ffn_s_valid_mask;
    wire [5:0] ffn_s_row_group; wire [6:0] ffn_s_pair_index;
    wire ffn_quant_valid,ffn_quant_ready,ffn_quant_last;
    wire [63:0] ffn_quant_data; wire [5:0] ffn_quant_row_group;
    wire [1:0] ffn_quant_row_valid; wire [6:0] ffn_quant_pair_index;
    wire ffn_shared_fill_valid,ffn_shared_fill_ready,ffn_shared_fill_bank,ffn_shared_fill_last;
    wire [8:0] ffn_shared_fill_entry; wire [511:0] ffn_shared_fill_data;
    wire [15:0] ffn_shared_fill_scale;
    wire ffn1_stream_error;
`endif

    attention_softmax_s4_datapath u_softmax (
        .clk(clk), .rst_n(rst_n),
        .cmd_valid(mxe_cmd_valid), .cmd_ready(mxe_cmd_ready),
        .cfg_result_fmt(mxe_result_fmt),
        .group_cmd_valid(softmax_group_cmd_valid),
        .group_cmd_ready(softmax_group_cmd_ready),
        .group_cmd_row_group(softmax_group_cmd_row_group),
        .acc_valid(dbg_mxe_acc65_valid), .acc_sum(dbg_mxe_acc65_sum),
        .acc_is_nan(dbg_mxe_acc65_is_nan), .acc_is_overflow(dbg_mxe_acc65_is_overflow),
        .acc_row_group(mxe_acc65_row_group), .acc_col_tile(mxe_acc65_col_tile[5:0]),
        .acc_row_valid(mxe_acc65_row_valid), .acc_col_valid(mxe_acc65_col_valid),
        .acc_last(mxe_acc65_last),
        .fp32_valid((&mxe_valid_out) && !mxe_mode), .fp32_data(mxe_data_out),
        .fp32_row_group(mxe_fp32_row_group), .fp32_col_tile(mxe_fp32_col_tile[5:0]),
        .fp32_row_valid(mxe_fp32_row_valid), .fp32_col_valid(mxe_fp32_col_valid),
        .fp32_last(mxe_fp32_last), .dst_bank(softmax_dst_bank),
        .active_bank(activation_reuse_buffer_bank),
        .fill_valid(softmax_fill_valid), .fill_ready(softmax_fill_ready),
        .fill_bank(softmax_fill_bank), .fill_entry(softmax_fill_entry),
        .fill_data(softmax_fill_data), .fill_scale(softmax_fill_scale),
        .fill_last(softmax_fill_last),
        .fx_result_valid(dbg_fx_result_valid), .fx_result_data(dbg_fx_result_data),
        .fx_result_row_group(dbg_fx_result_row_group),
        .fx_result_col_tile(dbg_fx_result_col_tile),
        .fx_result_row_valid(dbg_fx_result_row_valid),
        .fx_result_col_valid(dbg_fx_result_col_valid),
        .fx_result_error_mask(dbg_fx_result_error_mask),
        .credit_available(softmax_credit_available),
        .exp_fifo_occupancy(softmax_exp_fifo_occupancy),
        .softmax_busy(softmax_busy), .error_valid(softmax_datapath_error),
        .debug_error_flags(dbg_softmax_error_flags),
        .debug_pipeline_events(dbg_softmax_pipeline_events)
`ifdef ENCODER_GELU_RTL
        ,.ffn1_acc_mode(ffn1_busy),.ffn_last_col_tile(ffn1_col_tile_count-1'b1),
        .ffn_s_valid(ffn_hidden_valid),.ffn_s_ready(ffn_hidden_ready),
        .ffn_s_data(ffn_hidden_data),.ffn_s_convert_error({4'b0,ffn_hidden_error_mask}),
        .ffn_s_row_group(ffn_hidden_row_group),.ffn_s_col_tile(ffn_hidden_col_tile),
        .ffn_s_row_valid(ffn_hidden_row_valid),.ffn_s_col_valid(ffn_hidden_col_valid),
        .ffn_s_last(ffn_hidden_last),.ffn_s_out_valid(ffn_s_valid),.ffn_s_out_ready(ffn_s_ready),
        .ffn_s_out_data(ffn_s_data),.ffn_s_out_valid_mask(ffn_s_valid_mask),
        .ffn_s_out_row_group(ffn_s_row_group),.ffn_s_out_pair_index(ffn_s_pair_index),
        .ffn_s_out_last(ffn_s_last)
`endif
`ifdef ENCODER_N6
        ,.n6_ln_mode(n6_ln_mode),.n6_ln_wr_valid(n6_ln_wr_valid),.n6_ln_wr_ready(n6_ln_wr_ready),
        .n6_ln_wr_addr(n6_ln_wr_addr),.n6_ln_wr_data(n6_ln_wr_data),
        .n6_ln_rd_valid(n6_ln_rd_valid),.n6_ln_rd_ready(n6_ln_rd_ready),.n6_ln_rd_addr(n6_ln_rd_addr),
        .n6_ln_rd_data_valid(n6_ln_rd_data_valid),.n6_ln_rd_data(n6_ln_rd_data),
        .n6_ln_protocol_error(n6_ln_protocol_error)
`endif
    );
    assign softmax_error = softmax_datapath_error || activation_active_bank_error;

`ifdef ENCODER_N6
    wire n6_stream_error;
    encoder_n6_stream u_n6_stream (
        .clk(n6_stream_idle_clk),.rst_n(rst_n),.start_valid(n6_start_valid),.start_ready(n6_start_ready),
        .cfg_param_base(n6_param_base),.cfg_x_base(n6_x_base),.busy(n6_busy),
        .done_valid(n6_done_valid),.error_valid(n6_stream_error),.params_ready(n6_params_ready),
        .ln_mode(n6_ln_mode),.mxe_issue_ready(n6_issue_ready),
        .mxe_issue_valid(mxe_valid_in),.mxe_issue_last(mxe_last_in),
        .acc_valid(dbg_mxe_acc65_valid),.acc_sum(dbg_mxe_acc65_sum),
        .acc_is_nan(dbg_mxe_acc65_is_nan),.acc_is_overflow(dbg_mxe_acc65_is_overflow),
        .acc_row_group(mxe_acc65_row_group),.acc_col_tile(mxe_acc65_col_tile[5:0]),
        .acc_row_valid(mxe_acc65_row_valid),.acc_col_valid(mxe_acc65_col_valid),.acc_last(mxe_acc65_last),
`ifdef ENCODER_FULL
        .mem_rd_req_valid(n6_stream_rd_valid),.mem_rd_req_ready(n6_stream_rd_ready),.mem_rd_req_addr(n6_stream_rd_addr),
        .mem_rd_req_tag(n6_stream_rd_tag),.mem_rd_req_last(n6_stream_rd_last),.mem_rd_req_priority(n6_stream_rd_priority),
        .mem_rd_req_credit(n6_rd_credit),.mem_rd_resp_valid(n6_stream_rd_resp_valid),
`else
        .mem_rd_req_valid(n6_rd_valid),.mem_rd_req_ready(n6_rd_ready),.mem_rd_req_addr(n6_rd_addr),
        .mem_rd_req_tag(n6_rd_tag),.mem_rd_req_last(n6_rd_last),.mem_rd_req_priority(n6_rd_priority),
        .mem_rd_req_credit(n6_rd_credit),.mem_rd_resp_valid(n6_rd_resp_valid),
`endif
        .mem_rd_resp_data(aux_rd_resp_data),.mem_rd_resp_tag(aux_rd_resp_tag),.mem_rd_resp_last(aux_rd_resp_last),
        .group_valid(n6_group_valid),.group_ready(n6_group_ready),.group_row_group(n6_group_row_group),
        .group_row_valid(n6_group_row_valid),.group_slot(n6_group_slot),
        .ln_x_valid(n6_ln_x_valid),.ln_x_ready(n6_ln_x_ready),.ln_x_data(n6_ln_x_data),
        .gamma_flat(n6_gamma_flat),.beta_flat(n6_beta_flat),.result_done(n6_result_done),
        .dbg_acc_q88_valid(n6_dbg_acc_q88_valid),.dbg_acc_q88_data(n6_dbg_acc_q88_data),
        .dbg_acc_q88_row_group(n6_dbg_acc_q88_row_group),.dbg_acc_q88_col_tile(n6_dbg_acc_q88_col_tile),
        .dbg_acc_q88_error(n6_dbg_acc_q88_error),.dbg_residual_valid(n6_dbg_residual_valid),
        .dbg_residual_data(n6_dbg_residual_data),.dbg_residual_tag(n6_dbg_residual_tag),
        .dbg_residual_error(n6_dbg_residual_error),.dbg_acc_received(n6_dbg_acc_received),
        .dbg_x_lines(n6_dbg_x_lines),.dbg_residual_beats(n6_dbg_residual_beats),
        .dbg_tile_drops(n6_dbg_tile_drops),.dbg_max_credit_used(n6_dbg_max_credit_used),
        .dbg_credit_used(n6_dbg_credit_used));

`ifdef ENCODER_FULL
    // A full encoder starts two independent LN sessions. Clear per-session
    // slot/packer expectations, but leave the writeback totals cumulative.
    wire n6_ln_rst_n = rst_n && !n6_start_valid;
    wire n6_ln_y_valid;
    assign n6_dbg_stream_error = n6_stream_error;
    assign n6_dbg_ln_protocol_error = n6_ln_protocol_error_core;
    // Debug capture counts transfers, not cycles for which valid is stalled.
    assign n6_dbg_y_valid = n6_ln_y_valid && n6_ln_y_ready;
`else
    wire n6_ln_rst_n = rst_n;
`endif
    ln_q88_n5_shared_top u_n6_ln (
        .clk(clk),.rst_n(n6_ln_rst_n),.ln_mode(n6_ln_mode),.dual_slot_mode(1'b0),
        .group_valid(n6_group_valid),.group_ready(n6_group_ready),.group_row_group(n6_group_row_group),
        .group_row_valid(n6_group_row_valid),.group_slot(n6_group_slot),
        .x_valid(n6_ln_x_valid),.x_ready(n6_ln_x_ready),.x_data(n6_ln_x_data),
        .gamma_flat(n6_gamma_flat),.beta_flat(n6_beta_flat),
`ifdef ENCODER_FULL
        .y_valid(n6_ln_y_valid),.y_ready(n6_ln_y_ready),.y_data(n6_dbg_y_data),.y_n_data(),
`else
        .y_valid(n6_dbg_y_valid),.y_ready(1'b1),.y_data(n6_dbg_y_data),.y_n_data(),
`endif
        .y_row_group(n6_dbg_y_row_group),.y_row_valid(n6_dbg_y_row_valid),
        .y_pair_index(n6_dbg_y_pair_index),.y_last(n6_dbg_y_last),.y_error(n6_dbg_y_error),
        .r_done_valid(),.r_done_slot(),.r_context(),.rsqrt_request_count(),.rsqrt_queued_cycle_count(),
`ifdef ENCODER_FULL
        .dst_bank(n6_dst_bank),.fill_valid(n6_fill_valid),.fill_ready(n6_fill_ready),.fill_bank(n6_fill_bank),
`else
        .dst_bank(1'b0),.fill_valid(n6_fill_valid),.fill_ready(n6_fill_ready),.fill_bank(n6_fill_bank),
`endif
        .fill_entry(n6_fill_entry),.fill_data(n6_fill_data),.fill_scale(n6_fill_scale),.fill_last(n6_fill_last),
        .protocol_error(n6_ln_protocol_error_core),.busy(n6_ln_busy),
        .ln_wr_valid(n6_ln_wr_valid),.ln_wr_ready(n6_ln_wr_ready),.ln_wr_addr(n6_ln_wr_addr),
        .ln_wr_data(n6_ln_wr_data),.ln_rd_valid(n6_ln_rd_valid),.ln_rd_ready(n6_ln_rd_ready),
        .ln_rd_addr(n6_ln_rd_addr),.ln_rd_data_valid(n6_ln_rd_data_valid),.ln_rd_data(n6_ln_rd_data),
        .ln_protocol_error(n6_ln_protocol_error)
`ifdef ENCODER_GELU_RTL
        ,.ffn_owner(ffn1_busy),.ffn_session_reset(ffn1_start_valid),
        .ffn_last_pair(ffn1_col_tile_count-1'b1),.ffn_last_block(ffn1_col_tile_count[6:4]-3'd1),
        .ffn_quant_valid(ffn_quant_valid),.ffn_quant_ready(ffn_quant_ready),
        .ffn_quant_data(ffn_quant_data),.ffn_quant_row_group(ffn_quant_row_group),
        .ffn_quant_row_valid(ffn_quant_row_valid),.ffn_quant_pair_index(ffn_quant_pair_index),
        .ffn_quant_last(ffn_quant_last),.ffn_dst_bank(ffn1_dst_bank),
        .ffn_fill_valid(ffn_shared_fill_valid),.ffn_fill_ready(ffn_shared_fill_ready),
        .ffn_fill_bank(ffn_shared_fill_bank),.ffn_fill_entry(ffn_shared_fill_entry),
        .ffn_fill_data(ffn_shared_fill_data),.ffn_fill_scale(ffn_shared_fill_scale),
        .ffn_fill_last(ffn_shared_fill_last)
`endif
        );
`ifdef ENCODER_FULL
    assign n6_error_valid = n6_stream_error || n6_ln_protocol_error_core || n6_wb_protocol_error;
    encoder_ln_writeback u_n6_writeback(
        .clk(clk),.rst_n(rst_n),.cfg_y_base(n6_y_dst_base),.cfg_entry_base(n6_entry_dst_base),
        .cfg_entry_to_sram(n6_entry_to_sram),.y_valid(n6_ln_y_valid),.y_ready(n6_ln_y_ready),
        .y_data(n6_dbg_y_data),.y_row_group(n6_dbg_y_row_group),.y_pair_index(n6_dbg_y_pair_index),
        .y_last(n6_dbg_y_last),.entry_valid(n6_fill_valid&&n6_entry_to_sram),
        .entry_ready(n6_wb_entry_ready),.entry_data(n6_fill_data),.entry_scale(n6_fill_scale),
        .entry_entry(n6_fill_entry),.entry_last(n6_fill_last&&(n6_fill_entry==7'd99)),
        .mem_wr_valid(n6_wb_wr_valid),.mem_wr_ready(n6_wb_wr_ready),.mem_wr_addr(n6_wb_wr_addr),
        .mem_wr_data(n6_wb_wr_data),.mem_wr_strb(n6_wb_wr_strb),.mem_wr_last(n6_wb_wr_last),
        .mem_wr_priority(n6_wb_wr_priority),.done_valid(n6_wb_done_valid),
        .protocol_error(n6_wb_protocol_error),.dbg_y_writes(n6_wb_y_writes),
        .dbg_entry_writes(n6_wb_entry_writes));
`ifdef ENCODER_GELU_RTL
    assign ffn1_dbg_valid=1'b0;
    assign ffn1_dbg_fp32=256'd0;
    assign ffn1_dbg_error=16'd0;
    wire [31:0] ffn1_stream_status;
    assign ffn1_dbg_tag=ffn1_stream_status;
    assign ffn1_dbg_last=1'b0;
    wire ffn1_clk,ffn1_clock_enabled;
    wire ffn1_clk_wake = ffn1_start_valid || ffn1_busy || ffn1_done_valid;
    encoder_module_clk_gate #(.HOLD_CYCLES(16)) u_ffn1_clk_gate (
        .clk(clk),.rst_n(rst_n),.test_en(1'b0),.wake(ffn1_clk_wake),
        .gclk(ffn1_clk),.clock_enabled(ffn1_clock_enabled));
    encoder_ffn1_gelu_stream u_ffn1_gelu (
        .clk(ffn1_clk),.rst_n(rst_n),.start_valid(ffn1_start_valid),.start_ready(ffn1_start_ready),
        .cfg_bias_base(ffn1_bias_base),.cfg_spill_base(ffn1_spill_base),
        .cfg_g_sram_mode(ffn1_g_sram_mode),.cfg_acc_direct_mode(ffn1_acc_direct_mode),
        .cfg_g_sram_base(ffn1_g_sram_base),
        .cfg_row_group_base(ffn1_row_group_base),
        .cfg_dst_bank(ffn1_dst_bank),.cfg_dst_entry(ffn1_dst_entry),
        .cfg_entry_count(ffn1_entry_count),.cfg_col_tile_count(ffn1_col_tile_count),
        .cfg_sram_entry_base(ffn1_sram_entry_base),.busy(ffn1_busy),.done_valid(ffn1_done_valid),
        .error_valid(ffn1_stream_error),.mxe_issue_valid(mxe_valid_in),.mxe_issue_last(mxe_last_in),
        .mxe_issue_row_group(mxe_tile_row_group),.mxe_issue_ready(ffn1_issue_ready),
        .acc_valid(dbg_mxe_acc65_valid),.acc_sum(dbg_mxe_acc65_sum),
        .acc_is_nan(dbg_mxe_acc65_is_nan),.acc_is_overflow(dbg_mxe_acc65_is_overflow),
        .acc_row_group(mxe_acc65_row_group),.acc_col_tile(mxe_acc65_col_tile),
        .acc_row_valid(mxe_acc65_row_valid),.acc_col_valid(mxe_acc65_col_valid),.acc_last(mxe_acc65_last),
        .mem_rd_req_valid(ffn1_rd_valid),.mem_rd_req_ready(ffn1_rd_ready),.mem_rd_req_addr(ffn1_rd_addr),
        .mem_rd_req_tag(ffn1_rd_tag),.mem_rd_req_last(ffn1_rd_last),.mem_rd_req_priority(ffn1_rd_priority),
        .mem_rd_req_credit(),.mem_rd_resp_valid(ffn1_rd_resp_valid),.mem_rd_resp_data(aux_rd_resp_data),
        .mem_rd_resp_tag(aux_rd_resp_tag),.mem_rd_resp_last(aux_rd_resp_last),
        .mem_wr_req_valid(ffn1_wr_valid),.mem_wr_req_ready(ffn1_wr_ready),
        .mem_wr_req_addr(ffn1_wr_addr),.mem_wr_req_data(ffn1_wr_data),
        .mem_wr_req_strb(ffn1_wr_strb),.mem_wr_req_last(ffn1_wr_last),
        .mem_wr_req_priority(ffn1_wr_priority),
        .hidden_valid(ffn_hidden_valid),.hidden_ready(ffn_hidden_ready),
        .hidden_data(ffn_hidden_data),.hidden_error_mask(ffn_hidden_error_mask),
        .hidden_row_group(ffn_hidden_row_group),.hidden_col_tile(ffn_hidden_col_tile),
        .hidden_row_valid(ffn_hidden_row_valid),.hidden_col_valid(ffn_hidden_col_valid),
        .hidden_last(ffn_hidden_last),.s_valid(ffn_s_valid),.s_ready(ffn_s_ready),
        .s_data(ffn_s_data),.s_valid_mask(ffn_s_valid_mask),.s_row_group(ffn_s_row_group),
        .s_pair_index(ffn_s_pair_index),.s_last(ffn_s_last),
        .quant_valid(ffn_quant_valid),.quant_ready(ffn_quant_ready),.quant_data(ffn_quant_data),
        .quant_row_group(ffn_quant_row_group),.quant_row_valid(ffn_quant_row_valid),
        .quant_pair_index(ffn_quant_pair_index),.quant_last(ffn_quant_last),
        .shared_fill_valid(ffn_shared_fill_valid),.shared_fill_ready(ffn_shared_fill_ready),
        .shared_fill_bank(ffn_shared_fill_bank),.shared_fill_entry(ffn_shared_fill_entry),
        .shared_fill_data(ffn_shared_fill_data),.shared_fill_scale(ffn_shared_fill_scale),
        .shared_fill_last(ffn_shared_fill_last),
        .fill_valid(ffn1_fill_valid),.fill_ready(ffn1_fill_ready),.fill_bank(ffn1_fill_bank),
        .fill_entry(ffn1_fill_entry),.fill_data(ffn1_fill_data),.fill_scale(ffn1_fill_scale),
        .fill_last(ffn1_fill_last),.dbg_gelu_valid(ffn1_dbg_gelu_valid),
        .dbg_gelu_accept(ffn1_dbg_gelu_accept),.dbg_gelu_data(ffn1_dbg_gelu_data),
        .dbg_gelu_row_group(ffn1_dbg_gelu_row_group),.dbg_gelu_pair_index(ffn1_dbg_gelu_pair_index),
        .dbg_tile_drops(ffn1_dbg_tile_drops),.dbg_output_count(ffn1_dbg_output_count),
        .dbg_stream_status(ffn1_stream_status),.dbg_chain_error(ffn1_dbg_chain_error));
    assign ffn1_error_valid = ffn1_stream_error || (ffn1_busy && n6_ln_protocol_error_core);
`else
    encoder_ffn1_bias u_ffn1_bias(
        .clk(clk),.rst_n(rst_n),.start_valid(ffn1_start_valid),.start_ready(ffn1_start_ready),
        .cfg_bias_base(ffn1_bias_base),.busy(ffn1_busy),.done_valid(ffn1_done_valid),
        .error_valid(ffn1_error_valid),.tile_valid((&mxe_valid_out)&&!mxe_mode),
        .tile_data(mxe_data_out),.tile_row_group(mxe_fp32_row_group),.tile_col_tile(mxe_fp32_col_tile),
        .tile_row_valid(mxe_fp32_row_valid),.tile_col_valid(mxe_fp32_col_valid),.tile_last(mxe_fp32_last),
        .mem_rd_req_valid(ffn1_rd_valid),.mem_rd_req_ready(ffn1_rd_ready),.mem_rd_req_addr(ffn1_rd_addr),
        .mem_rd_req_tag(ffn1_rd_tag),.mem_rd_req_last(ffn1_rd_last),.mem_rd_req_priority(ffn1_rd_priority),
        .mem_rd_req_credit(),.mem_rd_resp_valid(ffn1_rd_resp_valid),.mem_rd_resp_data(aux_rd_resp_data),
        .mem_rd_resp_tag(aux_rd_resp_tag),.mem_rd_resp_last(aux_rd_resp_last),
        .dbg_valid(ffn1_dbg_valid),.dbg_fp32(ffn1_dbg_fp32),.dbg_error(ffn1_dbg_error),
        .dbg_tag(ffn1_dbg_tag),.dbg_last(ffn1_dbg_last),.dbg_tile_drops(ffn1_dbg_tile_drops),
        .dbg_output_count(ffn1_dbg_output_count));
`endif
`else
    assign n6_error_valid = n6_stream_error || n6_ln_protocol_error_core;
`endif
`endif

`ifdef ENCODER_E1
    wire e1_rd_valid, e1_rd_ready, e1_rd_last, e1_rd_credit, e1_rd_resp_valid;
    wire [31:0] e1_rd_addr;
    wire [7:0] e1_rd_tag;
    wire [1:0] e1_rd_priority;
    wire e1_wr_valid, e1_wr_ready, e1_wr_last;
    wire [31:0] e1_wr_addr, e1_wr_strb;
    wire [255:0] e1_wr_data;
    wire [1:0] e1_wr_priority;
`endif
`ifdef ENCODER_E1
    encoder_e1_dma_r2_top u_r2 (
`elsif ENCODER_N6
    encoder_e1_dma_r2_top u_r2 (
`else
    dma_r2_top u_r2 (
`endif
        .clk(clk), .rst_n(rst_n),
        .cmd_valid(dma_cmd_valid), .cmd_ready(dma_cmd_ready),
        .cmd_desc_addr(dma_cmd_desc_addr), .cmd_priority(dma_cmd_priority),
        .cmd_abort(dma_cmd_abort), .busy(dma_busy),
        .done_valid(dma_done_valid), .done_desc_id(dma_done_desc_id),
        .done_chain(dma_done_chain), .error_valid(dma_error_valid),
        .error_code(dma_error_code), .error_desc_id(dma_error_desc_id),
        .error_addr(dma_error_addr), .completed_desc_id(dma_completed_desc_id),
        .mem_rd_req_valid(unified_mem_rd_valid), .mem_rd_req_ready(unified_mem_rd_ready),
        .mem_rd_req_addr(unified_mem_rd_addr), .mem_rd_req_tag(), .mem_rd_req_last(),
        .mem_rd_resp_valid(), .mem_rd_resp_data(), .mem_rd_resp_tag(), .mem_rd_resp_last(),
        .mem_wr_req_valid(unified_mem_wr_valid), .mem_wr_req_ready(unified_mem_wr_ready),
        .mem_wr_req_addr(unified_mem_wr_addr), .mem_wr_req_data(unified_mem_wr_data),
        .mem_wr_req_strb(unified_mem_wr_strb), .mem_wr_req_last(),
        .gen_rd_valid(gen_rd_valid), .gen_rd_ready(gen_rd_ready),
        .gen_rd_data(gen_rd_data), .gen_rd_keep(gen_rd_keep), .gen_rd_last(gen_rd_last),
        .gen_wr_valid(gen_wr_valid), .gen_wr_ready(gen_wr_ready),
        .gen_wr_data(gen_wr_data), .gen_wr_strb(gen_wr_strb), .gen_wr_last(gen_wr_last),
`ifdef ENCODER_N6
        .seq_rd_valid(seq_rd_valid), .seq_rd_ready(seq_rd_ready), .seq_rd_addr(seq_rd_addr),
        .seq_rd_resp_valid(seq_rd_resp_valid), .seq_rd_resp_data(seq_rd_resp_data),
`endif
`ifdef ENCODER_E1
        .aux_rd_valid({e1_rd_valid, quant_mem_valid, activation_req_valid, weight_req_valid}),
        .aux_rd_ready({e1_rd_ready, aux_rd_ready}),
        .aux_rd_addr({e1_rd_addr, quant_mem_addr, activation_req_addr, weight_req_addr}),
        .aux_rd_tag({e1_rd_tag, quant_mem_tag, 8'd0, 8'd0}),
        .aux_rd_last({e1_rd_last, quant_mem_last, activation_req_last, weight_req_last}),
        .aux_rd_priority({e1_rd_priority, quant_mem_priority, activation_req_priority, weight_req_priority}),
        .aux_rd_credit({e1_rd_credit, quant_mem_credit, activation_req_credit, weight_req_credit}),
        .aux_rd_resp_valid({e1_rd_resp_valid, aux_rd_resp_valid}), .aux_rd_resp_data(aux_rd_resp_data),
        .aux_rd_resp_tag(aux_rd_resp_tag), .aux_rd_resp_last(aux_rd_resp_last),
        .aux_wr_valid({e1_wr_valid, init_wr_valid}), .aux_wr_ready({e1_wr_ready, aux_wr_ready[0]}),
        .aux_wr_addr({e1_wr_addr, init_wr_addr}),
        .aux_wr_data({e1_wr_data, init_wr_data}),
        .aux_wr_strb({e1_wr_strb, init_wr_strb}), .aux_wr_last({e1_wr_last, 1'b0}),
        .aux_wr_priority({e1_wr_priority, 2'd0}),
`elsif ENCODER_N6
        .aux_rd_valid({n6_rd_valid,quant_mem_valid,activation_req_valid,weight_req_valid}),
        .aux_rd_ready({n6_rd_ready,aux_rd_ready}),
        .aux_rd_addr({n6_rd_addr,quant_mem_addr,activation_req_addr,weight_req_addr}),
        .aux_rd_tag({n6_rd_tag,quant_mem_tag,8'd0,8'd0}),
        .aux_rd_last({n6_rd_last,quant_mem_last,activation_req_last,weight_req_last}),
        .aux_rd_priority({n6_rd_priority,quant_mem_priority,activation_req_priority,weight_req_priority}),
        .aux_rd_credit({n6_rd_credit,quant_mem_credit,activation_req_credit,weight_req_credit}),
        .aux_rd_resp_valid({n6_rd_resp_valid,aux_rd_resp_valid}),.aux_rd_resp_data(aux_rd_resp_data),
        .aux_rd_resp_tag(aux_rd_resp_tag),.aux_rd_resp_last(aux_rd_resp_last),
`ifdef ENCODER_FULL
        .aux_wr_valid({aux1_wr_valid,init_wr_valid}),.aux_wr_ready({aux1_wr_ready,aux_wr_ready[0]}),
        .aux_wr_addr({aux1_wr_addr,init_wr_addr}),.aux_wr_data({aux1_wr_data,init_wr_data}),
        .aux_wr_strb({aux1_wr_strb,init_wr_strb}),.aux_wr_last({aux1_wr_last,1'b0}),
        .aux_wr_priority({aux1_wr_priority,2'd0}),
`else
        .aux_wr_valid({1'b0,init_wr_valid}),.aux_wr_ready({n6_unused_wr_ready,aux_wr_ready[0]}),
        .aux_wr_addr({32'd0,init_wr_addr}),.aux_wr_data({256'd0,init_wr_data}),
        .aux_wr_strb({32'd0,init_wr_strb}),.aux_wr_last(2'b00),
        .aux_wr_priority({2'd0,2'd0}),
`endif
`else
        .aux_rd_valid({quant_mem_valid, activation_req_valid, weight_req_valid}),
        .aux_rd_ready(aux_rd_ready),
        .aux_rd_addr({quant_mem_addr, activation_req_addr, weight_req_addr}),
        .aux_rd_tag({quant_mem_tag, 8'd0, 8'd0}),
        .aux_rd_last({quant_mem_last, activation_req_last, weight_req_last}),
        .aux_rd_priority({quant_mem_priority, activation_req_priority, weight_req_priority}),
        .aux_rd_credit({quant_mem_credit, activation_req_credit, weight_req_credit}),
        .aux_rd_resp_valid(aux_rd_resp_valid), .aux_rd_resp_data(aux_rd_resp_data),
        .aux_rd_resp_tag(aux_rd_resp_tag), .aux_rd_resp_last(aux_rd_resp_last),
        .aux_wr_valid({2'b00, init_wr_valid}), .aux_wr_ready(aux_wr_ready),
        .aux_wr_addr({64'd0, init_wr_addr}),
        .aux_wr_data({512'd0, init_wr_data}),
        .aux_wr_strb({64'd0, init_wr_strb}), .aux_wr_last(3'b000),
        .aux_wr_priority({4'd0, 2'd0}),
`endif
        .host_sysbus_cmd_valid(host_sysbus_cmd_valid), .host_sysbus_cmd_ready(host_sysbus_cmd_ready),
        .host_sysbus_cmd_read(host_sysbus_cmd_read), .host_sysbus_cmd_addr(host_sysbus_cmd_addr),
        .host_sysbus_cmd_wdata(host_sysbus_cmd_wdata), .host_sysbus_cmd_wmask(host_sysbus_cmd_wmask),
        .host_sysbus_rsp_valid(host_sysbus_rsp_valid), .host_sysbus_rsp_ready(host_sysbus_rsp_ready),
        .host_sysbus_rsp_rdata(host_sysbus_rsp_rdata), .host_sysbus_rsp_err(host_sysbus_rsp_err),
        .adapter_rd_error(adapter_rd_error), .adapter_wr_error(adapter_wr_error)
    );
`ifdef ENCODER_E1
    encoder_r1_stream u_e1_stream (
        .clk(clk), .rst_n(rst_n), .start_valid(e1_start_valid), .start_ready(e1_start_ready),
        .cfg_bias_base(e1_bias_base), .cfg_residual_base(e1_residual_base), .cfg_dst_base(e1_dst_base),
        .cfg_residual_fx16(e1_residual_fx16), .busy(e1_busy), .done_valid(e1_done_valid),
        .error_valid(e1_error_valid), .tile_valid((&mxe_valid_out) && !mxe_mode),
        .tile_data(mxe_data_out), .tile_row_group(mxe_fp32_row_group),
        .tile_col_tile(mxe_fp32_col_tile), .tile_row_valid(mxe_fp32_row_valid),
        .tile_col_valid(mxe_fp32_col_valid), .tile_last(mxe_fp32_last),
        .mem_rd_req_valid(e1_rd_valid), .mem_rd_req_ready(e1_rd_ready), .mem_rd_req_addr(e1_rd_addr),
        .mem_rd_req_tag(e1_rd_tag), .mem_rd_req_last(e1_rd_last), .mem_rd_req_priority(e1_rd_priority),
        .mem_rd_req_credit(e1_rd_credit), .mem_rd_resp_valid(e1_rd_resp_valid),
        .mem_rd_resp_data(aux_rd_resp_data), .mem_rd_resp_tag(aux_rd_resp_tag),
        .mem_rd_resp_last(aux_rd_resp_last), .mem_wr_valid(e1_wr_valid), .mem_wr_ready(e1_wr_ready),
        .mem_wr_addr(e1_wr_addr), .mem_wr_data(e1_wr_data), .mem_wr_strb(e1_wr_strb),
        .mem_wr_last(e1_wr_last), .mem_wr_priority(e1_wr_priority), .dbg_valid(e1_dbg_valid),
        .dbg_bias_sum(e1_dbg_bias_sum), .dbg_fp32(e1_dbg_fp32), .dbg_fx16(e1_dbg_fx16),
        .dbg_error(e1_dbg_error), .dbg_tag(e1_dbg_tag), .dbg_last(e1_dbg_last),
        .dbg_tile_drops(e1_dbg_tile_drops), .dbg_output_count(e1_dbg_output_count)
    );
`endif
endmodule
