// V1: two16x8 sub-tiles; quant0/1 each retain four full32-element contexts.
 reg [15:0] tag;
 reg [5:0] allocate_frame,read_frame,write_frame[0:1];
 reg [4:0] write_row[0:1],read_pair;
 reg [1:0] write_pair[0:1],command_accepted,scalar_accepted;
 reg [11:0] written[0:1];reg [8:0] results,statuses;
 reg [7:0] lane_results[0:1],lane_statuses[0:1];reg feeding;
 wire child_reset=rst_n && busy && !cancel;
 function automatic [1:0] token_group(input [5:0] frame);
  token_group=frame<48?frame[5:4]:2'd3;
 endfunction
 function automatic [2:0] feature_group(input [5:0] frame);
  feature_group=frame<48?frame[3:1]:frame[2:0];
 endfunction
 function automatic half_group(input [5:0] frame);
  half_group=frame<48 && frame[0];
 endfunction
`ifdef KWT_SHARED_QUANT_POOL
 assign shared_reset_n=child_reset;assign shared_status_ready=2'b11;
`endif
 wire alloc_ready,read_ready,tile_valid,tile_last,tile_fault;
 wire [1:0] write_ready,tile_owners,legal;
 wire [31:0] tile_data[0:1],tile_tag;
 wire [4:0] tile_pair,tile_token;wire [5:0] tile_length;
 wire [1:0] write_tile={write_frame[1][0],write_frame[0][0]};
 wire [1:0] q_command_ready,q_input_ready,q_output_valid,q_status_valid;
 wire [1:0] q_status_code[0:1];wire [31:0] q_status_tag[0:1];
 wire [1:0] command_valid,scalar_valid;
 wire [1:0] command_fire=command_valid & q_command_ready,scalar_fire=scalar_valid & q_input_ready;
 wire needs_command=!tile_tag[10];
 wire command=tile_valid && tile_token==0 && !feeding && (!needs_command || (&(command_accepted | command_fire)));
 wire tile_ready=feeding && (&(scalar_accepted | scalar_fire));
 wire read_command=busy && read_frame<56;
 wire [4:0] global_pair={tile_tag[13:11],tile_pair[1:0]};
 wire [4:0] context_index={tile_tag[10],tile_token[3:0]};
 wire block_last=tile_last && (tile_tag[10] || tile_tag[15:14]==3);
 wire [5:0] block_length=tile_tag[15:14]==3?6'd3:6'd32;
 function automatic [31:0] expected_tag(input [7:0] count,input lane);
  expected_tag={tag,count[6:5],count[4:0],lane,8'b0};
 endfunction
 generate for(genvar l=0;l<2;l=l+1)begin: source_order
  wire [6:0] expected_row={token_group(write_frame[l]),5'b0}+{2'b0,half_group(write_frame[l]),4'b0}+{2'b0,write_row[l]};
  wire [5:0] expected_column={feature_group(write_frame[l]),3'b0}+{3'b0,write_pair[l],1'(l)};
  assign legal[l]=s_row[l]==expected_row && s_column[l]==expected_column;
  assign s_ready[l]=child_reset && write_frame[l]<56 && legal[l] && write_ready[l];
  assign v_cmd_context[l]=tile_pair[1:0];assign v_s_context[l]=tile_pair[1:0];assign v_s_index[l]=context_index;
 end endgenerate
 wire [1:0] write_fire=s_valid & s_ready;
 wire [1:0] tile_write_valid=s_valid & legal & {2{child_reset}} & {write_frame[1]<56,write_frame[0]<56};
`ifdef KWT_V1_I
 localparam SHARED_TILE_BANKS=0;
`else
 localparam SHARED_TILE_BANKS=1;
`endif
 kwt_v_tile #(.COLUMNS(8),.TILE_ROWS(16),.SHARE_BANKS(SHARED_TILE_BANKS)) tiles(
  .vy_owner(vy_owner),.vy_read_en(vy_read_en),.vy_write_en(vy_write_en),.vy_read_address(vy_read_address),.vy_write_address(vy_write_address),.vy_write_data(vy_write_data),.vy_read_data(vy_read_data),
  .clk(clk),.rst_n(child_reset),.alloc_valid(busy && allocate_frame<56),.alloc_ready(alloc_ready),.alloc_slot(allocate_frame[0]),
  .alloc_rows(token_group(allocate_frame)==3?6'd3:6'd16),.alloc_tag({tag,token_group(allocate_frame),feature_group(allocate_frame),half_group(allocate_frame),10'b0}),
  .w_valid(tile_write_valid),.w_ready(write_ready),.w_tile(write_tile),.w_data(s_data),
  .cmd_valid(read_command),.cmd_ready(read_ready),.cmd_tile(read_frame[0]),.cmd_pair(read_pair),
  .m_valid(tile_valid),.m_ready(tile_ready),.m_data(tile_data),.m_tag(tile_tag),.m_pair(tile_pair),.m_token(tile_token),.m_length(tile_length),.m_last(tile_last),.owned_tiles(tile_owners),.fault(tile_fault));
 generate for(genvar l=0;l<2;l=l+1)begin: quantizers
  assign command_valid[l]=child_reset && tile_valid && tile_token==0 && needs_command && !feeding && !command_accepted[l];
  assign scalar_valid[l]=child_reset && tile_valid && feeding && !scalar_accepted[l];
`ifdef KWT_SHARED_QUANT_POOL
  assign shared_cmd_valid[l]=command_valid[l];assign q_command_ready[l]=shared_cmd_ready[l];
  assign shared_cmd_length[l]=block_length;assign shared_cmd_tag[l]={tile_tag[31:14],global_pair,1'(l),8'b0};
  assign shared_s_valid[l]=scalar_valid[l];assign q_input_ready[l]=shared_s_ready[l];assign shared_s_data[l]=tile_data[l];assign shared_s_last[l]=block_last;
  assign q_output_valid[l]=shared_m_valid[l];assign m_data[l]=shared_m_data[l];assign m_tag[l]=shared_m_tag[l];assign shared_m_ready[l]=m_ready[l] && child_reset;
  assign q_status_valid[l]=shared_status_valid[l];assign q_status_code[l]=shared_status_code[l];assign q_status_tag[l]=shared_status_tag[l];
`else
  kwt_v1_quant_block quant(.clk(clk),.rst_n(child_reset),.v_mode(1'b1),.v_cmd_context(v_cmd_context[l]),.v_s_context(v_s_context[l]),.v_s_index(v_s_index[l]),
   .cmd_valid(command_valid[l]),.cmd_ready(q_command_ready[l]),.cmd_length(block_length),.cmd_tag({tile_tag[31:14],global_pair,1'(l),8'b0}),
   .s_valid(scalar_valid[l]),.s_ready(q_input_ready[l]),.s_data(tile_data[l]),.s_last(block_last),
   .m_valid(q_output_valid[l]),.m_ready(m_ready[l] && child_reset),.m_data(m_data[l]),.m_tag(m_tag[l]),
   .status_valid(q_status_valid[l]),.status_ready(1'b1),.status_code(q_status_code[l]),.status_tag(q_status_tag[l]));
`endif
  assign m_valid[l]=q_output_valid[l] && child_reset;
 end endgenerate
 wire bad_packet=(m_valid[0] && m_ready[0] && (lane_results[0]>=128 || m_tag[0]!=expected_tag(lane_results[0],0))) ||
  (m_valid[1] && m_ready[1] && (lane_results[1]>=128 || m_tag[1]!=expected_tag(lane_results[1],1)));
 wire bad_status=(q_status_valid[0] && (lane_statuses[0]>=128 || q_status_code[0]!=0 || q_status_tag[0]!=expected_tag(lane_statuses[0],0))) ||
  (q_status_valid[1] && (lane_statuses[1]>=128 || q_status_code[1]!=0 || q_status_tag[1]!=expected_tag(lane_statuses[1],1)));
 assign start_ready=!busy;
 always @(posedge clk)begin
  if(!rst_n)begin
   busy<=0;done<=0;error<=0;tag<=0;allocate_frame<=0;read_frame<=0;read_pair<=0;results<=0;statuses<=0;feeding<=0;command_accepted<=0;scalar_accepted<=0;
   for(integer l=0;l<2;l=l+1)begin written[l]<=0;write_frame[l]<=0;write_row[l]<=0;write_pair[l]<=0;lane_results[l]<=0;lane_statuses[l]<=0;end
  end else begin
   done<=0;
   if(start_valid && start_ready)begin
    busy<=1;error<=0;tag<=start_tag;allocate_frame<=0;read_frame<=0;read_pair<=0;results<=0;statuses<=0;feeding<=0;command_accepted<=0;scalar_accepted<=0;
    for(integer l=0;l<2;l=l+1)begin written[l]<=0;write_frame[l]<=0;write_row[l]<=0;write_pair[l]<=0;lane_results[l]<=0;lane_statuses[l]<=0;end
   end else if(busy)begin
    if(allocate_frame<56 && alloc_ready)allocate_frame<=allocate_frame+1'b1;
    if(read_command && read_ready)begin if(read_pair==3)begin read_pair<=0;read_frame<=read_frame+1'b1;end else read_pair<=read_pair+1'b1;end
    for(integer l=0;l<2;l=l+1)begin
     if(write_fire[l])begin
      written[l]<=written[l]+1'b1;
      if(write_pair[l]==3)begin
       write_pair[l]<=0;
       if(write_row[l]==(token_group(write_frame[l])==3?2:15))begin write_row[l]<=0;write_frame[l]<=write_frame[l]+1'b1;end
       else write_row[l]<=write_row[l]+1'b1;
      end else write_pair[l]<=write_pair[l]+1'b1;
     end
     if(m_valid[l] && m_ready[l])lane_results[l]<=lane_results[l]+1'b1;
     if(q_status_valid[l])lane_statuses[l]<=lane_statuses[l]+1'b1;
    end
    if(!feeding)command_accepted<=command_accepted | command_fire;
    if(command)begin feeding<=1;command_accepted<=0;scalar_accepted<=0;end
    if(feeding)scalar_accepted<=scalar_accepted | scalar_fire;
    if(tile_valid && tile_ready)begin scalar_accepted<=0;if(tile_last)feeding<=0;end
    results<=results+(m_valid[0] && m_ready[0])+(m_valid[1] && m_ready[1]);statuses<=statuses+q_status_valid[0]+q_status_valid[1];
    if(results==256 && statuses==256 && read_frame==56 && allocate_frame==56 && tile_owners==0 && !tile_valid && !feeding && command_accepted==0 && scalar_accepted==0)begin busy<=0;done<=1;end
    if(tile_fault || bad_packet || bad_status)begin busy<=0;done<=1;error<=2;end
    if((s_valid[0] && written[0]<3168 && !legal[0]) || (s_valid[1] && written[1]<3168 && !legal[1]))begin busy<=0;done<=1;error<=1;end
    if(cancel)begin busy<=0;done<=1;error<=3;end
   end
  end
 end
