// Read-only physical V port, context and stage-handoff observations.
`define R5_V1_L dut.u_kwt_engine.compute.layer
 integer v1p_window=0,v1p_read_requests=0,v1p_read_grants=0,v1p_write_requests=0,v1p_write_grants=0,v1p_conflicts=0;
 integer v1p_read_wait=0,v1p_write_wait[0:1],v1p_max_read_wait=0,v1p_max_write_wait=0;
 integer v1p_peak_contexts[0:1],v1p_max_return[0:1],v1p_context_commands[0:1],v1p_scalars[0:1],v1p_statuses[0:1];
 integer v1p_partial_owners=0,v1p_pair_half_cycles=0;
 generate for(genvar v1l=0;v1l<2;v1l=v1l+1)begin: v1_quant_observations
  always @(posedge dut.kwt_clk)begin: context_rows
   integer owners,partial;
   if(!`R5_V1_L.reset_clients || (`R5_V1_L.preparation.client_start && `R5_V1_L.preparation.use_v))begin
    v1p_peak_contexts[v1l]=0;v1p_max_return[v1l]=0;v1p_context_commands[v1l]=0;v1p_scalars[v1l]=0;v1p_statuses[v1l]=0;
   end else if(`R5_V1_L.preparation.v_sink.busy)begin
    owners=0;partial=0;
    for(integer c=0;c<4;c=c+1)begin
     if(`R5_V1_L.quantizers[v1l].scalar_mode.quant.quant.state[c]!=0)owners=owners+1;
     if(`R5_V1_L.quantizers[v1l].scalar_mode.quant.quant.state[c]==1 && `R5_V1_L.quantizers[v1l].scalar_mode.quant.quant.loaded_index[c]==16)partial=partial+1;
    end
    if(owners>v1p_peak_contexts[v1l])v1p_peak_contexts[v1l]=owners;
    if(`R5_V1_L.quantizers[v1l].scalar_mode.quant.quant.used>v1p_max_return[v1l])v1p_max_return[v1l]=`R5_V1_L.quantizers[v1l].scalar_mode.quant.quant.used;
    if(`R5_V1_L.pool_cmd_valid[v1l] && `R5_V1_L.pool_cmd_ready[v1l])v1p_context_commands[v1l]=v1p_context_commands[v1l]+1;
    if(`R5_V1_L.pool_s_valid[v1l] && `R5_V1_L.pool_s_ready[v1l])v1p_scalars[v1l]=v1p_scalars[v1l]+1;
    if(`R5_V1_L.pool_status_valid[v1l] && `R5_V1_L.pool_status_ready[v1l])v1p_statuses[v1l]=v1p_statuses[v1l]+1;
   end
   if(`R5_V1_L.reset_clients && `R5_V1_L.prep_done && `R5_V1_L.preparation.use_v && `R5_V1_L.p_error==0)begin
    if(v1p_context_commands[v1l]!=128 || v1p_scalars[v1l]!=3168 || v1p_statuses[v1l]!=128 || v1p_peak_contexts[v1l]!=4 || v1p_max_return[v1l]>2)$fatal(1,"V1 quant owner ledger closure");
    $display("V1_CONTEXT job=%0d lane=%0d commands=%0d scalars=%0d statuses=%0d peak_contexts=%0d max_read_returns=%0d physical_payload_bytes=512 logical_v_payload_bytes=512 pair_adapter_bits=2",submissions-1,v1l,v1p_context_commands[v1l],v1p_scalars[v1l],v1p_statuses[v1l],v1p_peak_contexts[v1l],v1p_max_return[v1l]);
   end
  end
 end endgenerate
 always @(posedge dut.kwt_clk)begin: physical_port_rows
  if(!`R5_V1_L.reset_clients || (`R5_V1_L.preparation.client_start && `R5_V1_L.preparation.use_v))begin
   v1p_window=0;v1p_read_requests=0;v1p_read_grants=0;v1p_write_requests=0;v1p_write_grants=0;v1p_conflicts=0;
   v1p_read_wait=0;v1p_write_wait[0]=0;v1p_write_wait[1]=0;v1p_max_read_wait=0;v1p_max_write_wait=0;v1p_pair_half_cycles=0;
  end else if(`R5_V1_L.preparation.v_sink.busy)begin
   v1p_window=v1p_window+1;
   if(`R5_V1_L.preparation.v_pair_accepted!=0)v1p_pair_half_cycles=v1p_pair_half_cycles+1;
   if(`R5_V1_L.preparation.v_sink.tiles.read_wanted)v1p_read_requests=v1p_read_requests+1;
   if(`R5_V1_L.preparation.v_sink.tiles.read_fire)v1p_read_grants=v1p_read_grants+1;
   if(`R5_V1_L.preparation.v_sink.tiles.shared_conflict)v1p_conflicts=v1p_conflicts+1;
   if(`R5_V1_L.preparation.v_sink.tiles.read_wanted && !`R5_V1_L.preparation.v_sink.tiles.read_fire)v1p_read_wait=v1p_read_wait+1;else v1p_read_wait=0;
   if(v1p_read_wait>v1p_max_read_wait)v1p_max_read_wait=v1p_read_wait;
   for(integer l=0;l<2;l=l+1)begin
    if(`R5_V1_L.preparation.v_sink.tile_write_valid[l] && `R5_V1_L.preparation.v_sink.tiles.write_eligible[l])begin
     v1p_write_requests=v1p_write_requests+1;
     if(!`R5_V1_L.preparation.v_sink.tiles.w_ready[l])v1p_write_wait[l]=v1p_write_wait[l]+1;else v1p_write_wait[l]=0;
    end else v1p_write_wait[l]=0;
    if(`R5_V1_L.preparation.v_sink.tiles.write_fire[l])v1p_write_grants=v1p_write_grants+1;
    if(v1p_write_wait[l]>v1p_max_write_wait)v1p_max_write_wait=v1p_write_wait[l];
   end
   if(v1p_max_read_wait>1 || v1p_max_write_wait>1)$fatal(1,"V1 shared-bank arbitration exceeded one eligible competing cycle");
  end
  if(`R5_V1_L.reset_clients && `R5_V1_L.prep_done && `R5_V1_L.preparation.use_v && `R5_V1_L.p_error==0)begin
   if(v1p_read_grants!=3168 || v1p_write_grants!=6336 || `R5_V1_L.preparation.v_pair_accepted!=0)$fatal(1,"V1 physical-port or paired-producer closure");
   $display("V1_PORTS job=%0d window=%0d read_requests=%0d read_pair_grants=%0d write_requests=%0d write_scalar_grants=%0d bank_conflict_cycles=%0d max_read_arb_wait=%0d max_write_arb_wait=%0d pair_half_cycles=%0d",submissions-1,v1p_window,v1p_read_requests,v1p_read_grants,v1p_write_requests,v1p_write_grants,v1p_conflicts,v1p_max_read_wait,v1p_max_write_wait,v1p_pair_half_cycles);$fflush();
  end
 end
`undef R5_V1_L
