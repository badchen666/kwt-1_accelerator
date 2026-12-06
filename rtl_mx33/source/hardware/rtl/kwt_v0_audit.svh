// Simulation-only end-to-end V0 ownership and work-count assertions.
 reg [6335:0] v0_seen;
 integer v0_commands,v0_blocks,v0_reads,v0_results,v0_packets,v0_allocs,v0_releases;
 integer v0_row_loads[0:98],v0_peak_tiles;
 always @(posedge clk)begin: v0_audit
  integer row,column,index,count;
  if(!reset_clients || (preparation.client_start && preparation.use_v))begin
   v0_seen=0;v0_commands=0;v0_blocks=0;v0_reads=0;v0_results=0;v0_packets=0;v0_allocs=0;v0_releases=0;v0_peak_tiles=0;
   for(integer r=0;r<99;r=r+1)v0_row_loads[r]=0;
  end else begin
   if(pc_valid && pc_ready && pc_op==3)begin
    if(pc_column_base[2:0]!=0 || matrix.groups[0].running)$fatal(1,"V0 invalid command/column group");
    v0_commands=v0_commands+1;
   end
   if(pa_valid && pa_ready && preparation.use_v)begin
    v0_blocks=v0_blocks+1;
    if(pa_block==1)v0_row_loads[preparation.source.load_row]=v0_row_loads[preparation.source.load_row]+1;
   end
   if(preparation.source_rvalid && preparation.source_rready && preparation.use_v)v0_reads=v0_reads+1;
   for(integer c=0;c<16;c=c+1)begin
    if(matrix_valid[c] && prep_matrix_ready[c] && matrix_tag[c][19:16]==3)begin
     row=matrix_tag[c][15:9];column=matrix_tag[c][8:1];index=row*64+column;
     if(row>=99 || column>=64 || v0_seen[index])$fatal(1,"V0 extra/duplicate FP32 dot row=%0d column=%0d",row,column);
     v0_seen[index]=1;v0_results=v0_results+1;
    end
   end
   for(integer l=0;l<2;l=l+1)
    if(preparation.v_packet_valid[l] && preparation.v_packet_ready[l])v0_packets=v0_packets+1;
   if(preparation.v_sink.busy)begin
    count=$countones(preparation.v_sink.tile_owners);if(count>v0_peak_tiles)v0_peak_tiles=count;
    if(preparation.v_sink.allocate_frame<32 && preparation.v_sink.alloc_ready)v0_allocs=v0_allocs+1;
    if(preparation.v_sink.tiles.pop && preparation.v_sink.tiles.m_last && preparation.v_sink.tiles.m_pair==3)v0_releases=v0_releases+1;
   end
   if(prep_done && preparation.use_v && p_error==0)begin
    if(v0_seen!={6336{1'b1}} || v0_results!=6336 || v0_commands!=792 || v0_blocks!=1584 || v0_reads!=2376 || v0_packets!=256 || v0_allocs!=32 || v0_releases!=32)$fatal(1,"V0 work-count closure cmds=%0d blocks=%0d reads=%0d fp32=%0d packets=%0d alloc=%0d release=%0d",v0_commands,v0_blocks,v0_reads,v0_results,v0_packets,v0_allocs,v0_releases);
    for(integer r=0;r<99;r=r+1)if(v0_row_loads[r]!=8)$fatal(1,"V0 input row reread count row=%0d count=%0d",r,v0_row_loads[r]);
    if(preparation.v_sink.tile_owners!=0 || preparation.v_sink.tiles.used!=0 || preparation.v_sink.tiles.pending || preparation.v_sink.tiles.reading || preparation.v_sink.feeding || preparation.v_sink.command_accepted!=0 || preparation.v_sink.scalar_accepted!=0 || !client_idle[1])$fatal(1,"V0 V/Y handoff before drain");
    $display("V0_WORK tag=%h commands=%0d input_rows=792 input_blocks=%0d input_read_beats=%0d unique_fp32=%0d packets=%0d tiles_allocated=%0d tiles_released=%0d peak_tiles=%0d workspace_bytes=2048",tag,v0_commands,v0_blocks,v0_reads,v0_results,v0_packets,v0_allocs,v0_releases,v0_peak_tiles);$fflush();
   end
  end
 end
