// Two-row N5 LN plus shared LN/GELU signed-MXFP8 quantization.
module ln_q88_n5_shared_top (
    input wire clk,input wire rst_n,input wire ln_mode,input wire dual_slot_mode,
    input wire group_valid,output wire group_ready,input wire [5:0] group_row_group,
    input wire [1:0] group_row_valid,input wire [1:0] group_slot,
    input wire x_valid,output wire x_ready,input wire [63:0] x_data,input wire [1023:0] gamma_flat,input wire [1023:0] beta_flat,
    output wire y_valid,input wire y_ready,output wire [63:0] y_data,output wire [35:0] y_n_data,
    output wire [5:0] y_row_group,output wire [1:0] y_row_valid,output wire [4:0] y_pair_index,
    output wire y_last,output wire [3:0] y_error,output wire r_done_valid,output wire [1:0] r_done_slot,
    output wire [35:0] r_context,output wire [31:0] rsqrt_request_count,output wire [31:0] rsqrt_queued_cycle_count,
    input wire dst_bank,output wire fill_valid,input wire fill_ready,output wire fill_bank,
    output wire [6:0] fill_entry,output wire [511:0] fill_data,output wire [15:0] fill_scale,output wire fill_last,
    output wire protocol_error,output wire busy,output wire ln_wr_valid,input wire ln_wr_ready,
    output wire [6:0] ln_wr_addr,output wire [63:0] ln_wr_data,output wire ln_rd_valid,input wire ln_rd_ready,
    output wire [6:0] ln_rd_addr,input wire ln_rd_data_valid,input wire [63:0] ln_rd_data,input wire ln_protocol_error
`ifdef ENCODER_GELU_RTL
    ,input wire ffn_owner,input wire ffn_session_reset,input wire [6:0] ffn_last_pair,input wire [2:0] ffn_last_block,
    input wire ffn_quant_valid,output wire ffn_quant_ready,
    input wire [63:0] ffn_quant_data,input wire [5:0] ffn_quant_row_group,input wire [1:0] ffn_quant_row_valid,
    input wire [6:0] ffn_quant_pair_index,input wire ffn_quant_last,input wire ffn_dst_bank,
    output wire ffn_fill_valid,input wire ffn_fill_ready,output wire ffn_fill_bank,output wire [8:0] ffn_fill_entry,
    output wire [511:0] ffn_fill_data,output wire [15:0] ffn_fill_scale,output wire ffn_fill_last
`endif
);
    wire core_y_valid,core_y_ready,core_y_last;wire [63:0] core_y_data;wire [35:0] core_y_n_data;
    wire [5:0] core_y_row_group;wire [4:0] core_y_pair_index;wire [1:0] core_y_row_valid;wire [3:0] core_y_error;
    wire core_protocol_error,core_busy,quant_in_valid,quant_in_ready,block_valid,block_ready,block_last;
    wire [1023:0] block_values,block_packer_values;wire [33:0] block_maxima;wire [5:0] block_row_group;
    wire [2:0] block_index;wire [1:0] block_row_valid;wire block_buffer_busy,block_protocol_error,packer_busy,entry_protocol_error;
    wire shared_fill_valid,shared_fill_ready,shared_fill_bank,shared_fill_last;wire [8:0] shared_fill_entry;
    wire [511:0] shared_fill_data;wire [15:0] shared_fill_scale;
`ifdef ENCODER_GELU_RTL
    wire quant_ffn_mode=ffn_owner;wire quant_rst_n=rst_n&&!ffn_session_reset;
`else
    wire quant_ffn_mode=1'b0;wire quant_rst_n=rst_n;
`endif
    // LN arithmetic and the shared LN/GELU quantizer have independent idle
    // boundaries.  The externally owned S Vector Buffer is not in this module.
    wire ln_core_clk,ln_core_clock_enabled,shared_quant_clk,shared_quant_clock_enabled;
    wire ln_core_clk_wake = group_valid || x_valid || core_busy || core_y_valid || ln_rd_data_valid;
    encoder_module_clk_gate #(.HOLD_CYCLES(16)) u_ln_core_clk_gate (
        .clk(clk),.rst_n(rst_n),.test_en(1'b0),.wake(ln_core_clk_wake),
        .gclk(ln_core_clk),.clock_enabled(ln_core_clock_enabled));
    wire shared_quant_clk_wake = quant_in_valid || block_buffer_busy || packer_busy ||
        block_valid || shared_fill_valid
`ifdef ENCODER_GELU_RTL
        || ffn_quant_valid || ffn_session_reset
