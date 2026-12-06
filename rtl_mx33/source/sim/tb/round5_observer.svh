// Verification only: disjoint per-group cycle accounting, sampled at posedge.
// Group 0 includes projection while owner_p is asserted. No DUT signal is driven.
generate for(genvar r5g=0;r5g<5;r5g=r5g+1)begin: round5_waits
 longint unsigned counts[0:7];
 integer window=0,reason,previous_reason=-1,trace_file=0,trace_job=-1;
 reg trace_enabled;
 initial begin
  for(integer i=0;i<8;i=i+1)counts[i]=0;
  trace_enabled=$test$plusargs("r5_trace");
  if(trace_enabled)begin
   trace_file=$fopen($sformatf("wait_group_%0d.csv",r5g),"w");
   $fwrite(trace_file,"cycle,job,reason\n");
  end
 end
 final if(trace_file!=0)$fclose(trace_file);
 always @(posedge dut.kwt_clk)begin
  if(dut.u_kwt_engine.compute.layer.reset_clients)begin
   reason=7;
   if(dut.u_kwt_engine.compute.layer.matrix.issue[r5g])reason=0;
   else if(dut.u_kwt_engine.compute.layer.matrix.groups[r5g].running)begin
    if(!dut.u_kwt_engine.compute.layer.matrix.groups[r5g].advance)reason=1;
    else if(!dut.u_kwt_engine.compute.layer.owner_p && !(&dut.u_kwt_engine.compute.layer.matrix.groups[r5g].weight_available))reason=2;
    else if(dut.u_kwt_engine.compute.layer.matrix.groups[r5g].boundary_load)reason=3;
    else if(dut.u_kwt_engine.compute.layer.matrix.groups[r5g].block_index==0 && !(&dut.u_kwt_engine.compute.layer.matrix.groups[r5g].first_credit))reason=4;
   end else if((!dut.u_kwt_engine.compute.layer.phase_b_active && !(dut.u_kwt_engine.compute.layer.owner_p && r5g==0)) ||
               (dut.u_kwt_engine.compute.layer.owner_p && r5g!=0) ||
               (r5g<2 && !dut.u_kwt_engine.compute.layer.v_done && !dut.u_kwt_engine.compute.layer.owner_p && dut.u_kwt_engine.compute.layer.state!=9))reason=5;
   else if(dut.u_kwt_engine.compute.layer.owner_p && r5g==0)reason=6;
   else if(dut.u_kwt_engine.compute.layer.mc_valid[r5g] && !dut.u_kwt_engine.compute.layer.mc_ready[r5g])begin
    if(r5g>=2 && !dut.u_kwt_engine.compute.layer.matrix_weight_valid[r5g+1])reason=2;
    else reason=6;
   end else if(dut.u_kwt_engine.compute.layer.rows_issued[r5g]<99)reason=6;
   counts[reason]=counts[reason]+1;window=window+1;
   if(trace_enabled && (reason!=previous_reason || trace_job!=submissions-1))begin
    $fwrite(trace_file,"%0d,%0d,%0d\n",cycle,submissions-1,reason);
    previous_reason=reason;trace_job=submissions-1;
   end
  end
  if(dut.u_kwt_engine.compute.layer.done)begin
   if(counts[0]+counts[1]+counts[2]+counts[3]+counts[4]+counts[5]+counts[6]+counts[7]!=window)
    $fatal(1,"R5 cycle classification not conserved");
   $display("R5_WAIT job=%0d group=%0d window=%0d issue=%0d operator_wait=%0d weight_wait=%0d load_wait=%0d credit_wait=%0d stage_yield=%0d input_or_command_wait=%0d idle=%0d",submissions-1,r5g,window,counts[0],counts[1],counts[2],counts[3],counts[4],counts[5],counts[6],counts[7]);
   if(trace_enabled)$fwrite(trace_file,"%0d,%0d,end\n",cycle,submissions-1);
   for(integer i=0;i<8;i=i+1)counts[i]=0;
   window=0;previous_reason=-1;
  end
 end
end endgenerate

// Simultaneous live payload in the observed SRAM banks, A slots and shadow
// weights. data_audit_2 aliases data_audit_3 during Y ownership: count once.
// Excludes transport source copies and pipeline/result/control registers.
wire [31:0] r5_observed_payload_bits =
 $countones(data_audit_0.live)*32 +
 $countones(data_audit_1.live)*32 +
 $countones(data_audit_3.live)*32 +
 $countones(data_audit_4.live)*32 +
