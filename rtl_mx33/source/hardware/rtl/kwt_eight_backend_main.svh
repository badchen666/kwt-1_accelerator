// Included in the original main module after its packet/arithmetic declarations.
// The original Q packer's 512 payload bits are reused as these two scratch
// holds. No new data FIFO is introduced. Only one phase owns each half.
reg [511:0] reused_q_pack_payload;
reg pack_full;reg [2:0] pack_kind;reg [7:0] pack_index;
wire [255:0] scratch_pack=reused_q_pack_payload[255:0];
wire [255:0] scratch_y=reused_q_pack_payload[511:256];
wire backend_start_ready,backend_busy,backend_done;wire [7:0] backend_error;
wire compute_valid,compute_ready,group_commit_valid,group_commit_ready;
wire [3:0] compute_op,backend_phase;wire [6:0] group_base,group_count;
wire [7:0] compute_column,compute_columns;wire [31:0] compute_tag;
reg backend_started,backend_sequence_done,stage_active,stage_inputs_done;reg [6:0] q_input_rows_retired;
reg [3:0] active_op;reg [7:0] active_column;reg [31:0] active_tag;
wire [6:0] group_end=group_base+group_count;
wire compute_fire=compute_valid && compute_ready;
wire stage_finished;
wire progress_valid=stage_active && (stage_inputs_done || stage_finished);
wire [3:0] progress_mask=stage_finished?4'hf:4'h1;
kwt_backend_group_control backend_control(.clk(clk),.rst_n(child_reset),
 .start_valid(!backend_started),.start_ready(backend_start_ready),.start_epoch({epoch,4'b0,version}),.cancel(1'b0),
 .v_done(allow_probability_storage),.p_first_row_ready(p_packet_valid || !writable[1][0] || !writable[1][1]),.q_rows_retired(q_input_rows_retired),
 .compute_valid(compute_valid),.compute_ready(compute_ready),.compute_op(compute_op),
 .row_base(group_base),.row_count(group_count),.column_base(compute_column),.column_count(compute_columns),.compute_tag(compute_tag),
 .progress_valid(progress_valid),.progress_tag(active_tag),.progress_mask(progress_mask),
 .weight_valid(backend_weight_valid),.weight_ready(backend_weight_ready),.weight_op(backend_weight_op),
 .weight_column_base(backend_weight_column),.weight_blocks(),.weight_tag(backend_weight_tag),
 .weight_block_accepted(backend_weight_block),.weight_done(backend_weight_done),.weight_done_tag(backend_weight_done_tag),.weight_error(backend_weight_error),
 .group_commit_valid(group_commit_valid),.group_commit_ready(group_commit_ready),
 .frontend_idle(frontend_idle),.clients_idle(!operand_busy),.matrix_quiet(!operand_busy),
 .busy(backend_busy),.done(backend_done),.error(backend_error),.phase(backend_phase));

wire operand_start_ready,operand_busy,operand_done;wire [7:0] operand_error;
wire operand_read_valid,operand_read_ready,operand_a_valid,operand_a_ready,operand_a_slot,operand_cmd_valid,operand_cmd_ready,operand_cmd_slot;
wire [2:0] operand_read_bank,operand_a_group,operand_a_block,operand_cmd_group;
wire [6:0] operand_read_address,operand_cmd_row;wire [263:0] operand_a_data;
wire [3:0] operand_cmd_op,operand_cmd_version;wire [7:0] operand_cmd_epoch;
kwt_backend_operands backend_operands(.clk(clk),.rst_n(child_reset),
 .start_valid(compute_valid && compute_op!=5),.start_ready(operand_start_ready),.start_op(compute_op),
 .start_row_base(group_base),.start_row_count(group_count),.start_epoch(epoch),.start_version(version),.cancel(1'b0),
 .busy(operand_busy),.done(operand_done),.error(operand_error),
 .read_valid(operand_read_valid),.read_ready(operand_read_ready),.read_bank(operand_read_bank),.read_address(operand_read_address),.read_data(bank_read_data),
 .reused_hold_data(backend_hold_data),.reused_hold_write(backend_hold_write),.reused_hold_wdata(backend_hold_wdata),
 .a_valid(operand_a_valid),.a_ready(operand_a_ready),.a_group(operand_a_group),.a_slot(operand_a_slot),.a_block(operand_a_block),.a_data(operand_a_data),
 .cmd_valid(operand_cmd_valid),.cmd_ready(operand_cmd_ready),.cmd_group(operand_cmd_group),.cmd_op(operand_cmd_op),.cmd_row(operand_cmd_row),
 .cmd_epoch(operand_cmd_epoch),.cmd_version(operand_cmd_version),.cmd_slot(operand_cmd_slot),
 .input_done((active_op==6?matrix_input_done[2]:active_op==7?matrix_input_done[3]:matrix_input_done[4]) && operand_busy));
assign compute_ready=compute_op==5 || operand_start_ready;
assign backend_column_base=active_column;
assign backend_column_count=active_op==7?8'd64:active_op==8?8'd8:8'd64;
assign a_valid=operand_a_valid || attention_a_valid;
assign a_group=operand_a_valid?operand_a_group:attention_a_group;
assign a_slot=operand_a_valid?operand_a_slot:attention_a_slot;
assign a_block=operand_a_valid?operand_a_block:attention_a_block;
assign a_data=operand_a_valid?operand_a_data:attention_a_data;
assign operand_a_ready=a_ready;assign attention_a_ready=a_ready && !operand_a_valid;
assign operand_cmd_ready=matrix_cmd_ready[operand_cmd_group];
generate for(genvar bg=0;bg<5;bg=bg+1)begin: backend_command_mux
 assign matrix_cmd_valid[bg]=bg<2?attention_cmd_valid[bg]:operand_cmd_valid && operand_cmd_group==bg;
 assign matrix_cmd_op[bg]=bg<2?attention_cmd_op[bg]:operand_cmd_op;
 assign matrix_cmd_row[bg]=bg<2?attention_cmd_row[bg]:operand_cmd_row;
 assign matrix_cmd_epoch[bg]=bg<2?attention_cmd_epoch[bg]:operand_cmd_epoch;
 assign matrix_cmd_version[bg]=bg<2?attention_cmd_version[bg]:operand_cmd_version;
 assign matrix_cmd_slot[bg]=bg<2?attention_cmd_slot[bg]:operand_cmd_slot;
 assign rows_issued[bg]=bg<2?attention_rows_issued[bg]:7'd0;
end endgenerate

// Cursors sample absolute tile/row configuration on a reset edge. Arm one
// cycle after compute_fire so the new configuration has reached that edge.
reg ff_tile_armed;
wire ff_tile_active=stage_active && active_op==7 && ff_tile_armed;
wire ff_tile_done;
reg [9:0] c_bank_blocks,h_bank_blocks,c_statuses,h_statuses;
wire pv_stage_done=c_bank_blocks>=10'(group_end)*2 && c_statuses>=10'(group_end)*2;
wire wo_stage_done=h_bank_blocks>=10'(group_end)*2 && h_statuses>=10'(group_end)*2 && !pack_full;
reg [6:0] ff_collect_row;reg [2:0] ff_collect_column;
wire ff2_partial=stage_active && active_op==8 && active_column<56;
wire ff2_final=stage_active && active_op==8 && active_column==56;
wire [7:0] ff_collect_global_column=active_column+{5'b0,ff_collect_column};
wire [3:0] ff_collect_core=4'd11+4'(ff_collect_global_column%5);
wire ff_collect_ready=ff2_partial && !pack_full;
wire ff_collect_fire=ff_collect_ready && matrix_valid[ff_collect_core];
wire [31:0] ff_collect_expected_tag={epoch,version,4'h8,ff_collect_row,ff_collect_global_column,1'b0};
wire [6:0] h_local_row=h_write_row-group_base;
wire h_to_ring=h_local_row<4;
wire h_storage_allocated=!h_to_ring || h_allocated;
wire h_store_ready=h_to_ring?h_write_ready:!pack_full;
wire h_store_fire=enable && ln_valid[0] && h_storage_allocated && !h_ring_taken && h_store_ready;

// Last FF2 tile consumes the bank prefix first, then its existing result FIFO.
reg y_read_pending,y_read_full;reg [6:0] hs_row;reg [5:0] hs_column;
reg h_read_pending,h_read_full;
wire hs_ring_request=residual_tag[1][15:9]-group_base<4;
wire hs_spill_response=hs_row-group_base>=4;
wire h_bank_response=h_read_full && residual_rvalid[1] && hs_spill_response;
wire h_ring_rready,h_ring_mvalid,h_ring_mlast;wire [31:0] h_ring_mdata,h_ring_mtag;
wire h_bank_pop=h_bank_response && residual_mready[1] && !h_ring_mvalid;
assign residual_rready[1]=hs_ring_request?h_ring_rready:h_bank_pop;
assign residual_mvalid[1]=h_ring_mvalid || h_bank_response;
assign residual_data[1]=h_ring_mvalid?h_ring_mdata:scratch_pack[hs_column[2:0]*32+:32];
assign residual_mtag[1]=h_ring_mvalid?h_ring_mtag:{epoch,version,4'h0,hs_row,9'b0};
assign residual_mlast[1]=h_ring_mvalid?h_ring_mlast:hs_column==63;
wire y_prefix_valid=ff2_final && ff2_column<56 && y_read_full;
assign post_source_valid[0]=enable && wo_row<99 && matrix_valid[wo_core];
assign post_source_data[0]=matrix_data[wo_core];
assign post_source_error[0]=matrix_error[wo_core] || matrix_tag[wo_core]!={epoch,version,4'h6,wo_row,2'b0,wo_column,1'b0};
assign post_source_valid[1]=y_prefix_valid || (ff2_final && ff2_column>=56 && ff2_row<group_end && matrix_valid[ff2_core]);
assign post_source_data[1]=ff2_column<56?scratch_y[ff2_column[2:0]*32+:32]:matrix_data[ff2_core];
assign post_source_error[1]=ff2_column>=56 && (matrix_error[ff2_core] || matrix_tag[ff2_core]!={epoch,version,4'h8,ff2_row,2'b0,ff2_column,1'b0});

// One physical read port callback; each client retains only its original hold.
wire q_bank_read_valid,q_bank_read_ready;wire [6:0] q_bank_row;wire q_bank_block;
reg [1:0] bank_read_owner,next_bank_read_owner;reg bank_read_found;integer br_candidate;
wire h_read_request=ff2_final && hs_spill_response && residual_rvalid[1] && !h_read_pending && !h_read_full;
wire y_read_request=ff2_final && ff2_row<group_end && ff2_column<56 && !y_read_pending && !y_read_full;
wire [2:0] h_read_bank,y_read_bank;wire [6:0] h_read_address,y_read_address;wire h_read_legal,y_read_legal;
kwt_backend_bank_layout h_read_layout(.kind(3'd1),.index(8'((int'(hs_row)-int'(group_base)-4)*8+int'(hs_column[5:3]))),.weight_64_blocks(1'b0),.legal(h_read_legal),.bank(h_read_bank),.address(h_read_address));
kwt_backend_bank_layout y_read_layout(.kind(3'd3),.index(8'((int'(ff2_row)-int'(group_base))*7+int'(ff2_column[5:3]))),.weight_64_blocks(1'b0),.legal(y_read_legal),.bank(y_read_bank),.address(y_read_address));
always @* begin
 bank_read_owner=0;bank_read_found=0;br_candidate=0;
 for(integer rank=0;rank<4;rank=rank+1)begin
  br_candidate=(int'(next_bank_read_owner)+rank)%4;
  if(!bank_read_found && ((br_candidate==0 && q_bank_read_valid) || (br_candidate==1 && operand_read_valid) ||
     (br_candidate==2 && h_read_request) || (br_candidate==3 && y_read_request)))begin
   bank_read_found=1;bank_read_owner=2'(br_candidate);
  end
 end
end
assign bank_read_valid=bank_read_found;
assign bank_read_bank=bank_read_owner==0?q_bank_row[2:0]:bank_read_owner==1?operand_read_bank:bank_read_owner==2?h_read_bank:y_read_bank;
assign bank_read_address=bank_read_owner==0?7'd26+{q_bank_row[6:3],q_bank_block}:bank_read_owner==1?operand_read_address:bank_read_owner==2?h_read_address:y_read_address;
assign q_bank_read_ready=bank_read_found && bank_read_ready && bank_read_owner==0;
assign operand_read_ready=bank_read_found && bank_read_ready && bank_read_owner==1;
wire h_read_fire=bank_read_found && bank_read_ready && bank_read_owner==2;
wire y_read_fire=bank_read_found && bank_read_ready && bank_read_owner==3;

// Original quantizer outputs hold their packet until the physical bank ACK.
reg favor_ff_lane;
wire ff_write_lane=ff_packet_valid[1] && (!ff_packet_valid[0] || favor_ff_lane);
wire qpacket_write=quant_packet_valid[0] || quant_packet_valid[1];
wire qpacket_lane=!quant_packet_valid[0];
wire [31:0] qpacket_tag=quant_packet_tag[qpacket_lane];
wire [7:0] quant_write_index=8'((int'(qpacket_tag[15:9])-int'(group_base))*2+int'(qpacket_tag[1]));
wire [31:0] gpacket_tag=ff_packet_tag[ff_write_lane];
wire [7:0] gelu_write_index=8'((int'(gpacket_tag[15:9])-int'(group_base))*8+int'(gpacket_tag[3:1]));
wire write_pack=pack_full;
wire write_quant=!write_pack && qpacket_write;
wire write_gelu=!write_pack && !write_quant && (|ff_packet_valid) && ff_tile_active;
wire write_legal;
kwt_backend_bank_layout write_layout(.kind(write_pack?pack_kind:write_gelu?3'd2:3'd0),
 .index(write_pack?pack_index:write_gelu?gelu_write_index:quant_write_index),.weight_64_blocks(1'b0),.legal(write_legal),.bank(bank_write_bank),.address(bank_write_address));
assign bank_write_valid=write_pack || write_quant || write_gelu;
assign bank_write_data=write_pack?{8'b0,scratch_pack}:write_quant?quant_packet[qpacket_lane]:ff_packet[ff_write_lane];
assign quant_packet_ready=write_quant?({1'b0,bank_write_ready}<<qpacket_lane):2'b0;
assign ff_packet_ready=write_gelu?({1'b0,bank_write_ready}<<ff_write_lane):2'b0;
wire bank_write_fire=bank_write_valid && bank_write_ready;
wire partial_stage_done=ff_collect_row==group_end && !pack_full;
assign stage_finished=stage_active && stage_inputs_done &&
 (active_op==5?pv_stage_done:active_op==6?wo_stage_done:active_op==7?ff_tile_done:
  active_column<56?partial_stage_done:write_acked>=10'(group_end)*8);
assign group_commit_ready=write_acked>=10'(group_end)*8 && !pack_full && !h_read_full && !y_read_full && !h_read_pending && !y_read_pending && !operand_busy;

always @(posedge clk)begin
 if(!child_reset)begin
  backend_started<=0;backend_sequence_done<=0;stage_active<=0;stage_inputs_done<=0;q_input_rows_retired<=0;active_op<=0;active_column<=0;active_tag<=0;
  pack_full<=0;pack_kind<=0;pack_index<=0;ff_collect_row<=0;ff_collect_column<=0;
  c_bank_blocks<=0;h_bank_blocks<=0;c_statuses<=0;h_statuses<=0;favor_ff_lane<=0;ff_tile_armed<=0;
  next_bank_read_owner<=0;h_read_pending<=0;h_read_full<=0;y_read_pending<=0;y_read_full<=0;hs_row<=0;hs_column<=0;
 end else begin
  if(!backend_started && backend_start_ready)backend_started<=1;
  if(matrix_input_done[0])q_input_rows_retired<=q_input_rows_retired+1'b1;
  if(backend_done)backend_sequence_done<=1;
  if(compute_fire)begin
   stage_active<=1;stage_inputs_done<=0;active_op<=compute_op;active_column<=compute_column;active_tag<=compute_tag;
   ff_collect_row<=group_base;ff_collect_column<=0;ff_tile_armed<=0;
  end
  else if(stage_active && active_op==7)ff_tile_armed<=1;
  if(stage_active && (operand_done || (active_op==5 && matrix_input_done[1] && attention_rows_issued[1]==group_end)))stage_inputs_done<=1;
  if(stage_finished)begin stage_active<=0;stage_inputs_done<=0;ff_tile_armed<=0;end
  if(shared_status_valid[0])c_statuses<=c_statuses+1'b1;
  if(shared_status_valid[1])h_statuses<=h_statuses+1'b1;
  if(bank_write_fire)begin
   if(write_pack)pack_full<=0;
   if(write_quant)begin if(qpacket_lane)h_bank_blocks<=h_bank_blocks+1'b1;else c_bank_blocks<=c_bank_blocks+1'b1;end
   if(write_gelu)favor_ff_lane<=!ff_write_lane;
  end
  if(h_store_fire && !h_to_ring)begin
   reused_q_pack_payload[ln_column[0][2:0]*32+:32]<=ln_data[0];
   if(ln_column[0][2:0]==7)begin
    pack_full<=1;pack_kind<=1;pack_index<=8'((int'(h_write_row)-int'(group_base)-4)*8+int'(ln_column[0][5:3]));
   end
  end
  if(ff_collect_fire)begin
   reused_q_pack_payload[ff_collect_column*32+:32]<=matrix_data[ff_collect_core];
   if(ff_collect_column==7)begin
    pack_full<=1;pack_kind<=3;pack_index<=8'((int'(ff_collect_row)-int'(group_base))*7+int'(active_column[5:3]));
    ff_collect_column<=0;ff_collect_row<=ff_collect_row+1'b1;
   end else ff_collect_column<=ff_collect_column+1'b1;
  end
  h_read_pending<=h_read_fire;y_read_pending<=y_read_fire;
  if(bank_read_valid && bank_read_ready)next_bank_read_owner<=bank_read_owner+1'b1;
  if(h_read_pending)begin reused_q_pack_payload[255:0]<=bank_read_data[255:0];h_read_full<=1;end
  if(y_read_pending)begin reused_q_pack_payload[511:256]<=bank_read_data[255:0];y_read_full<=1;end
  if(h_bank_pop && hs_column[2:0]==7)h_read_full<=0;
  if(y_prefix_valid && post_ready[1] && ff2_column[2:0]==7)y_read_full<=0;
  if(residual_mvalid[1] && residual_mready[1])begin
   if(hs_column==63)begin hs_column<=0;hs_row<=hs_row+1'b1;end else hs_column<=hs_column+1'b1;
  end
 end
end
`ifndef SYNTHESIS
always @(posedge clk)if(child_reset)begin
 if(bank_write_valid && !write_legal)$fatal(1,"eight-bank scratch write outside lease kind=%0d index=%0d",write_pack?pack_kind:write_gelu?2:0,write_pack?pack_index:write_gelu?gelu_write_index:quant_write_index);
 if(ff_collect_fire && (matrix_error[ff_collect_core] || matrix_tag[ff_collect_core]!=ff_collect_expected_tag))$fatal(1,"FF2 tile result order");
 if((h_store_fire && !h_to_ring) && (ff_collect_fire || h_read_pending))$fatal(1,"scratch payload owners overlap");
 if(h_read_fire && !h_read_legal || y_read_fire && !y_read_legal)$fatal(1,"scratch read outside group");
 if(backend_weight_valid && backend_weight_ready && !allow_probability_storage)$fatal(1,"backend weight region still owned by V");
end
`endif