`endif
        ;
    encoder_module_clk_gate #(.HOLD_CYCLES(16)) u_shared_quant_clk_gate (
        .clk(clk),.rst_n(quant_rst_n),.test_en(1'b0),.wake(shared_quant_clk_wake),
        .gclk(shared_quant_clk),.clock_enabled(shared_quant_clock_enabled));
    ln_q88_n4_external_top core(
        .clk(ln_core_clk),.rst_n(rst_n),.ln_mode(ln_mode),.dual_slot_mode(dual_slot_mode),.group_valid(group_valid),.group_ready(group_ready),
        .group_row_group(group_row_group),.group_row_valid(group_row_valid),.group_slot(group_slot),.x_valid(x_valid),.x_ready(x_ready),
        .x_data(x_data),.gamma_flat(gamma_flat),.beta_flat(beta_flat),.y_valid(core_y_valid),.y_ready(core_y_ready),.y_data(core_y_data),
        .y_n_data(core_y_n_data),.y_row_group(core_y_row_group),.y_row_valid(core_y_row_valid),.y_pair_index(core_y_pair_index),
        .y_last(core_y_last),.y_error(core_y_error),.r_done_valid(r_done_valid),.r_done_slot(r_done_slot),.r_context(r_context),
        .rsqrt_request_count(rsqrt_request_count),.rsqrt_queued_cycle_count(rsqrt_queued_cycle_count),.protocol_error(core_protocol_error),
        .busy(core_busy),.ln_wr_valid(ln_wr_valid),.ln_wr_ready(ln_wr_ready),.ln_wr_addr(ln_wr_addr),.ln_wr_data(ln_wr_data),
        .ln_rd_valid(ln_rd_valid),.ln_rd_ready(ln_rd_ready),.ln_rd_addr(ln_rd_addr),.ln_rd_data_valid(ln_rd_data_valid),
        .ln_rd_data(ln_rd_data),.ln_protocol_error(ln_protocol_error));
    assign core_y_ready=y_ready&&quant_in_ready&&!quant_ffn_mode;assign y_valid=core_y_valid&&quant_in_ready&&!quant_ffn_mode;
    assign quant_in_valid=core_y_valid&&y_ready&&!quant_ffn_mode;assign y_data=core_y_data;assign y_n_data=core_y_n_data;
    assign y_row_group=core_y_row_group;assign y_row_valid=core_y_row_valid;assign y_pair_index=core_y_pair_index;
    assign y_last=core_y_last;assign y_error=core_y_error;
`ifdef ENCODER_GELU_RTL
    assign ffn_quant_ready=quant_ffn_mode&&quant_in_ready;
`endif
    ln_gelu_q88_signed_block_buffer block_buffer(
        .clk(shared_quant_clk),.rst_n(quant_rst_n),.ffn_mode(quant_ffn_mode),
`ifdef ENCODER_GELU_RTL
        .cfg_ffn_last_pair(ffn_last_pair),
`else
        .cfg_ffn_last_pair(7'd127),
`endif
`ifdef ENCODER_GELU_RTL
        .in_valid(quant_ffn_mode?ffn_quant_valid:quant_in_valid),.in_values(quant_ffn_mode?ffn_quant_data:core_y_data),
        .in_row_group(quant_ffn_mode?ffn_quant_row_group:core_y_row_group),
        .in_pair_index(quant_ffn_mode?ffn_quant_pair_index:{2'b00,core_y_pair_index}),
        .in_row_valid(quant_ffn_mode?ffn_quant_row_valid:core_y_row_valid),.in_last(quant_ffn_mode?ffn_quant_last:core_y_last),
`else
        .in_valid(quant_in_valid),.in_values(core_y_data),.in_row_group(core_y_row_group),
        .in_pair_index({2'b00,core_y_pair_index}),.in_row_valid(core_y_row_valid),.in_last(core_y_last),
`endif
        .in_ready(quant_in_ready),.out_valid(block_valid),.out_ready(block_ready),.out_values(block_values),
        .out_packer_values(block_packer_values),.out_maxima(block_maxima),.out_row_group(block_row_group),
        .out_block_index(block_index),.out_row_valid(block_row_valid),.out_last(block_last),.busy(block_buffer_busy),.protocol_error(block_protocol_error));
    ln_gelu_q88_mxfp8_entry_packer entry_packer(
        .clk(shared_quant_clk),.rst_n(quant_rst_n),.ffn_mode(quant_ffn_mode),
`ifdef ENCODER_GELU_RTL
        .cfg_ffn_last_block(ffn_last_block),
`else
        .cfg_ffn_last_block(3'd1),
`endif
        .block_valid(block_valid),.block_ready(block_ready),
        .block_values(quant_ffn_mode?block_values:block_packer_values),.block_maxima(block_maxima),.block_row_group(block_row_group),
        .block_index(block_index),.block_row_valid(block_row_valid),.block_last(block_last),
`ifdef ENCODER_GELU_RTL
        .dst_bank(quant_ffn_mode?ffn_dst_bank:dst_bank),
`else
        .dst_bank(dst_bank),
`endif
        .fill_valid(shared_fill_valid),.fill_ready(shared_fill_ready),.fill_bank(shared_fill_bank),.fill_entry(shared_fill_entry),
        .fill_data(shared_fill_data),.fill_scale(shared_fill_scale),.fill_last(shared_fill_last),.busy(packer_busy),.protocol_error(entry_protocol_error));
    assign fill_valid=shared_fill_valid&&!quant_ffn_mode;assign fill_bank=shared_fill_bank;assign fill_entry=shared_fill_entry[6:0];
    assign fill_data=shared_fill_data;assign fill_scale=shared_fill_scale;assign fill_last=shared_fill_last;
`ifdef ENCODER_GELU_RTL
    assign shared_fill_ready=quant_ffn_mode?ffn_fill_ready:fill_ready;assign ffn_fill_valid=shared_fill_valid&&quant_ffn_mode;
    assign ffn_fill_bank=shared_fill_bank;assign ffn_fill_entry=shared_fill_entry;assign ffn_fill_data=shared_fill_data;
    assign ffn_fill_scale=shared_fill_scale;assign ffn_fill_last=shared_fill_last;
`else
    assign shared_fill_ready=fill_ready;
`endif
    assign protocol_error=core_protocol_error||block_protocol_error||entry_protocol_error;assign busy=core_busy||block_buffer_busy||packer_busy;
endmodule
