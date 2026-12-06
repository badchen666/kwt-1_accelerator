// Simulation-only end-to-end V1 ownership and work-count assertions.
`ifdef KWT_V1_I
 localparam V1_WORKSPACE_BYTES=2048;
`else
 localparam V1_WORKSPACE_BYTES=1024;
`endif
 reg [6335:0] v1_seen;
 integer v1_commands,v1_blocks,v1_reads,v1_results,v1_packets,v1_allocs,v1_releases;
 integer v1_row_loads[0:98],v1_peak_tiles;
 always @(posedge clk)begin: v1_audit
  integer row,column,index,count;
  if(!reset_clients || (preparation.client_start && preparation.use_v))begin
   v1_seen=0;v1_commands=0;v1_blocks=0;v1_reads=0;v1_results=0;v1_packets=0;v1_allocs=0;v1_releases=0;v1_peak_tiles=0;
   for(integer r=0;r<99;r=r+1)v1_row_loads[r]=0;
  end else begin
   if(pc_valid && pc_ready && pc_op==3)begin
    if(pc_column_base[2:0]!=0 || matrix.groups[0].running)$fatal(1,"V1 invalid command/column group");
    v1_commands=v1_commands+1;
   end
   if(pa_valid && pa_ready && preparation.use_v)begin
    v1_blocks=v1_blocks+1;
    if(pa_block==1)v1_row_loads[preparation.source.load_row]=v1_row_loads[preparation.source.load_row]+1;
   end
   if(preparation.resident_read_valid && preparation.resident_read_ready && preparation.use_v)v1_reads=v1_reads+1;
   for(integer c=0;c<16;c=c+1)begin
    if(matrix_valid[c] && prep_matrix_ready[c] && matrix_tag[c][19:16]==3)begin
     row=matrix_tag[c][15:9];column=matrix_tag[c][8:1];index=row*64+column;
     if(row>=99 || column>=64 || v1_seen[index])$fatal(1,"V1 extra/duplicate FP32 dot row=%0d column=%0d",row,column);
     v1_seen[index]=1;v1_results=v1_results+1;
    end
   end
   for(integer l=0;l<2;l=l+1)
    if(preparation.v_packet_valid[l] && preparation.v_packet_ready[l])v1_packets=v1_packets+1;
   if(preparation.v_sink.busy)begin
    count=$countones(preparation.v_sink.tile_owners);if(count>v1_peak_tiles)v1_peak_tiles=count;
    if(preparation.v_sink.allocate_frame<56 && preparation.v_sink.alloc_ready)v1_allocs=v1_allocs+1;
    if(preparation.v_sink.tiles.pop && preparation.v_sink.tiles.m_last && preparation.v_sink.tiles.m_pair==3)v1_releases=v1_releases+1;
   end
   if(prep_done && preparation.use_v && p_error==0)begin
    if(v1_seen!={6336{1'b1}} || v1_results!=6336 || v1_commands!=792 || v1_blocks!=1584 || v1_reads!=1584 || v1_packets!=256 || v1_allocs!=56 || v1_releases!=56)$fatal(1,"V1 work-count closure cmds=%0d blocks=%0d reads=%0d fp32=%0d packets=%0d alloc=%0d release=%0d",v1_commands,v1_blocks,v1_reads,v1_results,v1_packets,v1_allocs,v1_releases);
    for(integer r=0;r<99;r=r+1)if(v1_row_loads[r]!=8)$fatal(1,"V1 input row reread count row=%0d count=%0d",r,v1_row_loads[r]);
    if(preparation.v_sink.tile_owners!=0 || preparation.v_sink.tiles.used!=0 || preparation.v_sink.tiles.pending || preparation.v_sink.tiles.reading || preparation.v_sink.feeding || preparation.v_sink.command_accepted!=0 || preparation.v_sink.scalar_accepted!=0 || !client_idle[1])$fatal(1,"V1 V/Y handoff before drain");
    $display("V1_WORK tag=%h commands=%0d input_rows=792 input_blocks=%0d input_bank_blocks=%0d shared_input_read_beats=0 unique_fp32=%0d packets=%0d tiles_allocated=%0d tiles_released=%0d peak_tiles=%0d workspace_bytes=%0d",tag,v1_commands,v1_blocks,v1_reads,v1_results,v1_packets,v1_allocs,v1_releases,v1_peak_tiles,V1_WORKSPACE_BYTES);$fflush();
   end
  end
 end

 generate for(genvar v1q=0;v1q<2;v1q=v1q+1)begin: v1_context_audit
  always @(posedge clk)if(reset_clients && prep_done && preparation.use_v && p_error==0)begin
   for(integer c=0;c<4;c=c+1)if(quantizers[v1q].scalar_mode.quant.quant.state[c]!=0)$fatal(1,"V1 V/Y handoff with live quant context");
   if(quantizers[v1q].scalar_mode.quant.quant.used!=0 || quantizers[v1q].scalar_mode.quant.quant.pending || quantizers[v1q].scalar_mode.quant.m_valid)$fatal(1,"V1 V/Y handoff with pending quant packet/return");
  end
 end endgenerate
