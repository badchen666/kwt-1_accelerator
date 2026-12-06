`include "kwt_quant4_links.svh"
`ifdef KWT_S0
`include "kwt_shared_quant.svh"
`endif
`ifdef KWT_V1
`include "kwt_v1_quant.svh"
`endif
`ifdef KWT_V1_S_LOAN
`include "kwt_loan_quant.svh"
`endif
// One cold shared-SRAM layer: XQ -> Q/K/V -> phase-B parameters -> complete
// concurrent Transformer pipeline -> final Y write acknowledgement. Exactly
// one matrix (16 cores), one eight-credit DMA frontend and four quantizers.
module kwt_h16_layer(
 output x_dma_valid,input x_dma_ready,output [31:0] x_dma_addr,
 input x_dma_rsp_valid,output x_dma_rsp_ready,input [255:0] x_dma_rsp_data,input x_dma_rsp_error,
 input clk,rst_n,start_valid,output start_ready,input [31:0] start_input,start_output,start_parameters,
 input [15:0] start_tag,input start_cold_layer,cancel,output busy,output reg done,output reg [7:0] error,
 output dma_valid,input dma_ready,output dma_read,output [31:0] dma_addr,
 output [255:0] dma_wdata,output [31:0] dma_wmask,
 input dma_rsp_valid,output dma_rsp_ready,input [255:0] dma_rsp_data,input dma_rsp_error,
 output reg [31:0] cycles,stage_a_cycles,output [31:0] stage_b_cycles,output [3:0] phase
);
`include "kwt_dedicated_bank_map.svh"


 `KWT_Q_DECLARE(kq)
 wire parallel_qk=1'b0;
 wire [15:0] resident_projection_tiles[0:2];wire [2:0] projection_weights_loaded;wire prefetch_consume_ready;
 wire select_k_weights=parallel_qk && projection_weights_loaded[0] && !projection_weights_loaded[1];
 wire [15:0] q_tiles=projection==2?resident_projection_tiles[1]:projection==3?resident_projection_tiles[2]:resident_projection_tiles[0];
 wire [15:0] k_tiles=resident_projection_tiles[1];
 assign cache_ready=projection==1?(&q_tiles[1:0]):prefetch_consume_ready;
 wire k_weights_ready=&k_tiles[1:0];
 wire k_cmd_valid,k_cmd_ready,k_cmd_slot,k_input_done;
 wire [3:0] k_cmd_op,k_cmd_version;wire [6:0] k_cmd_row;wire [7:0] k_cmd_epoch;
 wire k_a_valid,k_a_ready,k_a_slot;wire [2:0] k_a_block;wire [263:0] k_a_data;
 wire [15:0] k_matrix_valid,k_matrix_ready,k_matrix_error;
 wire [31:0] k_matrix_data[0:15],k_matrix_tag[0:15];
 wire k_read_valid,k_read_ready,k_read_block;wire [6:0] k_read_row;
 wire k_source_ready,k_raw_ready,k_source_done,k_raw_done,k_source_busy,k_raw_busy;
 wire [7:0] k_source_error,k_raw_error;
 reg k_started,q_finished,k_finished,k_source_finished,k_raw_finished;
 reg [7:0] k_outputs;reg favor_k_read,favor_k_a;
 wire k_start=1'b0;
 wire [31:0] k_extra[0:1],k_quad_data[0:3];
 assign k_quad_data[0]=k_o_data[0];assign k_quad_data[1]=k_o_data[1];
 assign k_quad_data[2]=k_extra[0];assign k_quad_data[3]=k_extra[1];
 wire k_o_valid,k_o_ready;wire [31:0] k_o_data[0:1];wire [6:0] k_o_row;wire [5:0] k_o_column[0:1];
 wire [1:0] k_packet_valid;reg [1:0] k_packet_ready;
 wire [263:0] k_packet_data[0:1];wire [31:0] k_packet_tag[0:1];
 wire k_output_selected=k_outputs[0];
 wire k_b_valid=parallel_qk && k_outputs<198 && k_packet_valid[k_output_selected];
 wire k_b_ready;wire [263:0] k_b_data=k_packet_data[k_output_selected];
 wire [3:0] k_b_bank={1'b0,dm_k_bank(k_outputs)};
 wire [6:0] k_b_address=dm_k_addr(k_outputs);
 wire k_output_bad=k_b_valid && k_packet_tag[k_output_selected]!={tag,4'h2,4'h2,k_outputs};
 wire k_parallel_error=(k_source_error!=0 || k_raw_error!=0 || k_output_bad) && parallel_qk;
 wire k_complete=k_finished || (prep_done && pc_op==2);
 always @* begin k_packet_ready=0;if(k_b_valid && !k_output_bad)k_packet_ready[k_output_selected]=k_b_ready;end
 always @(posedge clk)begin
  if(!reset_clients)begin
   k_started<=0;q_finished<=0;k_finished<=0;k_source_finished<=0;k_raw_finished<=0;k_outputs<=0;favor_k_read<=0;favor_k_a<=0;
  end else begin
   if(k_start)k_started<=1;
   if(prep_done && pc_op==1)q_finished<=1;
   if(k_source_done)k_source_finished<=1;if(k_raw_done)k_raw_finished<=1;
   if(k_complete)k_finished<=1;
   if(preparation.op==2)k_outputs<=preparation.output_block;
   if(k_b_valid && k_b_ready && !k_output_bad)k_outputs<=k_outputs+1'b1;
   if((resident_read_valid && resident_read_ready) || (k_read_valid && k_read_ready))favor_k_read<=resident_read_valid && resident_read_ready;
   if((pa_valid && pa_ready) || (k_a_valid && k_a_ready))favor_k_a<=pa_valid && pa_ready;
  end
 end
 wire select_k_read=k_read_valid && (!resident_read_valid || favor_k_read);
 wire select_k_a=parallel_qk && k_a_valid && (!pa_valid || favor_k_a);
 wire [6:0] selected_xq_row=select_k_read?k_read_row:resident_read_row;
 wire selected_xq_block=select_k_read?k_read_block:resident_read_block;
 reg [391:0] reused_xq_pack_payload;
 wire q_quad_write;wire [127:0] q_quad_wdata;
 wire k_hold_write,k_pair_write;wire [263:0] k_hold_wdata;wire [127:0] k_pair_wdata;
 always @(posedge clk)begin
  if(k_hold_write)reused_xq_pack_payload[263:0]<=k_hold_wdata;
  if(k_pair_write)reused_xq_pack_payload[391:264]<=k_pair_wdata;
  else if(q_quad_write)reused_xq_pack_payload[391:264]<=q_quad_wdata;
 end
 kwt_k_project_rows k_rows(.o_data_extra(k_extra),.reused_hold_data(reused_xq_pack_payload[263:0]),.reused_hold_write(k_hold_write),.reused_hold_wdata(k_hold_wdata),.resident_blocks_ready(x_resident_index),
  .resident_read_valid(k_read_valid),.resident_read_ready(k_read_ready),.resident_read_row(k_read_row),.resident_read_block(k_read_block),.resident_read_data(ap_cache_data),
  .matrix_cmd_column_base(),.clk(clk),.rst_n(reset_clients),.start_valid(k_start),.start_ready(k_source_ready),
  .start_input(32'ha0030000),.start_op(4'd2),.start_tag(tag),.cancel(cancel),.busy(k_source_busy),.done(k_source_done),.error(k_source_error),
  .r_valid(),.r_ready(1'b0),.r_addr(),.r_tag(),.r_rsp_valid(1'b0),.r_rsp_ready(),.r_rsp_data(256'b0),.r_rsp_tag(16'b0),.r_rsp_error(1'b0),
  .matrix_cmd_valid(k_cmd_valid),.matrix_cmd_ready(k_cmd_ready),.matrix_cmd_op(k_cmd_op),.matrix_cmd_row(k_cmd_row),
  .matrix_cmd_epoch(k_cmd_epoch),.matrix_cmd_version(k_cmd_version),.matrix_cmd_slot(k_cmd_slot),.matrix_input_done(k_input_done),
  .a_valid(k_a_valid),.a_ready(k_a_ready),.a_slot(k_a_slot),.a_block(k_a_block),.a_data(k_a_data),
  .matrix_valid(k_matrix_valid),.matrix_ready(k_matrix_ready),.matrix_data(k_matrix_data),.matrix_tag(k_matrix_tag),.matrix_error(k_matrix_error),
  .o_valid(k_o_valid),.o_ready(k_o_ready),.o_data(k_o_data),.o_row(k_o_row),.o_column(k_o_column));
 wire [31:0] k_pair_hi[0:1];
 kwt_projection_quad_quant k_quant(.pair_data_hi(k_pair_hi),.reused_pair_data(reused_xq_pack_payload[391:264]),.reused_pair_write(k_pair_write),.reused_pair_wdata(k_pair_wdata),`KWT_Q_CONNECT(kq)
  .clk(clk),.rst_n(reset_clients),.start_valid(k_start),.start_ready(k_raw_ready),.start_tag(tag),.start_op(4'd2),.cancel(cancel),
  .p_valid(k_o_valid),.p_ready(k_o_ready),.p_row(k_o_row),.p_data(k_quad_data),
  .m_valid(k_packet_valid),.m_ready(k_packet_ready),.m_data(k_packet_data),.m_tag(k_packet_tag),.busy(k_raw_busy),.done(k_raw_done),.error(k_raw_error));


 reg [6:0] q_rows_committed;reg [1:0] next_a_owner;
 wire [1:0] qk_matrix_valid,qk_matrix_error;wire [31:0] qk_matrix_data[0:1],qk_matrix_tag[0:1];
 wire [15:0] main_input_valid,main_input_error;wire [31:0] main_input_data[0:15],main_input_tag[0:15];
 generate for(genvar v=0;v<16;v=v+1)begin: overlap_main_results
  assign main_input_valid[v]=v<2?qk_matrix_valid[v%2]:!owner_p && matrix_valid[v];
  assign main_input_error[v]=v<2?qk_matrix_error[v%2]:matrix_error[v];
  assign main_input_data[v]=v<2?qk_matrix_data[v%2]:matrix_data[v];
  assign main_input_tag[v]=v<2?qk_matrix_tag[v%2]:matrix_tag[v];
 end endgenerate
 always @(posedge clk)begin
  if(!reset_clients)q_rows_committed<=0;
  else if(preparation.op==1)q_rows_committed<=preparation.output_block[7:1];
 end
 reg [1:0] a_owner;reg a_found;integer a_candidate;
 always @* begin
  a_owner=0;a_found=0;a_candidate=0;
  for(integer rank=0;rank<3;rank=rank+1)begin
   a_candidate=(int'(next_a_owner)+rank)%3;
   if(!a_found && ((a_candidate==0 && owner_p && pa_valid) || (a_candidate==1 && parallel_qk && k_a_valid) || (a_candidate==2 && phase_b_active && ma_valid)))begin a_owner=2'(a_candidate);a_found=1;end
  end
 end
 always @(posedge clk)begin
  if(!reset_clients)next_a_owner<=0;
  else if(a_found && a_ready)next_a_owner<=a_owner==2?0:a_owner+1'b1;
 end
 wire [2:0] mapped_main_a_group=ma_group==0?3'd1:ma_group==1?3'd0:ma_group;


 wire main_bank_read_valid,main_bank_read_ready,main_bank_write_valid,main_bank_write_ready;
 wire [2:0] main_bank_read_bank,main_bank_write_bank;wire [6:0] main_bank_read_address,main_bank_write_address;wire [263:0] main_bank_write_data;
 wire pipeline_backend_mode;wire backend_hold_write;wire [263:0] backend_hold_data,backend_hold_wdata;
 wire backend_weight_valid,backend_weight_ready,backend_weight_block,backend_weight_done;wire [3:0] backend_weight_op;
 wire [7:0] backend_weight_column,backend_column_base,backend_column_count;wire [31:0] backend_weight_tag,backend_weight_done_tag;
 reg [1:0] matrix_read_owner,next_matrix_read_owner;reg matrix_read_found;integer mr_candidate;
 always @* begin
  matrix_read_owner=0;matrix_read_found=0;mr_candidate=0;
  for(integer rank=0;rank<3;rank=rank+1)begin
   mr_candidate=(int'(next_matrix_read_owner)+rank)%3;
   if(!matrix_read_found && ((mr_candidate==0 && resident_read_valid) || (mr_candidate==1 && k_read_valid) || (mr_candidate==2 && main_bank_read_valid)))begin
    matrix_read_found=1;matrix_read_owner=2'(mr_candidate);
   end
  end
 end
 always @(posedge clk)begin
  if(!reset_clients)next_matrix_read_owner<=0;
  else if(matrix_read_found && ap_cache_ready)next_matrix_read_owner<=matrix_read_owner==2?0:matrix_read_owner+1'b1;
 end

 wire phase_b_active;reg main_started,v_done,params_started,params_done;
 reg streaming_q_started;
 reg cold_first_layer;
 wire bcr_idle,bcr_fault,bcr_recovery_ready;
 wire vy_owner=v_done;
 wire vy_read_en,vy_write_en;
 wire [9:0] vy_read_address,vy_write_address;
 wire [31:0] vy_write_data,vy_read_data;
`ifndef SYNTHESIS
 always @(posedge clk)if(reset_clients && (vy_read_en || vy_write_en) && !v_done)
  $fatal(1,"Y access before V bank ownership transferred");
`endif

 localparam IDLE=0,XSTART=1,XRUN=2,PSTART=3,PRUN=4,LSTART=5,LRUN=6,MAIN=7,FAIL=8,EARLY=9,QDRAIN=10,VSTART=11,VRUN=12,VRETURN=13;
`ifdef KWT_V1_S_LOAN
 wire loan_normal_ready,loan_v_ready,loan_borrowed;
 wire [3:0] loan_idle,loan_accept;
 wire loan_request=reset_clients && (state==QDRAIN || state==VSTART || state==VRUN);
`else
 wire loan_normal_ready=1'b1,loan_v_ready=1'b1;
`endif
 reg [3:0] state;
 assign phase_b_active=main_started && busy && state!=FAIL;reg [31:0] input_base,output_base,parameter_base;reg [15:0] tag;reg [3:0] projection;
 reg [31:0] saved_stage_b;wire [31:0] main_cycles;
 assign stage_b_cycles=phase_b_active?main_cycles:saved_stage_b;
 assign phase=state;assign busy=state!=IDLE;assign start_ready=state==IDLE && bcr_recovery_ready && loan_normal_ready;
 wire reset_clients=rst_n && busy && state!=FAIL && !cancel;
 wire [23:0] published_tiles;
 wire [7:0] weight_tiles_loaded[0:2],weight_tiles_valid[0:2],weight_tiles_release[0:2];
 reg [7:0] weight_tiles_freed[0:2];wire [2:0] first_tile_ready;
 generate for(genvar w=0;w<3;w=w+1)begin: tile_validity
  assign weight_tiles_valid[w]=reset_clients?(weight_tiles_loaded[w] & ~weight_tiles_freed[w]):8'b0;
  assign first_tile_ready[w]=weight_tiles_loaded[w][0];
  always @(posedge clk)begin
   if(!reset_clients)weight_tiles_freed[w]<=0;
   else weight_tiles_freed[w]<=weight_tiles_freed[w] | weight_tiles_release[w];
  end
 end endgenerate
 wire [2:0] step_weight_ready,step_bias_loaded;wire [1:0] step_ln_loaded;
 reg [5:0] matrix_weight_live;reg [2:0] previous_weight_ready;reg [1:0] kv_data_live;
 wire [5:0] matrix_weight_valid=reset_clients?(matrix_weight_live | {first_tile_ready & ~previous_weight_ready,3'b0}):6'b0;
 wire owner_x=state==XSTART || state==XRUN,owner_p=(state==XRUN && streaming_q_started) || state==PSTART || state==PRUN || state==VSTART || state==VRUN || state==VRETURN,owner_l=main_started && busy && state!=FAIL;
 wire [1:0] owner=owner_p?1:owner_l?2:phase_b_active?3:0;
 wire [4:0] crv,crr,crspv,crspr,crspe,cwv,cwr,cwrspv,cwrspe,client_idle;
 wire [31:0] cra[0:4],cwa[0:4],cwm[0:4];wire [15:0] crt[0:4],crspt[0:4],cwt[0:4],cwrspt[0:4];
 wire [255:0] crspd[0:4],cwd[0:4];
 wire frontend_idle,frontend_fault;wire [255:0] shared_rdata;wire [15:0] shared_rtag,shared_wtag;wire shared_rerror,shared_werror;
 wire x_stop,p_stop;wire [7:0] x_error,p_error;wire load_error,main_error,prefetch_error;
 wire stop=state==FAIL || cancel || k_parallel_error || (bcr_fault && busy) || prefetch_error || (owner_x && x_stop) || (owner_p && p_stop) || (owner_l && load_error) || (phase_b_active && main_error);
 wire prefetch_source_complete,parameter_source_complete;
 generate for(genvar i=0;i<5;i=i+1)begin: response_routing
  assign crspd[i]=i==0?x_rsp_data:shared_rdata;assign crspt[i]=i==0?x_rsp_tag:shared_rtag;assign crspe[i]=i==0?x_rsp_error:shared_rerror;
  assign cwrspt[i]=shared_wtag;assign cwrspe[i]=shared_werror;
 end endgenerate
`ifdef KWT_BCR0
 wire [5:0] brv,brr,brspv,brspr,bcwv,bcwr,bcwsv,bclient_idle;
 wire [31:0] bra[0:5],bcwa[0:5],bcwm[0:5];wire [15:0] brt[0:5],bcwt[0:5];wire [255:0] bcwd[0:5];
 wire [2:0] bcr_slot0,bcr_slot1;
 reg bcr_previous_abort;wire bcr_abort_level=cancel || state==FAIL;
 wire bcr_abort_announced=bcr_previous_abort;
 always @(posedge clk)if(!rst_n)bcr_previous_abort<=0;else bcr_previous_abort<=bcr_abort_level;
 wire [1:0] bridge_valid,bridge_ready,bridge_mvalid,bridge_mready,bridge_response,bridge_complete,bridge_client_idle;
 wire [31:0] bridge_address[0:1],bridge_maddress[0:1];
 assign bridge_valid={crv[2],crv[4]};assign bridge_address[0]=cra[4];assign bridge_address[1]=cra[2];
 assign bridge_mready={brr[2],brr[4]};assign bridge_client_idle={bclient_idle[2],bclient_idle[4]};
 assign bridge_response[0]=brspv[4] && (stop || crspr[4]) && shared_rtag[15:8]==8'hdb;
 assign bridge_response[1]=brspv[2] && (stop || crspr[2]) && (shared_rtag[15:13]==0 || shared_rtag[15:13]==3 || shared_rtag[15:13]==5);
 assign bridge_complete[0]=reset_clients && prefetch_source_complete;
 assign bridge_complete[1]=reset_clients && parameter_source_complete;
 kwt_block_slot_bridge block_slots(.clk(clk),.rst_n(rst_n),.enable(busy && state!=FAIL),.cancel(bcr_abort_level && !bcr_previous_abort),
  .producer_quiescent(1'b0),.frontend_idle(frontend_idle),.epoch(tag),.parameter_base(parameter_base),
  .client_valid(bridge_valid),.client_ready(bridge_ready),.client_address(bridge_address),
  .mapped_valid(bridge_mvalid),.mapped_ready(bridge_mready),.mapped_address(bridge_maddress),
  .weight_response(bridge_response),.loading_complete(bridge_complete),.client_idle(bridge_client_idle),
  .control_rvalid(brv[5]),.control_rready(brr[5]),.control_raddr(bra[5]),.control_rtag(brt[5]),
  .control_rsp_valid(brspv[5]),.control_rsp_ready(brspr[5]),.control_rsp_data(shared_rdata),.control_rsp_tag(shared_rtag),.control_rsp_error(shared_rerror),
  .control_wvalid(bcwv[5]),.control_wready(bcwr[5]),.control_waddr(bcwa[5]),.control_wdata(bcwd[5]),.control_wmask(bcwm[5]),.control_wtag(bcwt[5]),
  .control_wrsp_valid(bcwsv[5]),.control_wrsp_tag(shared_wtag),.control_wrsp_error(shared_werror),
  .idle(bcr_idle),.recovery_ready(bcr_recovery_ready),.fault(bcr_fault),.slot0_state(bcr_slot0),.slot1_state(bcr_slot1));
 generate for(genvar c=0;c<5;c=c+1)begin: block_transport
  assign brv[c]=c==4?bridge_mvalid[0]:c==2?bridge_mvalid[1]:crv[c];
  assign bra[c]=c==4?bridge_maddress[0]:c==2?bridge_maddress[1]:cra[c];assign brt[c]=crt[c];
  assign crr[c]=c==4?bridge_ready[0]:c==2?bridge_ready[1]:brr[c];
  assign crspv[c]=brspv[c];assign brspr[c]=crspr[c];assign client_idle[c]=bclient_idle[c];
  assign bcwv[c]=cwv[c];assign bcwa[c]=cwa[c];assign bcwd[c]=cwd[c];assign bcwm[c]=cwm[c];assign bcwt[c]=cwt[c];
  assign cwr[c]=bcwr[c];assign cwrspv[c]=bcwsv[c];
 end endgenerate
 segment_dma #(.N(6),.CONTROL_WRITE_CLIENT(5)) transport(.clk(clk),.rst_n(rst_n),.stop_new(stop),
  .rv(brv),.rr(brr),.ra(bra),.rt(brt),.rsv(brspv),.rsr(brspr),.rsd(shared_rdata),.rst(shared_rtag),.rse(shared_rerror),
  .wv(bcwv),.wr(bcwr),.wa(bcwa),.wd(bcwd),.wm(bcwm),.wt(bcwt),.wsv(bcwsv),.wst(shared_wtag),.wse(shared_werror),
  .client_idle(bclient_idle),.idle(frontend_idle),.fault(frontend_fault),
  .dma_valid(dma_valid),.dma_ready(dma_ready),.dma_read(dma_read),.dma_addr(dma_addr),.dma_wdata(dma_wdata),.dma_wmask(dma_wmask),
  .dma_rsp_valid(dma_rsp_valid),.dma_rsp_ready(dma_rsp_ready),.dma_rsp_data(dma_rsp_data),.dma_rsp_error(dma_rsp_error));
`else
 segment_dma #(.TOTAL_CREDITS(5),.MAX_READS(3)) transport(.clk(clk),.rst_n(rst_n),.stop_new(stop),
  .rv({crv[4:1],1'b0}),.rr(other_rr),.ra(cra),.rt(crt),.rsv(other_rsv),.rsr(crspr),.rsd(shared_rdata),.rst(shared_rtag),.rse(shared_rerror),
  .wv(cwv),.wr(cwr),.wa(cwa),.wd(cwd),.wm(cwm),.wt(cwt),.wsv(cwrspv),.wst(shared_wtag),.wse(shared_werror),
  .client_idle(other_client_idle),.idle(other_idle),.fault(other_fault),
  .dma_valid(dma_valid),.dma_ready(dma_ready),.dma_read(dma_read),.dma_addr(dma_addr),.dma_wdata(dma_wdata),.dma_wmask(dma_wmask),
  .dma_rsp_valid(dma_rsp_valid),.dma_rsp_ready(dma_rsp_ready),.dma_rsp_data(dma_rsp_data),.dma_rsp_error(dma_rsp_error));
 wire [4:0] other_rr,other_rsv,other_client_idle;
 wire other_idle,other_fault,x_idle,x_fault,x_rsp_error;
 wire [255:0] x_rsp_data;wire [15:0] x_rsp_tag;
 assign crr={other_rr[4:1],x_rready};assign crspv={other_rsv[4:1],x_rvalid};
 assign client_idle={other_client_idle[4:1],x_idle};
 assign frontend_idle=other_idle && x_idle;assign frontend_fault=other_fault || x_fault;
 wire x_rready,x_rvalid;
 kwt_x_read_lane x_reads(.clk(clk),.rst_n(rst_n),.stop_new(stop),
 .r_valid(crv[0]),.r_ready(x_rready),.r_addr(cra[0]),.r_tag(crt[0]),
 .rsp_valid(x_rvalid),.rsp_ready(crspr[0]),.rsp_data(x_rsp_data),.rsp_tag(x_rsp_tag),.rsp_error(x_rsp_error),
 .dma_valid(x_dma_valid),.dma_ready(x_dma_ready),.dma_addr(x_dma_addr),.dma_rsp_valid(x_dma_rsp_valid),.dma_rsp_ready(x_dma_rsp_ready),.dma_rsp_data(x_dma_rsp_data),.dma_rsp_error(x_dma_rsp_error),.idle(x_idle),.fault(x_fault));
 assign bcr_idle=1'b1,bcr_fault=1'b0,bcr_recovery_ready=1'b1;
 wire bcr_abort_announced=1'b1;
`endif
 wire cache_take,cache_ready,cache_valid,cache_pop,cache_last;wire [263:0] cache_data;wire [11:0] published;
 wire cache_rvalid,cache_rready,cache_wvalid,cache_wready;wire [3:0] cache_rbank,cache_wbank;wire [6:0] cache_raddr,cache_waddr;wire [263:0] cache_rdata,cache_wdata;
 wire [2:0] weight_slot0,weight_slot1;
 wire [15:0] projection_tiles_valid;
 wire [6:0] published_X_rows;wire [4:0] source_projection_tiles[0:2];
 kwt_segment_prefetch prefetch(.published_X_rows(published_X_rows),.source_projection_tiles(source_projection_tiles),.resident_projection_tiles(resident_projection_tiles),.projection_tiles_valid(projection_tiles_valid),.projection_weights_loaded(projection_weights_loaded),.source_load_complete(prefetch_source_complete),.published_tiles(published_tiles),.clk(clk),.rst_n(rst_n),.enable(busy && state!=FAIL),.cancel(cancel),.epoch(tag),.parameter_base(parameter_base),
  .consume_op(select_k_weights?4'd2:projection),.consume_valid(select_k_weights?1'b1:cache_take),.consume_ready(prefetch_consume_ready),.weight_valid(cache_valid),.weight_ready(cache_pop),.weight_data(cache_data),.weight_last(cache_last),
  .published(published),.fault(prefetch_error),.r_valid(crv[4]),.r_ready(crr[4]),.r_addr(cra[4]),.r_tag(crt[4]),
  .rsp_valid(crspv[4]),.rsp_ready(crspr[4]),.rsp_data(crspd[4]),.rsp_tag(crspt[4]),.rsp_error(crspe[4]),.slot0_state(weight_slot0),.slot1_state(weight_slot1),
  .mem_rvalid(cache_rvalid),.mem_rready(cache_rready),.mem_rbank(cache_rbank),.mem_raddr(cache_raddr),.mem_rdata(cache_rdata),
  .mem_wvalid(cache_wvalid),.mem_wready(cache_wready),.mem_wbank(cache_wbank),.mem_waddr(cache_waddr),.mem_wdata(cache_wdata));
 assign cwv[4]=0;assign cwa[4]=0;assign cwd[4]=0;assign cwm[4]=0;assign cwt[4]=0;
 // Four quantizers have one physical owner at a time. Preparation only uses
 // lanes 0/1; phase B assigns C, H, G-even and G-odd to lanes 0..3.
 `KWT_Q_DECLARE(xq)
 `KWT_Q_DECLARE(pq)
 `KWT_Q4_DECLARE(mq)
 `KWT_Q4_DECLARE(pool)
`ifdef KWT_S0
 wire [3:0] sq_read_request,sq_write_request,sq_read_grant,sq_write_grant,sq_read_fire,sq_write_fire;
`ifdef KWT_V1_S_LOAN
 wire [6:0] sq_read_address[0:3],sq_write_address[0:3];
`else
 wire [5:0] sq_read_address[0:3],sq_write_address[0:3];
`endif
 wire [31:0] sq_write_data[0:3],sq_read_data[0:3];
`ifdef KWT_S1
 localparam QUANT_CROSS_PAIR=1;
`else
 localparam QUANT_CROSS_PAIR=0;
`endif
`ifdef KWT_V1_S_LOAN
 kwt_quant_loan_payload #(.CROSS_PAIR(QUANT_CROSS_PAIR)) shared_quant_payload(.clk(clk),.rst_n(rst_n),.enable(pool_reset_n),
  .request_v(loan_request),.frontend_idle(loan_idle),.borrowed(loan_borrowed),.normal_ready(loan_normal_ready),.v_ready(loan_v_ready),.accept_new(loan_accept),
`else
 kwt_quant_shared_payload #(.CROSS_PAIR(QUANT_CROSS_PAIR)) shared_quant_payload(.clk(clk),.rst_n(pool_reset_n),
`endif
  .read_request(sq_read_request),.write_request(sq_write_request),
  .read_fire(sq_read_fire),.write_fire(sq_write_fire),.read_address(sq_read_address),.write_address(sq_write_address),.write_data(sq_write_data),
  .read_grant(sq_read_grant),.write_grant(sq_write_grant),.read_data(sq_read_data));
`endif
`ifdef KWT_V1
 wire [1:0] v1_cmd_context[0:1],v1_s_context[0:1];wire [4:0] v1_s_index[0:1];
`endif
 assign pool_reset_n=owner_x?xq_reset_n:owner_p?pq_reset_n:phase_b_active?mq_reset_n:1'b0;

 wire streaming_q_owner=owner_p && projection==1;

 generate for(genvar l=0;l<2;l=l+1)begin: k_quant_return
  assign kq_cmd_ready[l]=parallel_qk && !owner_x && pool_cmd_ready[l+2];
  assign kq_s_ready[l]=parallel_qk && !owner_x && pool_s_ready[l+2];
  assign kq_m_valid[l]=parallel_qk && !owner_x && pool_m_valid[l+2];assign kq_m_data[l]=pool_m_data[l+2];assign kq_m_tag[l]=pool_m_tag[l+2];
  assign kq_status_valid[l]=parallel_qk && !owner_x && pool_status_valid[l+2];assign kq_status_code[l]=pool_status_code[l+2];assign kq_status_tag[l]=pool_status_tag[l+2];
 end endgenerate
 generate for(genvar l=0;l<2;l=l+1)begin: streaming_quant_return
  assign xq_cmd_ready[l]=owner_x && pool_cmd_ready[l+2];
  assign xq_s_ready[l]=owner_x && pool_s_ready[l+2];
  assign xq_m_valid[l]=owner_x && pool_m_valid[l+2];
  assign xq_m_data[l]=pool_m_data[l+2];assign xq_m_tag[l]=pool_m_tag[l+2];
  assign xq_status_valid[l]=owner_x && pool_status_valid[l+2];
  assign xq_status_code[l]=pool_status_code[l+2];assign xq_status_tag[l]=pool_status_tag[l+2];
  assign pq_cmd_ready[l]=owner_p && (projection==3 || !owner_x) && pool_cmd_ready[projection==3?l:l+2];
  assign pq_s_ready[l]=owner_p && (projection==3 || !owner_x) && pool_s_ready[projection==3?l:l+2];
  assign pq_m_valid[l]=owner_p && (projection==3 || !owner_x) && pool_m_valid[projection==3?l:l+2];
  assign pq_m_data[l]=pool_m_data[projection==3?l:l+2];
  assign pq_m_tag[l]=pool_m_tag[projection==3?l:l+2];
  assign pq_status_valid[l]=owner_p && (projection==3 || !owner_x) && pool_status_valid[projection==3?l:l+2];
  assign pq_status_code[l]=pool_status_code[projection==3?l:l+2];
  assign pq_status_tag[l]=pool_status_tag[projection==3?l:l+2];
 end endgenerate
 generate for(genvar q=0;q<4;q=q+1)begin: quantizers
  wire x_owner=q>=2 && owner_x;
  wire k_owner=q>=2 && parallel_qk && q_finished && !owner_x;
  wire p_owner=owner_p && (projection==3?q<2:(!owner_x && q>=2));
  wire m_owner=phase_b_active && !owner_p && v_done;
  wire lane_reset_n=x_owner?xq_reset_n:k_owner?kq_reset_n:p_owner?pq_reset_n:m_owner?mq_reset_n:1'b0;
  assign pool_cmd_valid[q]=x_owner?xq_cmd_valid[q%2]:k_owner?kq_cmd_valid[q%2]:p_owner?pq_cmd_valid[q%2]:m_owner && mq_cmd_valid[q];
  assign pool_cmd_length[q]=x_owner?xq_cmd_length[q%2]:k_owner?kq_cmd_length[q%2]:p_owner?pq_cmd_length[q%2]:mq_cmd_length[q];
  assign pool_cmd_tag[q]=x_owner?xq_cmd_tag[q%2]:k_owner?kq_cmd_tag[q%2]:p_owner?pq_cmd_tag[q%2]:mq_cmd_tag[q];
  assign pool_s_valid[q]=x_owner?xq_s_valid[q%2]:k_owner?kq_s_valid[q%2]:p_owner?pq_s_valid[q%2]:m_owner && mq_s_valid[q];
  assign pool_s_data[q]=x_owner?xq_s_data[q%2]:k_owner?kq_s_data[q%2]:p_owner?pq_s_data[q%2]:mq_s_data[q];
  assign pool_s_data_hi[q]=x_owner?x_pair_hi[q%2]:k_owner?k_pair_hi[q%2]:p_owner?pq_s_data_hi[q%2]:m_owner?mq_s_data_hi[q]:32'b0;
  assign pool_s_last[q]=x_owner?xq_s_last[q%2]:k_owner?kq_s_last[q%2]:p_owner?pq_s_last[q%2]:mq_s_last[q];
  assign pool_m_ready[q]=x_owner?xq_m_ready[q%2]:k_owner?kq_m_ready[q%2]:p_owner?pq_m_ready[q%2]:m_owner && mq_m_ready[q];
  assign pool_status_ready[q]=x_owner?xq_status_ready[q%2]:k_owner?kq_status_ready[q%2]:p_owner?pq_status_ready[q%2]:m_owner && mq_status_ready[q];
  assign mq_cmd_ready[q]=m_owner && pool_cmd_ready[q];assign mq_s_ready[q]=m_owner && pool_s_ready[q];
  assign mq_m_valid[q]=m_owner && pool_m_valid[q];assign mq_m_data[q]=pool_m_data[q];assign mq_m_tag[q]=pool_m_tag[q];
  assign mq_status_valid[q]=m_owner && pool_status_valid[q];assign mq_status_code[q]=pool_status_code[q];assign mq_status_tag[q]=pool_status_tag[q];
  wire packet_valid,status_valid;wire [263:0] packet_data;wire [31:0] packet_tag,status_tag;wire [1:0] status_code;
  if(q>=2)begin: wide_mode
   round5_pair_quant_wrapper quant(.cmd_pair(x_owner || k_owner || p_owner || m_owner),.s_data_hi(pool_s_data_hi[q]),
   .clk(clk),.rst_n(lane_reset_n),.cmd_valid(pool_cmd_valid[q]),.cmd_ready(pool_cmd_ready[q]),.cmd_length(pool_cmd_length[q]),.cmd_tag(pool_cmd_tag[q]),
   .s_valid(pool_s_valid[q]),.s_ready(pool_s_ready[q]),.s_data(pool_s_data[q]),.s_last(pool_s_last[q]),
   .m_valid(packet_valid),.m_ready(pool_m_ready[q]),.m_data(packet_data),.m_tag(packet_tag),.status_valid(status_valid),.status_ready(pool_status_ready[q]),.status_code(status_code),.status_tag(status_tag));
  end else begin: scalar_mode
`ifdef KWT_V1
   kwt_v1_quant_block quant(.v_mode(owner_p && projection==3),
    .v_cmd_context(v1_cmd_context[q%2]),.v_s_context(v1_s_context[q%2]),.v_s_index(v1_s_index[q%2]),
`else
   kwt_quant_block quant(
`endif
   .clk(clk),.rst_n(lane_reset_n),.cmd_valid(pool_cmd_valid[q]),.cmd_ready(pool_cmd_ready[q]),.cmd_length(pool_cmd_length[q]),.cmd_tag(pool_cmd_tag[q]),
   .s_valid(pool_s_valid[q]),.s_ready(pool_s_ready[q]),.s_data(pool_s_data[q]),.s_last(pool_s_last[q]),
   .m_valid(packet_valid),.m_ready(pool_m_ready[q]),.m_data(packet_data),.m_tag(packet_tag),.status_valid(status_valid),.status_ready(pool_status_ready[q]),.status_code(status_code),.status_tag(status_tag));
  end
  assign pool_m_valid[q]=packet_valid;assign pool_m_data[q]=packet_data;assign pool_m_tag[q]=packet_tag;
  assign pool_status_valid[q]=status_valid;assign pool_status_code[q]=status_code;assign pool_status_tag[q]=status_tag;
 end endgenerate

 wire quant_fork_waiting;
 // X can always commit to its resident bank. The Q fork captures a matching
 // block opportunistically; a stalled Q FIFO must never hold off X writes.
 wire gated_x_resident_valid=x_resident_valid;
 wire x_resident_valid,x_resident_ready;wire [263:0] x_resident_data;wire [7:0] x_resident_index;
 wire resident_read_valid,resident_read_ready,resident_read_block;wire [6:0] resident_read_row;
 wire [263:0] resident_read_data;
 wire ap_cache_ready;wire [263:0] ap_cache_data;
 assign cache_rready=ap_cache_ready;
 // These two clients read the same layer's sole immutable resident XQ.
 // Equal row/block therefore means equal physical bank/address and version.
 wire merge_resident_k=resident_read_valid && k_read_valid && resident_read_row==k_read_row && resident_read_block==k_read_block;
 assign resident_read_ready=ap_cache_ready && matrix_read_found && (matrix_read_owner==0 || (matrix_read_owner==1 && merge_resident_k));
 assign k_read_ready=ap_cache_ready && matrix_read_found && (matrix_read_owner==1 || (matrix_read_owner==0 && merge_resident_k));
 assign main_bank_read_ready=ap_cache_ready && matrix_read_found && matrix_read_owner==2;
 assign cache_rdata=ap_cache_data;assign resident_read_data=ap_cache_data;

 wire x_ready,x_done;
 wire [31:0] x_pair_hi[0:1];
 kwt_x_quant_job x_quant(.pair_data_hi(x_pair_hi),.input_rows_ready(published_X_rows),
  .resident_valid(x_resident_valid),.resident_ready(x_resident_ready),.resident_data(x_resident_data),.resident_index(x_resident_index),`KWT_Q_CONNECT(xq)
  .ext_r_valid(crv[0]),.ext_r_ready(crr[0]),.ext_r_addr(cra[0]),.ext_r_tag(crt[0]),.ext_r_rsp_valid(crspv[0]),.ext_r_rsp_ready(crspr[0]),.ext_r_rsp_data(crspd[0]),.ext_r_rsp_tag(crspt[0]),.ext_r_rsp_error(crspe[0]),
  .ext_w_valid(cwv[0]),.ext_w_ready(cwr[0]),.ext_w_addr(cwa[0]),.ext_w_data(cwd[0]),.ext_w_mask(cwm[0]),.ext_w_tag(cwt[0]),.ext_w_rsp_valid(cwrspv[0]),.ext_w_rsp_tag(cwrspt[0]),.ext_w_rsp_error(cwrspe[0]),.ext_idle(client_idle[0]),.ext_fault(frontend_fault),.ext_stop(x_stop),
  .clk(clk),.rst_n(reset_clients),.start_valid(state==XSTART && published[0]),.start_ready(x_ready),.start_input(input_base),.start_output(32'ha0030000),.start_tag(tag),.cancel(cancel),.busy(),.done(x_done),.error(x_error),
  .dma_valid(),.dma_ready(1'b0),.dma_read(),.dma_addr(),.dma_wdata(),.dma_wmask(),.dma_rsp_valid(1'b0),.dma_rsp_ready(),.dma_rsp_data(256'b0),.dma_rsp_error(1'b0));
 // One physical H16 matrix serves all four phases without losing B payload.
 wire prep_ready,prep_done,prep_matrix_reset,pa_valid,pa_ready,pa_slot,pb_valid,pb_ready,pb_shadow;
 wire [2:0] pa_block;wire [263:0] pa_data,pb_data;wire [3:0] pb_bank;wire [6:0] pb_address;
 wire pc_valid,pc_ready,pc_slot;wire [3:0] pc_op,pc_version;wire [6:0] pc_row;wire [7:0] pc_epoch;wire pc_done;
`ifdef KWT_V0
 wire [5:0] pc_column_base;
`endif
 wire [15:0] matrix_valid,matrix_error,prep_matrix_ready,main_matrix_ready;wire [31:0] matrix_data[0:15],matrix_tag[0:15];wire [31:0] prep_cycles;wire [3:0] prep_phase;
 wire [6:0] V_retired_XQ_rows;
 // The descriptor layer index identifies L00 of each cold task.
 // The X watermark counts committed K32 blocks and the matrix checks later
 // Wq tiles and result credit at each column group.
 wire early_q_start=state==XRUN && cold_first_layer && !streaming_q_started &&
                    !x_done && !cancel && x_resident_index>=2 && (&q_tiles[1:0]) && q_tiles[8];
 wire prep_start=state==PSTART || state==VSTART || early_q_start;
 kwt_projection_prepare preparation(.quad_hold_data(reused_xq_pack_payload[391:264]),.quad_hold_write(q_quad_write),.quad_hold_wdata(q_quad_wdata),.retired_XQ_rows(V_retired_XQ_rows),
 .quant_fork_waiting(quant_fork_waiting),
 .quant_fork_valid(owner_x && x_resident_valid),.quant_fork_commit(owner_x && x_resident_valid && x_resident_ready),
 .quant_fork_index(x_resident_index),.quant_fork_data(x_resident_data),.backend_hold_write(backend_hold_write),.backend_hold_wdata(backend_hold_wdata),.backend_hold_data(backend_hold_data),

 .resident_blocks_ready(x_resident_index),.resident_read_valid(resident_read_valid),.resident_read_ready(resident_read_ready),
 .resident_read_row(resident_read_row),.resident_read_block(resident_read_block),.resident_read_data(resident_read_data),

`ifdef KWT_V1
 .v_cmd_context(v1_cmd_context),.v_s_context(v1_s_context),.v_s_index(v1_s_index),
`endif
`ifdef KWT_V0
 .matrix_cmd_column_base(pc_column_base),
`endif
 .vy_owner(vy_owner),.vy_read_en(vy_read_en),.vy_write_en(vy_write_en),.vy_read_address(vy_read_address),.vy_write_address(vy_write_address),.vy_write_data(vy_write_data),.vy_read_data(vy_read_data),.cache_take(cache_take),.cache_ready(cache_ready),.cache_valid(cache_valid),.cache_pop(cache_pop),.cache_data(cache_data),.cache_last(cache_last),`KWT_Q_CONNECT(pq)
  .clk(clk),.rst_n(reset_clients),.start_valid(prep_start),.start_ready(prep_ready),.start_input(32'ha0030000),.start_weights(parameter_base+32'(projection-1)*4224),.start_output(32'ha0032000),.start_op(projection),.start_tag(tag),.cancel(cancel),.busy(),.done(prep_done),.error(p_error),
  .r_valid(crv[1]),.r_ready(crr[1]),.r_addr(cra[1]),.r_tag(crt[1]),.r_rsp_valid(crspv[1]),.r_rsp_ready(crspr[1]),.r_rsp_data(crspd[1]),.r_rsp_tag(crspt[1]),.r_rsp_error(crspe[1]),
  .w_valid(cwv[1]),.w_ready(cwr[1]),.w_addr(cwa[1]),.w_data(cwd[1]),.w_mask(cwm[1]),.w_tag(cwt[1]),.w_rsp_valid(cwrspv[1]),.w_rsp_ready(),.w_rsp_tag(cwrspt[1]),.w_rsp_error(cwrspe[1]),.frontend_idle(client_idle[1]),.stop_new(p_stop),
  .matrix_reset_n(prep_matrix_reset),.matrix_cmd_valid(pc_valid),.matrix_cmd_ready(pc_ready),.matrix_cmd_op(pc_op),.matrix_cmd_row(pc_row),.matrix_cmd_epoch(pc_epoch),.matrix_cmd_version(pc_version),.matrix_cmd_slot(pc_slot),.matrix_input_done(pc_done),
  .a_valid(pa_valid),.a_ready(pa_ready),.a_slot(pa_slot),.a_block(pa_block),.a_data(pa_data),.b_valid(pb_valid),.b_ready(pb_ready),.b_bank(pb_bank),.b_address(pb_address),.b_data(pb_data),.b_shadow(pb_shadow),
  .matrix_valid(matrix_valid),.matrix_ready(prep_matrix_ready),.matrix_data(matrix_data),.matrix_tag(matrix_tag),.matrix_error(matrix_error),.compute_cycles(prep_cycles),.phase(prep_phase));
 wire load_ready,load_done,lb_valid,lb_ready;wire [3:0] lb_bank,load_phase;wire [6:0] lb_address;wire [263:0] lb_data;wire [31:0] scalar_cycles;
 wire [1:0] bias_valid,bias_ready,bias_kind,p_valid,p_ready,p_last;wire [6:0] bias_index[0:1],p_index[0:1];wire [31:0] bias_data[0:1],p_data[0:1];

 kwt_backend_parameter_load parameters(
 .weight_valid(backend_weight_valid),.weight_accept(backend_weight_ready),.weight_op(backend_weight_op),.weight_column_base(backend_weight_column),.weight_job_tag(backend_weight_tag),
 .weight_done(backend_weight_done),.weight_done_tag(backend_weight_done_tag),.weight_block_accepted(backend_weight_block),.scalar_done(),.weight_source_complete(parameter_source_complete),.published_tiles(published_tiles),.weight_tiles_loaded(weight_tiles_loaded),.activation_banks_available(v_done),.published(published),.weight_ready(step_weight_ready),.bias_loaded(step_bias_loaded),.ln_loaded(step_ln_loaded),.clk(clk),.rst_n(reset_clients),.start_valid(main_started && !params_started),.start_ready(load_ready),.start_base(parameter_base),.busy(),.done(load_done),.error(load_error),.phase(load_phase),.scalar_cycles(scalar_cycles),
  .r_valid(crv[2]),.r_ready(crr[2]),.r_addr(cra[2]),.r_tag(crt[2]),.rsp_valid(crspv[2]),.rsp_ready(crspr[2]),.rsp_data(crspd[2]),.rsp_tag(crspt[2]),.rsp_error(crspe[2]),.frontend_idle(client_idle[2]),
  .b_valid(lb_valid),.b_ready(lb_ready),.b_bank(lb_bank),.b_address(lb_address),.b_data(lb_data),.bias_valid(bias_valid),.bias_ready(bias_ready),.bias_kind(bias_kind),.bias_index(bias_index),.bias_data(bias_data),.p_valid(p_valid),.p_ready(p_ready),.p_index(p_index),.p_data(p_data),.p_last(p_last));
 assign cwv[2]=0;assign cwa[2]=0;assign cwd[2]=0;assign cwm[2]=0;assign cwt[2]=0;
 wire main_done,ma_valid,ma_ready,ma_slot;wire [2:0] ma_group,ma_block;wire [263:0] ma_data;
 wire [4:0] mc_valid,mc_ready,mc_slot,mc_done;wire [3:0] mc_op[0:4],mc_version[0:4];wire [6:0] mc_row[0:4],rows_issued[0:4];wire [7:0] mc_epoch[0:4];
 wire [6:0] prefetched_q_row;
 wire [7:0] backend_w2_ready;
 kwt_h16_main main(.retired_XQ_rows(V_retired_XQ_rows),.backend_mode(pipeline_backend_mode),
 .bank_read_valid(main_bank_read_valid),.bank_read_ready(main_bank_read_ready),.bank_read_bank(main_bank_read_bank),.bank_read_address(main_bank_read_address),.bank_read_data(ap_cache_data),
 .bank_write_valid(main_bank_write_valid),.bank_write_ready(main_bank_write_ready),.bank_write_bank(main_bank_write_bank),.bank_write_address(main_bank_write_address),.bank_write_data(main_bank_write_data),
 .backend_hold_data(backend_hold_data),.backend_hold_write(backend_hold_write),.backend_hold_wdata(backend_hold_wdata),
 .backend_weight_valid(backend_weight_valid),.backend_weight_ready(backend_weight_ready),.backend_weight_op(backend_weight_op),.backend_weight_column(backend_weight_column),.backend_weight_tag(backend_weight_tag),
 .backend_weight_block(backend_weight_block),.backend_weight_done(backend_weight_done),.backend_weight_done_tag(backend_weight_done_tag),.backend_weight_error(load_error),
 .backend_w2_ready(backend_w2_ready),.backend_column_base(backend_column_base),.backend_column_count(backend_column_count),.q_rows_ready(q_rows_committed),.allow_probability_storage(v_done),.vy_read_en(vy_read_en),.vy_write_en(vy_write_en),.vy_read_address(vy_read_address),.vy_write_address(vy_write_address),.vy_write_data(vy_write_data),.vy_read_data(vy_read_data),.prefetched_q_row(prefetched_q_row),.step_bias_loaded(step_bias_loaded),.step_ln_loaded(step_ln_loaded),`KWT_Q_CONNECT(mq)
  .clk(clk),.rst_n(reset_clients),.power_reset_n(rst_n),.enable(phase_b_active),.epoch(tag[15:8]),.version(tag[3:0]),.q_base(32'ha0032000),.x_base(input_base),.y_base(output_base),
  .bias_valid(bias_valid),.bias_ready(bias_ready),.bias_kind(bias_kind),.bias_index(bias_index),.bias_data(bias_data),.p_valid(p_valid),.p_ready(p_ready),.p_index(p_index),.p_data(p_data),.p_last(p_last),
  .r_valid(crv[3]),.r_ready(crr[3]),.r_addr(cra[3]),.r_tag(crt[3]),.r_rsp_valid(crspv[3]),.r_rsp_ready(crspr[3]),.r_rsp_data(crspd[3]),.r_rsp_tag(crspt[3]),.r_rsp_error(crspe[3]),
  .w_valid(cwv[3]),.w_ready(cwr[3]),.w_addr(cwa[3]),.w_data(cwd[3]),.w_mask(cwm[3]),.w_tag(cwt[3]),.w_rsp_valid(cwrspv[3]),.w_rsp_tag(cwrspt[3]),.w_rsp_error(cwrspe[3]),.frontend_idle(client_idle[3]),
  .matrix_cmd_valid(mc_valid),.matrix_cmd_ready(mc_ready),.matrix_cmd_op(mc_op),.matrix_cmd_row(mc_row),.matrix_cmd_epoch(mc_epoch),.matrix_cmd_version(mc_version),.matrix_cmd_slot(mc_slot),.matrix_input_done(mc_done),
  .a_valid(ma_valid),.a_ready(ma_ready),.a_group(ma_group),.a_slot(ma_slot),.a_block(ma_block),.a_data(ma_data),
  .matrix_valid(main_input_valid),.matrix_ready(main_matrix_ready),.matrix_data(main_input_data),.matrix_tag(main_input_tag),.matrix_error(main_input_error),.error(main_error),.done(main_done),.cycles(main_cycles),.rows_issued(rows_issued));
 wire [4:0] cmd_valid,cmd_ready,cmd_slot,input_done,active;wire [3:0] cmd_op[0:4],cmd_version[0:4],reserved[0:15];wire [6:0] cmd_row[0:4];wire [7:0] cmd_epoch[0:4];
 assign cmd_valid[0]=owner_p?(pc_valid && matrix_weight_valid[projection-1]):phase_b_active && v_done && kv_data_live[1] && mc_valid[1];
 assign cmd_valid[1]=phase_b_active && !parallel_qk && kv_data_live[0] && mc_valid[0];
 assign cmd_valid[2]=phase_b_active && !owner_p && mc_valid[2];
 assign cmd_valid[3]=phase_b_active && !owner_p && mc_valid[3];
 assign cmd_valid[4]=parallel_qk?(k_cmd_valid && k_weights_ready):phase_b_active && !owner_p && mc_valid[4];
 assign cmd_slot={parallel_qk?k_cmd_slot:mc_slot[4],mc_slot[3:2],mc_slot[0],owner_p?pc_slot:mc_slot[1]};
 assign pc_ready=owner_p && cmd_ready[0] && matrix_weight_valid[projection-1];assign pc_done=owner_p && input_done[0];
 assign mc_ready[0]=phase_b_active && !parallel_qk && kv_data_live[0] && cmd_ready[1];
 assign mc_ready[1]=phase_b_active && !owner_p && v_done && kv_data_live[1] && cmd_ready[0];
 assign mc_ready[4:2]=cmd_ready[4:2] & {3{phase_b_active && !owner_p}};
 assign mc_done={input_done[4:2] & {3{!owner_p}},input_done[0] && !owner_p,input_done[1]};
 generate for(genvar g=0;g<5;g=g+1)begin: matrix_command_mux
  assign cmd_op[g]=g==0?(owner_p?pc_op:mc_op[1]):g==1?mc_op[0]:g==4 && parallel_qk?k_cmd_op:mc_op[g];
  assign cmd_row[g]=g==0?(owner_p?pc_row:mc_row[1]):g==1?mc_row[0]:g==4 && parallel_qk?k_cmd_row:mc_row[g];
  assign cmd_epoch[g]=g==0?(owner_p?pc_epoch:mc_epoch[1]):g==1?mc_epoch[0]:g==4 && parallel_qk?k_cmd_epoch:mc_epoch[g];
  assign cmd_version[g]=g==0?(owner_p?pc_version:mc_version[1]):g==1?mc_version[0]:g==4 && parallel_qk?k_cmd_version:mc_version[g];
 end endgenerate
 wire a_ready,b_ready;
 assign k_cmd_ready=parallel_qk && k_weights_ready && cmd_ready[4];assign k_input_done=parallel_qk && input_done[4];
 assign pa_ready=a_ready && a_found && a_owner==0;assign k_a_ready=a_ready && a_found && a_owner==1;assign ma_ready=a_ready && a_found && a_owner==2;assign pb_ready=b_ready && owner_p && !(owner_x && gated_x_resident_valid);assign lb_ready=b_ready && owner_l && !(owner_x && gated_x_resident_valid) && !(owner_p && pb_valid) && !k_b_valid;assign x_resident_ready=b_ready && owner_x;assign k_b_ready=b_ready && !k_output_bad && !(owner_x && gated_x_resident_valid) && !(owner_p && pb_valid);assign main_bank_write_ready=b_ready && !(owner_x && gated_x_resident_valid) && !(owner_p && pb_valid) && !k_b_valid && !(owner_l && lb_valid);assign cache_wready=b_ready && !(owner_x && gated_x_resident_valid) && !(owner_p && pb_valid) && !k_b_valid && !(owner_l && lb_valid) && !main_bank_write_valid;
 // The native E203 platform ties its scan control low in functional mode.
 kwt_h16_matrix matrix(.scan_enable(1'b0),.projection_operation(projection),.pipeline_backend_mode(pipeline_backend_mode),.backend_column_base(backend_column_base),.backend_column_count(backend_column_count),.projection_tiles_valid(q_tiles),.k_projection_tiles_valid(k_tiles),.sequential_k_phase(q_finished),.parallel_qk(parallel_qk),.k_rows_ready(k_outputs[7:1]),.qk_valid(qk_matrix_valid),.qk_ready(main_matrix_ready[1:0]),.qk_data(qk_matrix_data),.qk_tag(qk_matrix_tag),.qk_error(qk_matrix_error),
 .k_valid(k_matrix_valid),.k_ready(k_matrix_ready),.k_data(k_matrix_data),.k_tag(k_matrix_tag),.k_error(k_matrix_error),.weight_tiles_valid(weight_tiles_valid),.weight_tiles_release(weight_tiles_release),.clk(clk),.rst_n(reset_clients),.phase_a(owner_p || owner_x),
`ifdef KWT_V0
  .projection_column_base(pc_column_base),
`endif
  .cache_read_valid(matrix_read_found),.cache_read_ready(ap_cache_ready),.cache_read_bank(matrix_read_owner==2?{1'b0,main_bank_read_bank}:matrix_read_owner==1?{1'b0,dm_x_bank(8'(int'(k_read_row)*2+int'(k_read_block)))}:{1'b0,dm_x_bank(8'(int'(resident_read_row)*2+int'(resident_read_block)))}),.cache_read_address(matrix_read_owner==2?main_bank_read_address:matrix_read_owner==1?dm_x_addr(8'(int'(k_read_row)*2+int'(k_read_block))):dm_x_addr(8'(int'(resident_read_row)*2+int'(resident_read_block)))),.cache_read_data(ap_cache_data),
  .backend_w2_ready(backend_w2_ready),.cmd_valid(cmd_valid),.cmd_ready(cmd_ready),.cmd_op(cmd_op),.cmd_row(cmd_row),.cmd_epoch(cmd_epoch),.cmd_version(cmd_version),.cmd_slot(cmd_slot),
  .a_load_valid(a_found),.a_load_ready(a_ready),.a_load_group(a_owner==0?3'd0:a_owner==1?3'd4:mapped_main_a_group),.a_load_slot(a_owner==0?pa_slot:a_owner==1?k_a_slot:ma_slot),.a_load_block(a_owner==0?pa_block:a_owner==1?k_a_block:ma_block),.a_load_data(a_owner==0?pa_data:a_owner==1?k_a_data:ma_data),
  .b_load_valid((owner_x && gated_x_resident_valid) || (owner_p && pb_valid) || k_b_valid || (owner_l && lb_valid) || main_bank_write_valid || cache_wvalid),.b_load_ready(b_ready),.b_load_bank(owner_x && gated_x_resident_valid?{1'b0,dm_x_bank(x_resident_index)}:owner_p && pb_valid?pb_bank:k_b_valid?k_b_bank:owner_l && lb_valid?lb_bank:main_bank_write_valid?{1'b0,main_bank_write_bank}:cache_wbank),.b_load_address(owner_x && gated_x_resident_valid?dm_x_addr(x_resident_index):owner_p && pb_valid?pb_address:k_b_valid?k_b_address:owner_l && lb_valid?lb_address:main_bank_write_valid?main_bank_write_address:cache_waddr),.b_load_data(owner_x && gated_x_resident_valid?x_resident_data:owner_p && pb_valid?pb_data:k_b_valid?k_b_data:owner_l && lb_valid?lb_data:main_bank_write_valid?main_bank_write_data:cache_wdata),.b_load_shadow(owner_p && pb_valid && pb_shadow),
  .m_valid(matrix_valid),.m_ready(owner_p?prep_matrix_ready:main_matrix_ready),.m_data(matrix_data),.m_tag(matrix_tag),.m_error(matrix_error),.row_input_done(input_done),.active_groups(active),.reserved(reserved));
 always @(posedge clk)begin
  if(!reset_clients || (start_valid && start_ready))begin matrix_weight_live<=0;previous_weight_ready<=0;kv_data_live<=0;end
  else begin
   previous_weight_ready<=first_tile_ready;
   if(owner_p && (&q_tiles[1:0]))matrix_weight_live[projection-1]<=1;
   if(pc_done && pc_row==99
`ifdef KWT_V0
      && (pc_op!=3 || pc_column_base==56)
`endif
   )matrix_weight_live[pc_op-1]<=0;
   for(integer w=0;w<3;w=w+1)begin
    if(first_tile_ready[w] && !previous_weight_ready[w])matrix_weight_live[w+3]<=1;
    if(mc_done[w+2] && rows_issued[w+2]==99)matrix_weight_live[w+3]<=0;
   end
   if(k_outputs>=4 && rows_issued[0]<99)kv_data_live[0]<=1;
   if(prep_done && pc_op==3)kv_data_live[1]<=1;
   if(mc_done[0] && rows_issued[0]==99)kv_data_live[0]<=0;
   if(mc_done[1] && rows_issued[1]==99)kv_data_live[1]<=0;
  end
 end

 always @(posedge clk)begin
  if(!rst_n)cold_first_layer<=0;
  else if(start_valid && start_ready)cold_first_layer<=start_cold_layer;
 end
 always @(posedge clk)begin
  if(!reset_clients)streaming_q_started<=0;
  else if(prep_start && prep_ready && projection==1)streaming_q_started<=1;
 end
 wire [15:0] matrix_references;
 generate for(genvar ref_core=0;ref_core<16;ref_core=ref_core+1)begin: reference_drain
  assign matrix_references[ref_core]=reserved[ref_core]!=0;
 end endgenerate
 wire matrix_quiet=!(|active) && !(|matrix_valid) && !(|matrix_references);
 always @(posedge clk)begin
  if(!rst_n)begin state<=IDLE;done<=0;error<=0;main_started<=0;v_done<=0;params_started<=0;params_done<=0;cycles<=0;stage_a_cycles<=0;saved_stage_b<=0;input_base<=0;output_base<=0;parameter_base<=0;tag<=0;projection<=1;end
  else begin
   done<=0;
   if(main_started && !params_started && load_ready)params_started<=1;
   if(load_done)params_done<=1;
   if(start_valid && start_ready)begin
    main_started<=0;v_done<=0;params_started<=0;params_done<=0;input_base<=start_input;output_base<=start_output;parameter_base<=start_parameters;tag<=start_tag;projection<=1;cycles<=0;stage_a_cycles<=0;saved_stage_b<=0;error<=0;
    if((start_input!=32'ha0020000 && start_input!=32'ha0028000) || (start_output!=32'ha0020000 && start_output!=32'ha0028000) ||
       start_input==start_output || (start_parameters!=32'ha0000000 && start_parameters!=32'ha0010000))begin state<=FAIL;error<=3;end
    else state<=XSTART;
   end else if(busy)begin
    cycles<=cycles+1'b1;
    if(q_finished && k_complete)main_started<=1;
    case(state)
     XSTART:if(x_ready && published[0])state<=XRUN;
     XRUN:if(x_done)state<=streaming_q_started?PRUN:PSTART;
     PSTART:if(prep_ready)state<=PRUN;
     PRUN:if(prep_done)begin
      if(projection==1)begin projection<=2;state<=PSTART;end
      else begin projection<=3;main_started<=1;state<=VSTART;end
     end
     EARLY:if(rows_issued[0]==2)state<=QDRAIN;
     QDRAIN:if(matrix_quiet && prefetched_q_row>=4 && client_idle[3] && !crv[3] && !ma_valid && loan_v_ready)state<=VSTART;
     VSTART:if(prep_ready)state<=VRUN;
`ifdef KWT_V1_S_LOAN
     VRUN:if(prep_done)state<=VRETURN;
     VRETURN:if(loan_normal_ready)begin v_done<=1;stage_a_cycles<=cycles+1'b1;state<=MAIN;end
`else
     VRUN:if(prep_done)begin v_done<=1;stage_a_cycles<=cycles+1'b1;state<=MAIN;end
`endif
     LSTART:if(load_ready)state<=LRUN;
     LRUN:if(load_done)begin state<=MAIN;end
     MAIN:if(main_done && frontend_idle && params_done && bcr_idle)begin state<=IDLE;done<=1;saved_stage_b<=main_cycles;end
     // With an already empty frontend, FAIL can be entered one clock before
     // the bridge latches the abort pulse. Wait for that registration before
     // interpreting recovery_ready as completion of this failed epoch.
     FAIL:if(frontend_idle && bcr_abort_announced && bcr_recovery_ready && loan_normal_ready)begin state<=IDLE;done<=1;end
     default:;
    endcase
    if(state!=FAIL && (cancel || k_parallel_error || bcr_fault || prefetch_error || frontend_fault || (owner_x && x_error!=0) || (owner_p && p_error!=0) || (owner_l && load_error) || main_error))begin
     state<=FAIL;error<=cancel?8:k_parallel_error?13:bcr_fault?11:frontend_fault?5:prefetch_error?7:owner_x?x_error:owner_p?p_error:owner_l?10:9;
    end
   end
  end
 end
`ifndef SYNTHESIS
`ifdef KWT_V1
 `include "kwt_v1_audit.svh"
`elsif KWT_V0
 `include "kwt_v0_audit.svh"
`endif
`endif
endmodule