`ifndef KWT_V1_SHARED_TILES
 $countones(data_audit_5.live)*32 +
 $countones(data_audit_6.live)*32 +
`endif
 $countones(data_audit_7.live)*32 +
 $countones(data_audit_8.live)*32 +
 $countones(data_audit_9.live)*32 +
 $countones(data_audit_10.live)*32 +
 $countones(data_audit_11.live)*32 +
 $countones(data_audit_12.live)*32 +
 $countones(data_audit_13.live)*32 +
`ifdef KWT_Q0
 (dut.u_kwt_engine.compute.layer.preparation.raw_sink.pair_full?(dut.u_kwt_engine.compute.layer.preparation.raw_sink.pair_half?32:64):0) +
`else
 $countones(data_audit_14.live)*32 +
 $countones(data_audit_15.live)*32 +
`endif
`ifdef KWT_G0
 (dut.u_kwt_engine.compute.layer.main.ffn.direct.pair_used*64) +
`else
 $countones(data_audit_16.live)*32 +
 $countones(data_audit_17.live)*32 +
 $countones(data_audit_18.live)*32 +
 $countones(data_audit_19.live)*32 +
`endif
 $countones(data_audit_20.live)*32 +
 $countones(data_audit_21.live)*32 +
`ifndef KWT_S0
 $countones(data_audit_22.live)*32 +
 $countones(data_audit_22_hi.live)*32 +
 $countones(data_audit_23.live)*32 +
 $countones(data_audit_23_hi.live)*32 +
`endif
 $countones(data_audit_24.live)*24 +
 $countones(data_audit_25.live)*25 +
 $countones(data_audit_26.live)*17 +
 $countones(data_audit_27.live)*24 +
 $countones(data_audit_28.live)*25 +
 $countones(data_audit_29.live)*17 +
 $countones(data_audit_30.live)*32 +
 $countones(data_audit_31.live)*32 +
 $countones(data_audit_32.live)*32 +
 $countones(data_audit_33.live)*32 +
 $countones(data_audit_34.live)*29 +
 $countones(data_audit_35.live)*32 +
 $countones(data_audit_36.live)*32 +
 $countones(data_audit_37.live)*32 +
 $countones(data_audit_38.live)*32 +
 $countones(data_audit_39.live)*32 +
 $countones(data_audit_40.live)*32 +
 $countones(data_audit_41.live)*32 +
 $countones(data_audit_42.live)*29 +
 $countones(data_audit_43.live)*32 +
 $countones(data_audit_44.live)*32 +
 $countones(data_audit_45.live)*32 +
 $countones(data_audit_46.live)*32 +
 $countones(data_audit_47.live)*32 +
 $countones(audit_a_slots[0].live)*264 +
 $countones(audit_a_slots[1].live)*264 +
 $countones(audit_a_slots[2].live)*264 +
 $countones(audit_a_slots[3].live)*264 +
 $countones(audit_a_slots[4].live)*264 +
 $countones(audit_shadow[0].live)*264 +
 $countones(audit_shadow[1].live)*264;
integer r5_peak_bits=0,r5_peak_cycle=0,r5_bits_now=0;
longint unsigned r5_bit_cycles=0;
always @(negedge dut.kwt_clk)begin
 if(dut.u_kwt_engine.compute.layer.reset_clients)begin
  r5_bits_now=int'(r5_observed_payload_bits);
  for(integer b=0;b<16;b=b+1)r5_bits_now=r5_bits_now+$countones(bank_live[b])*264;
  if(r5_bits_now>r5_peak_bits)begin r5_peak_bits=r5_bits_now;r5_peak_cycle=cycle;end
  r5_bit_cycles=r5_bit_cycles+r5_bits_now;
 end
end
always @(posedge dut.kwt_clk)if(dut.u_kwt_engine.compute.layer.done)begin
 $display("R5_LIVE job=%0d peak_bits=%0d peak_bytes=%0d peak_cycle=%0d bit_cycles=%0d",submissions-1,r5_peak_bits,(r5_peak_bits+7)/8,r5_peak_cycle,r5_bit_cycles);
 r5_peak_bits=0;r5_peak_cycle=0;r5_bit_cycles=0;
end
