`include "kwt_quant_links.svh"
// Concurrent phase B. Matrix payload banks/LLMTs, DMA response ownership and
// four quantizers are global resources supplied by the complete layer top.
module kwt_h16_main(input [6:0] retired_XQ_rows,
 output bank_read_valid,input bank_read_ready,output [2:0] bank_read_bank,output [6:0] bank_read_address,input [263:0] bank_read_data,
 output bank_write_valid,input bank_write_ready,output [2:0] bank_write_bank,output [6:0] bank_write_address,output [263:0] bank_write_data,
 input [263:0] backend_hold_data,output backend_hold_write,output [263:0] backend_hold_wdata,
 output backend_weight_valid,input backend_weight_ready,output [3:0] backend_weight_op,output [7:0] backend_weight_column,output [31:0] backend_weight_tag,
 input backend_weight_block,backend_weight_done,backend_weight_error,input [31:0] backend_weight_done_tag,
 output [7:0] backend_column_base,backend_column_count,backend_w2_ready,
output reg backend_mode,

 output vy_read_en,vy_write_en,output [9:0] vy_read_address,vy_write_address,
 output [31:0] vy_write_data,input [31:0] vy_read_data,

`include "kwt_shared_quant4_ports.svh"
 input [2:0] step_bias_loaded,input [1:0] step_ln_loaded,
 input clk,rst_n,power_reset_n,enable,input [6:0] q_rows_ready,input allow_probability_storage,input [7:0] epoch,input [3:0] version,
 input [31:0] q_base,x_base,y_base,
 input [1:0] bias_valid,output reg [1:0] bias_ready,input [1:0] bias_kind,
 input [6:0] bias_index[0:1],input [31:0] bias_data[0:1],
 input [1:0] p_valid,output [1:0] p_ready,input [6:0] p_index[0:1],input [31:0] p_data[0:1],input [1:0] p_last,
 output r_valid,input r_ready,output [31:0] r_addr,output [15:0] r_tag,
 input r_rsp_valid,output r_rsp_ready,input [255:0] r_rsp_data,input [15:0] r_rsp_tag,input r_rsp_error,
 output w_valid,input w_ready,output [31:0] w_addr,output [255:0] w_data,output [31:0] w_mask,output [15:0] w_tag,
 input w_rsp_valid,input [15:0] w_rsp_tag,input w_rsp_error,input frontend_idle,
 output [4:0] matrix_cmd_valid,input [4:0] matrix_cmd_ready,output [3:0] matrix_cmd_op[0:4],output [6:0] matrix_cmd_row[0:4],
 output [7:0] matrix_cmd_epoch[0:4],output [3:0] matrix_cmd_version[0:4],output [4:0] matrix_cmd_slot,input [4:0] matrix_input_done,
 output a_valid,input a_ready,output [2:0] a_group,output a_slot,output [2:0] a_block,output [263:0] a_data,
 input [15:0] matrix_valid,output reg [15:0] matrix_ready,input [31:0] matrix_data[0:15],matrix_tag[0:15],input [15:0] matrix_error,
 output [6:0] prefetched_q_row,
 output reg error,output done,output reg [31:0] cycles,output [6:0] rows_issued[0:4]
);
`include "kwt_dedicated_bank_map.svh"

 wire child_reset=rst_n && enable && !error;
 wire [1:0] writable[0:4];
 assign shared_reset_n=child_reset;
 // DMA Q reader and a single-beat scalar X carry share the read command port.
 wire qr_valid,qr_ready,qr_rsp_ready,q_packet_valid,q_packet_ready,q_error,q_packet_block;
 wire [31:0] qr_addr;wire [15:0] qr_tag;wire [263:0] q_packet;wire [6:0] q_packet_row;
 assign prefetched_q_row=q_packet_row;
 kwt_a_dma_rows q_reader(.rows_ready(q_rows_ready),
 .bank_read_valid(q_bank_read_valid),.bank_read_ready(q_bank_read_ready),.bank_read_row(q_bank_row),.bank_read_block(q_bank_block),.bank_read_data(bank_read_data),.clk(clk),.rst_n(rst_n),.enable(enable && !error),.base(q_base),.slot_writable(writable[0]),
  .r_valid(qr_valid),.r_ready(qr_ready),.r_addr(qr_addr),.r_tag(qr_tag),
  .rsp_valid(r_rsp_valid && !r_rsp_tag[15]),.rsp_ready(qr_rsp_ready),.rsp_data(r_rsp_data),.rsp_tag(r_rsp_tag),.rsp_error(r_rsp_error),
  .m_valid(q_packet_valid),.m_ready(q_packet_ready),.m_data(q_packet),.m_row(q_packet_row),.m_block(q_packet_block),.error(q_error));
 reg [9:0] x_issued;reg x_pending,x_full;reg [255:0] x_carry;reg [2:0] x_word;
 reg [12:0] x_written;
 reg x_allocated,h_allocated,y_allocated,h_ring_taken,h_quant_taken;
 wire xr_valid=enable && !error && x_issued<792 && !x_pending && !x_full;
 wire xr_ready;
 reg read_lock,read_selected,favor_x;
 wire read_select=read_lock?read_selected:(xr_valid && (!qr_valid || favor_x));
 assign r_valid=!error && (read_select?xr_valid:qr_valid);
 assign r_addr=read_select?x_base+(32'(x_issued)<<5):qr_addr;
 assign r_tag=read_select?(16'h8000|{6'b0,x_issued}):qr_tag;
 assign qr_ready=r_ready && !read_select && !error;assign xr_ready=r_ready && read_select && !error;
 assign r_rsp_ready=error || r_rsp_error || (r_rsp_tag[15]?!x_full:qr_rsp_ready);
 // Three physical single-port 16-row rings: X residual, H residual, Y output.
 wire [15:0] x_owned,x_rows,h_owned,h_rows,y_owned,y_rows;
 wire x_alloc_ready,x_write_ready,x_ring_fault,h_alloc_ready,h_write_ready,h_ring_fault,y_alloc_ready,y_write_ready,y_ring_fault;
 wire [6:0] x_write_row=x_written[12:6];
 wire x_alloc_valid=enable && x_write_row<99 && !x_allocated;
 wire x_write_valid=enable && x_full && x_written<6336 && x_allocated;
 wire [31:0] x_write_tag={epoch,version,4'h0,x_write_row,9'b0};
 wire [1:0] residual_rvalid,residual_rready,residual_mvalid,residual_mready,residual_mlast;
 wire [3:0] residual_slot[0:1];wire [31:0] residual_tag[0:1],residual_data[0:1],residual_mtag[0:1];
 kwt_row_ring #(.RING_ROWS(2)) x_ring(.clk(clk),.rst_n(child_reset),
  .alloc_valid(x_alloc_valid),.alloc_ready(x_alloc_ready),.alloc_slot(x_write_row[3:0]),.alloc_tag(x_write_tag),
  .w_valid(x_write_valid),.w_ready(x_write_ready),.w_slot(x_write_row[3:0]),.w_tag(x_write_tag),.w_data(x_carry[x_word*32+:32]),
  .r_valid(residual_rvalid[0]),.r_ready(residual_rready[0]),.r_slot(residual_slot[0]),.r_tag(residual_tag[0]),
  .m_valid(residual_mvalid[0]),.m_ready(residual_mready[0]),.m_data(residual_data[0]),.m_tag(residual_mtag[0]),.m_slot(),.m_last(residual_mlast[0]),
  .owned_rows(x_owned),.full_rows(x_rows),.reserved(),.fault(x_ring_fault));
 // Two scalar matrix consumers restore global column order from per-core FIFOs.
 reg [6:0] c_row,wo_row,ff2_row;reg [5:0] c_column,wo_column,ff2_column;
 wire [3:0] c_core=4'd2+{3'b0,c_column[0]},wo_core=4'd4+{3'b0,wo_column[0]},ff2_core=4'd11+4'(ff2_column%5);
 wire c_ready;wire [1:0] post_ready,post_error,ln_valid,ln_ready,ln_last;
 wire [31:0] ln_data[0:1],ln_tag[0:1];wire [5:0] ln_column[0:1];
 wire [1:0] post_bias_ready;wire [15:0] bias_adds[0:1],residual_adds[0:1];
 generate for(genvar n=0;n<2;n=n+1)begin: residual_paths
  localparam IS_SECOND=(n!=0);
  wire [3:0] core=IS_SECOND?ff2_core:wo_core;
  wire [6:0] row=IS_SECOND?ff2_row:wo_row;
  wire [5:0] column=IS_SECOND?ff2_column:wo_column;
  wire bad_tag=matrix_tag[core]!={epoch,version,4'(IS_SECOND?8:6),row,2'b0,column,1'b0};
  kwt_residual_ln #(.OP(IS_SECOND?8:6),.FEEDBACK_DEPTH(8) /* +384 bits, leased from removed Q writer carry512 */) path(.norm_ready(step_ln_loaded[n]),.clk(clk),.rst_n(rst_n),.enable(enable && step_bias_loaded[n==0?0:2] && !error),.epoch(epoch),.version(version),
   .bias_valid(bias_valid[0] && bias_kind==(IS_SECOND?2:0)),.bias_ready(post_bias_ready[n]),.bias_index(bias_index[0][5:0]),.bias_data(bias_data[0]),
   .p_valid(p_valid[n]),.p_ready(p_ready[n]),.p_index(p_index[n]),.p_data(p_data[n]),.p_last(p_last[n]),
   .s_valid(enable && row<99 && matrix_valid[core]),.s_ready(post_ready[n]),.s_data(matrix_data[core]),.s_row(row),.s_column(column),.s_error(matrix_error[core] || bad_tag),
   .r_valid(residual_rvalid[n]),.r_ready(residual_rready[n]),.r_slot(residual_slot[n]),.r_tag(residual_tag[n]),
   .r_m_valid(residual_mvalid[n]),.r_m_ready(residual_mready[n]),.r_m_data(residual_data[n]),.r_m_tag(residual_mtag[n]),.r_m_last(residual_mlast[n]),
   .m_valid(ln_valid[n]),.m_ready(ln_ready[n]),.m_data(ln_data[n]),.m_tag(ln_tag[n]),.m_column(ln_column[n]),.m_last(ln_last[n]),.error(post_error[n]),.bias_adds(bias_adds[n]),.residual_adds(residual_adds[n]));
 end endgenerate
 // C and H each use one global quantizer. H is atomically forked to its ring.
 wire [1:0] quant_packet_valid,quant_packet_ready,quant_error;
 wire [263:0] quant_packet[0:1];wire [31:0] quant_packet_tag[0:1];wire [1:0] quant_input_ready;
 wire [6:0] h_write_row=ln_tag[0][15:9],y_write_row=ln_tag[1][15:9];
 wire [31:0] h_write_tag={epoch,version,4'h0,h_write_row,9'b0},y_write_tag={epoch,version,4'h0,y_write_row,9'b0};
 wire h_alloc_valid=enable && ln_valid[0] && !h_allocated;
 wire h_write_valid=enable && ln_valid[0] && h_allocated && !h_ring_taken;
 assign ln_ready[0]=h_allocated && (h_ring_taken || h_write_ready) && (h_quant_taken || quant_input_ready[1]);
 wire h_quant_valid=ln_valid[0] && h_allocated && !h_quant_taken;
 `include "kwt_pipeline_h_store.svh"
 kwt_leased_h_ring_dual #(.RING_ROWS(16)) h_ring(
 .payload_rvalid(hpr_valid),.payload_rready(hpr_ready),.payload_raddress(hpr_address),.payload_rdata(hpr_data),
 .payload_wvalid(hpw_valid),.payload_wready(hpw_ready),.payload_waddress(hpw_address),.payload_wdata(hpw_data),
 .clk(clk),.rst_n(child_reset),
  .alloc_valid(h_alloc_valid),.alloc_ready(h_alloc_ready),.alloc_slot(h_write_row[3:0]),.alloc_tag(h_write_tag),
  .w_valid(h_write_valid),.w_ready(h_write_ready),.w_slot(h_write_row[3:0]),.w_tag(h_write_tag),.w_data(ln_data[0]),
  .r_valid(residual_rvalid[1]),.r_ready(residual_rready[1]),.r_slot(residual_slot[1]),.r_tag(residual_tag[1]),
  .m_valid(residual_mvalid[1]),.m_ready(residual_mready[1]),.m_data(residual_data[1]),.m_tag(residual_mtag[1]),.m_slot(),.m_last(residual_mlast[1]),
  .owned_rows(h_owned),.full_rows(h_rows),.reserved(),.fault(h_ring_fault));
 assign c_ready=quant_input_ready[0];
 assign shared_s_data_hi[0]=0;assign shared_s_data_hi[1]=0;
 // QK -> score rows -> Softmax/P. FFN1 -> bias/GELU -> two more quantizers.
 wire [31:0] score_data[0:1],score_tag[0:1];wire [1:0] score_ready;
 assign score_data[0]=matrix_data[0];assign score_data[1]=matrix_data[1];assign score_tag[0]=matrix_tag[0];assign score_tag[1]=matrix_tag[1];
 wire p_packet_valid,p_packet_ready,score_error;wire [263:0] p_packet;wire [6:0] p_packet_row;wire [1:0] p_packet_block;
 kwt_score_softmax score(.lease_rvalid(hscore_rvalid),.lease_rbank(hscore_rbank),.lease_raddress(hscore_raddress),.lease_rready(hscore_rready),.lease_rdata(hscore_rdata),.lease_wvalid(hscore_wvalid),.lease_wbank(hscore_wbank),.lease_waddress(hscore_waddress),.lease_wdata(hscore_wdata),.lease_wready(hscore_wready),.lease_tail_wvalid(htail_wvalid),.lease_tail_index(htail_index),.lease_tail_wdata(htail_wdata),.lease_tail_ready(htail_ready),.lease_tail_data(htail_data),.clk(clk),.rst_n(child_reset),.power_reset_n(power_reset_n),.epoch(epoch),.version(version),
  .s_valid(matrix_valid[1:0]),.s_ready(score_ready),.s_data(score_data),.s_tag(score_tag),.s_error(matrix_error[1:0]),
  .m_valid(p_packet_valid),.m_ready(p_packet_ready),.m_data(p_packet),.m_row(p_packet_row),.m_block(p_packet_block),.error(score_error),.rows_retired());
 wire [31:0] ff_data[0:4],ff_tag[0:4];wire [4:0] ff_ready;wire [1:0] ff_bias_ready,ff_packet_valid,ff_packet_ready;
 wire [263:0] ff_packet[0:1];wire [31:0] ff_packet_tag[0:1];wire ff_error;
 `KWT_Q_DECLARE(ffq)
 generate for(genvar f=0;f<5;f=f+1)begin: ff_inputs
  assign ff_data[f]=matrix_data[f+6];assign ff_tag[f]=matrix_tag[f+6];
 end
 for(genvar q=0;q<2;q=q+1)begin: ff_quant_routing
  assign shared_cmd_valid[q+2]=ffq_cmd_valid[q];assign ffq_cmd_ready[q]=shared_cmd_ready[q+2];
  assign shared_cmd_length[q+2]=ffq_cmd_length[q];assign shared_cmd_tag[q+2]=ffq_cmd_tag[q];
  assign shared_s_valid[q+2]=ffq_s_valid[q];assign ffq_s_ready[q]=shared_s_ready[q+2];assign shared_s_data[q+2]=ffq_s_data[q];assign shared_s_data_hi[q+2]=ffq_s_data_hi[q];assign shared_s_last[q+2]=ffq_s_last[q];
  assign ffq_m_valid[q]=shared_m_valid[q+2];assign shared_m_ready[q+2]=ffq_m_ready[q];assign ffq_m_data[q]=shared_m_data[q+2];assign ffq_m_tag[q]=shared_m_tag[q+2];
  assign ffq_status_valid[q]=shared_status_valid[q+2];assign shared_status_ready[q+2]=ffq_status_ready[q];assign ffq_status_code[q]=shared_status_code[q+2];assign ffq_status_tag[q]=shared_status_tag[q+2];
 end endgenerate
 wire [6:0] ff_raw_rows_retired;
 kwt_ffn_gelu_tile ffn(.raw_rows_retired(ff_raw_rows_retired),.lease_rvalid(hff_rvalid),.lease_rbank(hff_rbank),.lease_raddress(hff_raddress),.lease_rready(hff_rready),.lease_rdata(hff_rdata),.lease_wvalid(hff_wvalid),.lease_wbank(hff_wbank),.lease_waddress(hff_waddress),.lease_wdata(hff_wdata),.lease_wready(hff_wready),.tile_active(ff_run),.row_base(ff_group_base),.row_limit(ff_group_end),.tile_index(ff_tile),.tile_done(ff_tile_done),`KWT_Q_CONNECT(ffq)
  .clk(clk),.rst_n(rst_n),.enable(enable && step_bias_loaded[1] && !error),.epoch(epoch),.version(version),
  .bias_valid(bias_valid & {2{bias_kind==1}}),.bias_ready(ff_bias_ready),.bias_index(bias_index),.bias_data(bias_data),
  .s_valid(matrix_valid[10:6] & {5{ff_run}}),.s_ready(ff_ready),.s_data(ff_data),.s_tag(ff_tag),.s_error(matrix_error[10:6]),
  .m_valid(ff_packet_valid),.m_ready(ff_packet_ready),.m_data(ff_packet),.m_tag(ff_packet_tag),.error(ff_error),.gelu_words());
 always @(*)bias_ready=bias_kind==1?ff_bias_ready:{1'b0,post_bias_ready[bias_kind==2]};
 // Eligible-only arbitration avoids a Q prefetch head blocking P/G needed to
 // release the active matrix groups. Downstream packets receive priority.
wire control_error;wire [5:0] packet_valid;
 reg [5:0] packet_ready;wire [2:0] packet_group[0:5],packet_block[0:5];wire [6:0] packet_row[0:5];wire [263:0] packet_data[0:5];
 assign packet_valid={3'b0,read_packet_valid,(p_packet_valid && pc_bypass),q_packet_valid};
 assign packet_group[0]=0;assign packet_group[1]=1;assign packet_group[2]=read_packet_group;
 assign packet_row[0]=q_packet_row;assign packet_block[0]={2'b0,q_packet_block};assign packet_data[0]=q_packet;
 assign packet_row[1]=p_packet_row;assign packet_block[1]={1'b0,p_packet_block};assign packet_data[1]=p_packet;
 assign packet_row[2]=read_packet_row;assign packet_block[2]=read_packet_block;assign packet_data[2]=read_packet_data;
 generate for(genvar pi=3;pi<6;pi=pi+1)begin assign packet_group[pi]=0;assign packet_row[pi]=0;assign packet_block[pi]=0;assign packet_data[pi]=0;end endgenerate
 reg packet_selected_valid;reg [2:0] packet_select;wire packet_selected_ready;
 always @(*)begin
  packet_select=0;packet_selected_valid=0;
  for(integer i=0;i<6;i=i+1)if(packet_valid[i] && (packet_group[i]!=1 || allow_probability_storage) && writable[packet_group[i]][packet_row[i][0]])begin packet_select=3'(i);packet_selected_valid=1;end

 end
 always @(*)begin
  packet_ready=0;
  if(packet_selected_valid)packet_ready[packet_select]=packet_selected_ready;
 end
 assign q_packet_ready=packet_ready[0];assign p_packet_ready=pc_bypass?packet_ready[1]:(pc_select && bank_write_ready);assign read_packet_ready=packet_ready[2];
 reg [7:0] qk_wait;wire [4:0] allow_command;
 assign allow_command={(backend_mode && w2_loaded[0]),(backend_mode && ff_run && rows_issued[3]<ff_group_end && !ff_inputs_done),(backend_mode && wo_loaded),!backend_mode,(!backend_mode && qk_wait==0)};
 kwt_a_row_control operands(.ff_restart(ff_restart),.ff_row_base(ff_group_base),.active_rows(running_rows),.clk(clk),.rst_n(child_reset),.epoch(epoch),.version(version),
  .p_valid(packet_selected_valid),.p_ready(packet_selected_ready),.p_group(packet_group[packet_select]),.p_row(packet_row[packet_select]),.p_block(packet_block[packet_select]),.p_data(packet_data[packet_select]),
  .a_valid(a_valid),.a_ready(a_ready),.a_group(a_group),.a_slot(a_slot),.a_block(a_block),.a_data(a_data),
  .cmd_valid(matrix_cmd_valid),.cmd_ready(matrix_cmd_ready),.cmd_op(matrix_cmd_op),.cmd_row(matrix_cmd_row),.cmd_epoch(matrix_cmd_epoch),.cmd_version(matrix_cmd_version),.cmd_slot(matrix_cmd_slot),
  .input_done(matrix_input_done),.allow_command(allow_command),.error(control_error),.rows_issued(rows_issued),.slot_writable(writable));
 // LN2 output enters the Y ring before serialization into 32-byte writes.
 wire y_alloc_valid=enable && ln_valid[1] && !y_allocated;
 wire y_write_valid=enable && ln_valid[1] && y_allocated;
 assign ln_ready[1]=y_allocated && y_write_ready;
 reg [6:0] y_read_row;reg [5:0] y_read_column;
 wire yr_valid=enable && y_read_row<99 && y_rows[y_read_row[3:0]];
 wire yr_ready,ym_valid,ym_ready,ym_last;
 wire [31:0] ym_data,ym_tag;
 kwt_row_ring_y #(.WRITE_PRIORITY(1)) y_ring(.vy_read_en(vy_read_en),.vy_write_en(vy_write_en),.vy_read_address(vy_read_address),.vy_write_address(vy_write_address),.vy_write_data(vy_write_data),.vy_read_data(vy_read_data),.clk(clk),.rst_n(child_reset),
  .alloc_valid(y_alloc_valid),.alloc_ready(y_alloc_ready),.alloc_slot(y_write_row[3:0]),.alloc_tag(y_write_tag),
  .w_valid(y_write_valid),.w_ready(y_write_ready),.w_slot(y_write_row[3:0]),.w_tag(y_write_tag),.w_data(ln_data[1]),
  .r_valid(yr_valid),.r_ready(yr_ready),.r_slot(y_read_row[3:0]),.r_tag({epoch,version,4'h0,y_read_row,9'b0}),
  .m_valid(ym_valid),.m_ready(ym_ready),.m_data(ym_data),.m_tag(ym_tag),.m_slot(),.m_last(ym_last),.owned_rows(y_owned),.full_rows(y_rows),.reserved(),.fault(y_ring_fault));
 reg write_full;reg [255:0] write_carry;reg [2:0] write_word;reg [9:0] write_issued,write_acked;
 assign ym_ready=!write_full || w_ready;
 assign w_valid=enable && write_full && !error;assign w_addr=y_base+(32'(write_issued)<<5);assign w_tag={6'b0,write_issued};assign w_data=write_carry;assign w_mask=32'hffffffff;
 assign done=enable && !error && write_acked==792 && frontend_idle && ff_all_done && ff_tile_done && h_phase_done && !weight_pending && !read_pending && !read_full;
 `include "kwt_pipeline_backend_main.svh"
 always @(*)begin
  matrix_ready=0;
  if(enable && !error)begin
   matrix_ready[1:0]=score_ready;matrix_ready[10:6]=ff_ready & {5{step_bias_loaded[1] && ff_run}};
   if(c_row<99)matrix_ready[c_core]=c_ready;
   if(wo_row<99)matrix_ready[wo_core]=post_ready[0];
   if(ff2_row<99)matrix_ready[ff2_core]=post_ready[1];
  end
 end
 reg payload_reset_seen;
 always @(posedge clk or negedge power_reset_n)
  if(!power_reset_n)payload_reset_seen<=1'b0;
  else payload_reset_seen<=!child_reset;
 wire payload_clear=!power_reset_n || (!child_reset && !payload_reset_seen);
 wire payload_x_take=child_reset && r_rsp_valid && r_rsp_ready && r_rsp_tag[15];
 wire payload_write_take=child_reset && ym_valid && ym_ready;
 wire payload_x_clock;
 GENERIC_CLOCKGATE_RVT payload_x_gate(.CK(clk),.E(payload_clear || payload_x_take),.SE(1'b0),.ECK(payload_x_clock));
 always @(posedge payload_x_clock)
  if(!child_reset)x_carry<=0;
  else x_carry<=r_rsp_data;
 for(genvar word_idx=0;word_idx<8;word_idx++)begin:payload_words
  wire payload_clock;
  GENERIC_CLOCKGATE_RVT word_gate(.CK(clk),.E(payload_clear || (payload_write_take && write_word==word_idx)),
    .SE(1'b0),.ECK(payload_clock));
  always @(posedge payload_clock)
   if(!child_reset)write_carry[word_idx*32+:32]<=0;
   else write_carry[word_idx*32+:32]<=ym_data;
 end
 always @(posedge clk)begin
  if(!rst_n)error<=0;
  else if(backend_weight_error || q_error || score_error || control_error || ff_error || (|post_error) || (|quant_error) || x_ring_fault || h_ring_fault || y_ring_fault ||
   (r_rsp_valid && r_rsp_error) || (w_rsp_valid && (w_rsp_error || w_rsp_tag!={6'b0,write_acked})))error<=1;
  if(!child_reset)begin
   cycles<=0;x_issued<=0;x_pending<=0;x_full<=0;x_word<=0;x_written<=0;
   x_allocated<=0;h_allocated<=0;y_allocated<=0;h_ring_taken<=0;h_quant_taken<=0;
   read_lock<=0;read_selected<=0;favor_x<=0;c_row<=0;c_column<=0;wo_row<=0;wo_column<=0;ff2_row<=0;ff2_column<=0;qk_wait<=0;
   y_read_row<=0;y_read_column<=0;write_full<=0;write_word<=0;write_issued<=0;write_acked<=0;
  end else begin
   if(!done)cycles<=cycles+1'b1;
   if(x_alloc_valid && x_alloc_ready)x_allocated<=1;
   if(h_alloc_valid && h_alloc_ready)h_allocated<=1;
   if(y_alloc_valid && y_alloc_ready)y_allocated<=1;
   if(ln_valid[0] && ln_ready[0])begin h_ring_taken<=0;h_quant_taken<=0;end
   else begin
    if(h_write_valid && h_write_ready)h_ring_taken<=1;
    if(h_quant_valid && quant_input_ready[1])h_quant_taken<=1;
   end
   if(ln_valid[0] && ln_ready[0] && ln_last[0])h_allocated<=0;
   if(y_write_valid && y_write_ready && ln_last[1])y_allocated<=0;
   if(r_valid && !r_ready)begin read_lock<=1;read_selected<=read_select;end
   if(r_valid && r_ready)begin read_lock<=0;favor_x<=!read_select;end
   if(xr_valid && xr_ready)begin x_issued<=x_issued+1'b1;x_pending<=1;end
   if(r_rsp_valid && r_rsp_ready && r_rsp_tag[15])begin
    if(!x_pending || r_rsp_tag!=(16'h8000|{6'b0,(x_issued-10'b1)}))error<=1;
    x_pending<=0;x_full<=1;x_word<=0;
   end
   if(x_write_valid && x_write_ready)begin
    x_written<=x_written+1'b1;x_word<=x_word+1'b1;if(x_word==7)x_full<=0;
    if(x_written[5:0]==63)x_allocated<=0;
   end
   if(c_row<99 && matrix_valid[c_core] && c_ready)begin
    if(c_column==63)begin c_row<=c_row+1'b1;c_column<=0;end else c_column<=c_column+1'b1;
   end
   if(wo_row<99 && matrix_valid[wo_core] && post_ready[0])begin
    if(wo_column==63)begin wo_row<=wo_row+1'b1;wo_column<=0;end else wo_column<=wo_column+1'b1;
   end
   if(ff2_row<99 && matrix_valid[ff2_core] && post_ready[1])begin
    if(ff2_column==63)begin ff2_row<=ff2_row+1'b1;ff2_column<=0;end else ff2_column<=ff2_column+1'b1;
   end
   if(qk_wait!=0)qk_wait<=qk_wait-1'b1;
   if(matrix_cmd_valid[0] && matrix_cmd_ready[0])qk_wait<=0;
   if(yr_valid && yr_ready)begin
    if(y_read_column==63)begin y_read_column<=0;y_read_row<=y_read_row+1'b1;end else y_read_column<=y_read_column+1'b1;
   end
   if(w_valid && w_ready)begin write_full<=0;write_issued<=write_issued+1'b1;end
   if(ym_valid && ym_ready)begin
    write_word<=write_word+1'b1;
    if(write_word==7)write_full<=1;
   end
   if(w_rsp_valid)write_acked<=write_acked+1'b1;
  end
 end
endmodule
