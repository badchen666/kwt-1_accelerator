reg [7:0] pc_written,pc_read;reg pc_closed;
wire pc_bypass=pc_closed && pc_read==pc_written && !read_pending && !read_full;
wire [8:0] pc_limit=9'd12+{1'b0,retired_XQ_rows,1'b0};
wire pc_select=!pc_closed && !(allow_probability_storage && pc_written[1:0]==0) && p_packet_valid && pc_written<208 && {1'b0,pc_written}<pc_limit;
wire pc_write_fire=pc_select && bank_write_ready;
wire pc_read_fire=read_backend_fire && !backend_mode;
wire [7:0] C_index=8'(int'(selected_write_tag[15:9])*2+int'(selected_write_tag[1]));
always @(posedge clk)begin
 if(!child_reset)begin pc_written<=0;pc_read<=0;pc_closed<=0;end
 else begin
  if(pc_write_fire)pc_written<=pc_written+1'b1;
  if(pc_read_fire)pc_read<=pc_read+1'b1;
  if((allow_probability_storage && pc_written[1:0]==0) || pc_written==208)pc_closed<=1;
 end
end
// Eight-bank pipeline control. C reuses XQ0..25 after V. After full C, the
// released Q/K/V cells hold Wo128, W2512, W1 tile128, Hq8 and G32: 1006 blocks.
reg c_started,h_started,c_phase_done,h_phase_done;
reg [7:0] c_bank_blocks;
wire dual_start_ready,dual_busy,dual_done;wire [7:0] dual_error;
wire dual_start=dual_start_ready && ((!backend_mode && !c_started) || (backend_mode && !h_started));
wire [31:0] dual_source_tag=backend_mode?{ln_tag[0][31:9],2'b0,ln_column[0],1'b0}:matrix_tag[c_core];
wire dual_input_ready;
`KWT_Q_DECLARE(cq)
kwt_dual_half_quant ch_quant(`KWT_Q_CONNECT(cq)
 .clk(clk),.rst_n(child_reset),.start_valid(dual_start),.start_ready(dual_start_ready),
 .start_input_op(backend_mode?4'd6:4'd5),.start_output_op(backend_mode?4'd7:4'd6),.epoch(epoch),.version(version),.cancel(1'b0),
 .s_valid(backend_mode?h_quant_valid:(c_row<99 && matrix_valid[c_core])),.s_ready(dual_input_ready),
 .s_data(backend_mode?ln_data[0]:matrix_data[c_core]),.s_tag(dual_source_tag),.s_error(!backend_mode && matrix_error[c_core]),
 .m_valid(quant_packet_valid),.m_ready(quant_packet_ready),.m_data(quant_packet),.m_tag(quant_packet_tag),
 .busy(dual_busy),.done(dual_done),.error(dual_error),.rows_consumed());
assign quant_input_ready[0]=!backend_mode && dual_input_ready;
assign quant_input_ready[1]=backend_mode && dual_input_ready;
assign quant_error={1'b0,dual_error!=0};
generate for(genvar cq_lane=0;cq_lane<2;cq_lane=cq_lane+1)begin: ch_quant_ports
 assign shared_cmd_valid[cq_lane]=cq_cmd_valid[cq_lane];assign cq_cmd_ready[cq_lane]=shared_cmd_ready[cq_lane];
 assign shared_cmd_length[cq_lane]=cq_cmd_length[cq_lane];assign shared_cmd_tag[cq_lane]=cq_cmd_tag[cq_lane];
 assign shared_s_valid[cq_lane]=cq_s_valid[cq_lane];assign cq_s_ready[cq_lane]=shared_s_ready[cq_lane];
 assign shared_s_data[cq_lane]=cq_s_data[cq_lane];assign shared_s_data_hi[cq_lane]=0;assign shared_s_last[cq_lane]=cq_s_last[cq_lane];
 assign cq_m_valid[cq_lane]=shared_m_valid[cq_lane];assign shared_m_ready[cq_lane]=cq_m_ready[cq_lane];
 assign cq_m_data[cq_lane]=shared_m_data[cq_lane];assign cq_m_tag[cq_lane]=shared_m_tag[cq_lane];
 assign cq_status_valid[cq_lane]=shared_status_valid[cq_lane];assign shared_status_ready[cq_lane]=cq_status_ready[cq_lane];
 assign cq_status_code[cq_lane]=shared_status_code[cq_lane];assign cq_status_tag[cq_lane]=shared_status_tag[cq_lane];
end endgenerate

function automatic [3:0] h_slot(input [6:0] row);
 h_slot=row<32?{1'b0,row[2:0]}:row[3:0];
endfunction
function automatic [3:0] g_slot(input [6:0] row);
 g_slot=row<8?{2'b0,row[1:0]}:row<48?{1'b0,row[2:0]}:row[3:0];
endfunction
reg [15:0] hq_owned,g_owned;
reg [6:0] hq_owner[0:15],g_owner[0:15];reg [1:0] hq_mask[0:15];reg [7:0] g_mask[0:15];
reg [1:0] next_bank_writer,bank_writer;reg bank_writer_found;integer bw_candidate;
wire [3:0] writer_valid={ff_packet_valid,quant_packet_valid};
reg [3:0] writer_eligible;reg [31:0] selected_write_tag;reg [263:0] selected_write_data;
always @* begin
 writer_eligible=0;
 for(integer l=0;l<2;l=l+1)begin
  writer_eligible[l]=quant_packet_valid[l] && (!backend_mode || !hq_owned[h_slot(quant_packet_tag[l][15:9])] || hq_owner[h_slot(quant_packet_tag[l][15:9])]==quant_packet_tag[l][15:9]);
  writer_eligible[l+2]=ff_packet_valid[l] && (retired_C_rows>=dm_g_hq16_retired(g_slot(ff_packet_tag[l][15:9]),ff_packet_tag[l][3:1])) && (!g_owned[g_slot(ff_packet_tag[l][15:9])] || g_owner[g_slot(ff_packet_tag[l][15:9])]==ff_packet_tag[l][15:9]);
 end
 bank_writer=0;bank_writer_found=0;bw_candidate=0;
 for(integer rank=0;rank<4;rank=rank+1)begin
  bw_candidate=(int'(next_bank_writer)+rank)%4;
  if(!bank_writer_found && writer_eligible[bw_candidate])begin bank_writer_found=1;bank_writer=2'(bw_candidate);end
 end
 selected_write_tag=bank_writer[1]?ff_packet_tag[bank_writer[0]]:quant_packet_tag[bank_writer[0]];
 selected_write_data=bank_writer[1]?ff_packet[bank_writer[0]]:quant_packet[bank_writer[0]];
end
assign bank_write_valid=pc_select || bank_writer_found;
assign bank_write_data=pc_select?p_packet: selected_write_data;
wire [7:0] selected_C_index=8'(int'(selected_write_tag[15:9])*2+int'(selected_write_tag[1]));
assign bank_write_bank=pc_select?dm_pc_bank(pc_written):bank_writer[1]?dm_g_hq16_bank(g_slot(selected_write_tag[15:9]),selected_write_tag[3:1]):backend_mode?dm_hq16_bank(h_slot(selected_write_tag[15:9]),selected_write_tag[1]):dm_pc_bank(selected_C_index);
wire extra_write_slot=selected_write_tag[15:9]>=16 && selected_write_tag[11];
wire [3:0] selected_g_slot=g_slot(selected_write_tag[15:9]);
assign bank_write_address=pc_select?dm_pc_addr(pc_written):bank_writer[1]?dm_g_hq16_addr(selected_g_slot,selected_write_tag[3:1]):backend_mode?dm_hq16_addr(h_slot(selected_write_tag[15:9]),selected_write_tag[1]):dm_pc_addr(selected_C_index);
assign quant_packet_ready=bank_writer_found && !pc_select && !bank_writer[1]?({1'b0,bank_write_ready}<<bank_writer[0]):0;
assign ff_packet_ready=bank_writer_found && !pc_select && bank_writer[1]?({1'b0,bank_write_ready}<<bank_writer[0]):0;
wire bank_write_fire=bank_write_valid && bank_write_ready && !pc_select;

// One existing projection return hold serves all three operand contexts.
wire q_bank_read_valid,q_bank_read_ready,q_bank_block;wire [6:0] q_bank_row;
reg [6:0] operand_row[0:2];reg [2:0] operand_block[0:2];
reg read_pending,read_full;reg [2:0] read_packet_group,read_packet_block;reg [6:0] read_packet_row;
reg [1:0] next_reader,reader;reg reader_found;reg [3:0] reader_eligible;integer br_candidate;
wire read_packet_valid=read_full;
wire [263:0] read_packet_data=backend_hold_data;
wire read_packet_ready;
wire [6:0] ff_group_size=ff_group_base<8?7'd4:ff_group_base<48?7'd8:7'd16;
wire [6:0] ff_group_end=ff_group_base>=96?7'd99:ff_group_base+ff_group_size;
wire ff_run=ff_state==2;
wire ff_restart=ff_state==1;
wire ff_all_done=ff_state==3;
always @* begin
 reader_eligible=0;reader_eligible[0]=q_bank_read_valid;
 reader_eligible[1]=(!backend_mode && allow_probability_storage && pc_read<pc_written && writable[1][pc_read[2]]) || (backend_mode && wo_loaded && operand_row[0]<99 && writable[2][operand_row[0][0]]);
 reader_eligible[2]=backend_mode && ff_run && operand_row[1]<ff_group_end && writable[3][operand_row[1][0]] &&
   hq_owned[h_slot(operand_row[1])] && hq_owner[h_slot(operand_row[1])]==operand_row[1] && hq_mask[h_slot(operand_row[1])]==3;
 reader_eligible[3]=backend_mode && w2_loaded[0] && operand_row[2]<99 && writable[4][operand_row[2][0]] &&
   g_owned[g_slot(operand_row[2])] && g_owner[g_slot(operand_row[2])]==operand_row[2] && g_mask[g_slot(operand_row[2])]==255;
 if(read_pending || read_full)reader_eligible[3:1]=0;
 reader=0;reader_found=0;br_candidate=0;
 for(integer rank=0;rank<4;rank=rank+1)begin
  br_candidate=(int'(next_reader)+rank)%4;
  if(!reader_found && reader_eligible[br_candidate])begin reader_found=1;reader=2'(br_candidate);end
 end
end
assign bank_read_valid=reader_found;
assign bank_read_bank=reader==0?dm_q_bank(8'(int'(q_bank_row)*2+int'(q_bank_block))):reader==1?dm_pc_bank(backend_mode?8'(int'(operand_row[0])*2+int'(operand_block[0])):pc_read):reader==2?dm_hq16_bank(h_slot(operand_row[1]),operand_block[1][0]):dm_g_hq16_bank(g_slot(operand_row[2]),operand_block[2]);
assign bank_read_address=reader==0?dm_q_addr(8'(int'(q_bank_row)*2+int'(q_bank_block))):reader==1?dm_pc_addr(backend_mode?8'(int'(operand_row[0])*2+int'(operand_block[0])):pc_read):reader==2?dm_hq16_addr(h_slot(operand_row[1]),operand_block[1][0]):dm_g_hq16_addr(g_slot(operand_row[2]),operand_block[2]);
assign q_bank_read_ready=reader_found && bank_read_ready && reader==0;
wire read_backend_fire=reader_found && bank_read_ready && reader!=0;
assign backend_hold_write=read_pending;
assign backend_hold_wdata=bank_read_data;

// W1 tile control is independent of Wo and full-resident W2 row commands.
reg [1:0] ff_state,ff_tile;reg [6:0] ff_group_base;reg ff_inputs_done;
reg wo_loaded;reg [7:0] w2_loaded;
assign backend_w2_ready=w2_loaded;
reg w1_resident;reg [1:0] w1_tile;
reg [11:0] w1_layer;
reg ff_reverse;
reg weight_pending;reg [31:0] pending_weight_tag;reg [3:0] pending_weight_op;
reg [1:0] pending_weight_tile;reg [2:0] pending_w2_tile;
reg [7:0] pending_blocks;reg [15:0] weight_generation;
reg [1:0] wanted_ff_tile;reg want_w1;
reg [2:0] wanted_w2_tile;reg found_w2;
reg [3:0] wanted_op;reg [7:0] wanted_column;
// The W1 window in banks 1..3 is leased after the aliased C prefix drains.
wire w1_window_owned=backend_mode && retired_C_rows>=6;
wire w1_valid=w1_resident && w1_layer=={epoch,version} && w1_window_owned;
wire w1_matches=w1_valid && w1_tile==ff_tile;
wire ff_tile_done;
wire ff_tile_last=ff_reverse?ff_tile==0:ff_tile==3;
wire [6:0] next_ff_base=ff_tile_last?ff_group_end:ff_group_base;
// Keep the boundary tile for the next group, then traverse in reverse.
wire [1:0] next_ff_tile=ff_tile_last?ff_tile:ff_reverse?ff_tile-1'b1:ff_tile+1'b1;
always @* begin
 wanted_ff_tile=ff_tile;want_w1=0;
 if(ff_state==0 && ff_group_base<99 && !w1_matches)want_w1=1;
 else if(ff_run && ff_inputs_done && next_ff_base<99)begin
  wanted_ff_tile=next_ff_tile;
  want_w1=!(w1_valid && w1_tile==next_ff_tile);
 end
 wanted_w2_tile=0;found_w2=0;
 for(integer t=0;t<8;t=t+1)if(!found_w2 && !w2_loaded[t])begin found_w2=1;wanted_w2_tile=3'(t);end
 wanted_op=!wo_loaded?4'd6:(want_w1 && w1_window_owned)?4'd7:found_w2?4'd8:4'd0;
 wanted_column=wanted_op==7?{wanted_ff_tile,6'b0}:wanted_op==8?{2'b0,wanted_w2_tile,3'b0}:0;
end
assign backend_weight_valid=backend_mode && !weight_pending && wanted_op!=0;
assign backend_weight_op=wanted_op;assign backend_weight_column=wanted_column;
assign backend_weight_tag={weight_generation,wanted_op,wanted_column,4'b0};
assign backend_column_base={ff_tile,6'b0};assign backend_column_count=64;
wire weight_fire=backend_weight_valid && backend_weight_ready;
wire ff_start=ff_state==0 && backend_mode && w1_matches;
wire [6:0] running_rows[0:4];

always @(posedge clk)begin
 if(!child_reset)begin
  backend_mode<=0;c_started<=0;h_started<=0;c_phase_done<=0;h_phase_done<=0;c_bank_blocks<=0;
  hq_owned<=0;g_owned<=0;next_bank_writer<=0;next_reader<=0;read_pending<=0;read_full<=0;
  read_packet_group<=0;read_packet_row<=0;read_packet_block<=0;
  for(integer c=0;c<3;c=c+1)begin operand_row[c]<=0;operand_block[c]<=0;end
  for(integer s=0;s<16;s=s+1)begin hq_mask[s]<=0;hq_owner[s]<=0;end
  for(integer s=0;s<16;s=s+1)begin g_mask[s]<=0;g_owner[s]<=0;end
  ff_state<=0;ff_tile<=0;ff_group_base<=0;ff_inputs_done<=0;ff_reverse<=0;
  wo_loaded<=0;w2_loaded<=0;w1_resident<=0;w1_layer<=0;w1_tile<=0;
  weight_pending<=0;pending_weight_tag<=0;pending_weight_op<=0;pending_weight_tile<=0;pending_w2_tile<=0;pending_blocks<=0;weight_generation<=0;
 end else begin
  if(dual_start)begin if(backend_mode)h_started<=1;else c_started<=1;end
  if(dual_done)begin if(backend_mode)h_phase_done<=1;else c_phase_done<=1;end
  if(c_phase_done && c_bank_blocks==198 && !backend_mode)backend_mode<=1;
  if(bank_write_fire)begin
   next_bank_writer<=bank_writer+1'b1;
   if(!bank_writer[1] && !backend_mode)c_bank_blocks<=c_bank_blocks+1'b1;
   else if(!bank_writer[1])begin
    hq_owned[h_slot(selected_write_tag[15:9])]<=1;hq_owner[h_slot(selected_write_tag[15:9])]<=selected_write_tag[15:9];
    hq_mask[h_slot(selected_write_tag[15:9])]<=(!hq_owned[h_slot(selected_write_tag[15:9])]?2'b0:hq_mask[h_slot(selected_write_tag[15:9])]) | (2'b1<<selected_write_tag[1]);
   end else begin
    g_owned[g_slot(selected_write_tag[15:9])]<=1;g_owner[g_slot(selected_write_tag[15:9])]<=selected_write_tag[15:9];
    g_mask[g_slot(selected_write_tag[15:9])]<=(!g_owned[g_slot(selected_write_tag[15:9])]?8'b0:g_mask[g_slot(selected_write_tag[15:9])]) | (8'b1<<selected_write_tag[3:1]);
   end
  end
  if(matrix_input_done[3] && ff_tile_last)begin hq_owned[h_slot(running_rows[3])]<=0;hq_mask[h_slot(running_rows[3])]<=0;end
  if(matrix_input_done[4])begin g_owned[g_slot(running_rows[4])]<=0;g_mask[g_slot(running_rows[4])]<=0;end
  read_pending<=read_backend_fire;
  if(reader_found && bank_read_ready)next_reader<=reader+1'b1;
  if(read_backend_fire)begin
   read_packet_group<=backend_mode?3'(reader)+1'b1:3'd1;read_packet_row<=backend_mode?operand_row[reader-1'b1]:{1'b0,pc_read[7:2]};read_packet_block<=backend_mode?operand_block[reader-1'b1]:{1'b0,pc_read[1:0]};
   if(backend_mode)begin
   if(operand_block[reader-1'b1]==(reader==3?7:1))begin operand_block[reader-1'b1]<=0;operand_row[reader-1'b1]<=operand_row[reader-1'b1]+1'b1;end
   else operand_block[reader-1'b1]<=operand_block[reader-1'b1]+1'b1;
   end
  end
  if(read_pending)read_full<=1;
  if(read_packet_valid && read_packet_ready)read_full<=0;
  if(ff_start)ff_state<=1;
  if(ff_restart)begin ff_state<=2;ff_inputs_done<=0;operand_row[1]<=ff_group_base;operand_block[1]<=0;end
  if(matrix_input_done[3] && running_rows[3]+1'b1==ff_group_end)ff_inputs_done<=1;
  if(ff_run && ff_raw_rows_retired==ff_group_end-ff_group_base && ff_inputs_done)begin
   ff_inputs_done<=0;
   if(ff_tile_last && ff_group_end==99)ff_state<=3;
   else begin
    ff_state<=0;ff_group_base<=next_ff_base;ff_tile<=next_ff_tile;
    if(ff_tile_last)ff_reverse<=!ff_reverse;
   end
  end
  if(weight_fire)begin
   weight_pending<=1;pending_weight_tag<=backend_weight_tag;pending_weight_op<=wanted_op;
   pending_weight_tile<=wanted_ff_tile;pending_w2_tile<=wanted_w2_tile;
   pending_blocks<=0;weight_generation<=weight_generation+1'b1;
   if(wanted_op==7)w1_resident<=0;
  end
  if(backend_weight_block)pending_blocks<=pending_blocks+1'b1;
  if(backend_weight_done)begin
   weight_pending<=0;
   if(pending_weight_op==6)wo_loaded<=1;
   if(pending_weight_op==8)w2_loaded[pending_w2_tile]<=1;
   if(pending_weight_op==7 && !backend_weight_error && weight_pending &&
      backend_weight_done_tag==pending_weight_tag && pending_blocks==128)begin
    w1_resident<=1;w1_layer<={epoch,version};w1_tile<=pending_weight_tile;
   end
  end
 end
end
`ifndef SYNTHESIS
always @(posedge clk)if(child_reset)begin
 if(weight_fire && !backend_mode)$fatal(1,"pipeline weights overwritten before final Q/K/V release");
 if(backend_weight_done && (!weight_pending || backend_weight_done_tag!=pending_weight_tag || pending_blocks!=(pending_weight_op==8?64:128)))$fatal(1,"pipeline weight tag/count closure");
 if(ff_restart && ((read_pending || read_full) && read_packet_group==3))$fatal(1,"FF1 restarted with live A ingress");
 if(bank_write_fire && !bank_writer[1] && backend_mode && hq_owned[h_slot(selected_write_tag[15:9])] && hq_mask[h_slot(selected_write_tag[15:9])][selected_write_tag[1]])$fatal(1,"Hq slot overwritten before final FF1 consumer");
 if(bank_write_fire && bank_writer[1] && g_owned[g_slot(selected_write_tag[15:9])] && g_mask[g_slot(selected_write_tag[15:9])][selected_write_tag[3:1]])$fatal(1,"G slot overwritten before FF2 consumer");
end
`endif

// G extra slots alias C rows0..15 only after their final Wo input acceptance.
reg [6:0] retired_C_rows;
always @(posedge clk)begin
 if(!child_reset)retired_C_rows<=0;
 else if(matrix_input_done[2])retired_C_rows<=running_rows[2]+1'b1;
end
`ifndef SYNTHESIS
always @(posedge clk)if(child_reset && bank_write_fire && bank_writer[1] && retired_C_rows<dm_g_hq16_retired(selected_g_slot,selected_write_tag[3:1]))$fatal(1,"G overwrote C prefix before final Wo input");
`endif

`ifndef SYNTHESIS
always @(posedge clk)if(child_reset && bank_write_fire && !bank_writer[1] && backend_mode && h_slot(selected_write_tag[15:9])>=13 && retired_C_rows<25)$fatal(1,"Hq16 overwrote unconsumed C cells32..37");
`endif

`ifndef SYNTHESIS
always @(posedge clk)if(child_reset)begin
 if(pc_written>208 || pc_read>pc_written)$fatal(1,"retired XQ P queue capacity/ownership");
 if(pc_write_fire && (p_packet_row!={1'b0,pc_written[7:2]} || p_packet_block!=pc_written[1:0]))$fatal(1,"P queue source row/block order");
 if(bank_write_fire && !backend_mode && C_index>=pc_read && C_index<pc_written)$fatal(1,"C overwrote unconsumed P");
 if(backend_mode && (!pc_closed || pc_read!=pc_written))$fatal(1,"backend started with live retired-XQ P payload");
 if(weight_fire && wanted_op==7 && retired_C_rows<6)$fatal(1,"W1 overwrote live C prefix");
end
`endif
