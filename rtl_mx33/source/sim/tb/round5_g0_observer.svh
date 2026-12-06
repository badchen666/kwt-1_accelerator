// Actual post-GELU pair payload; removed banks do not contribute capacity.
`define G0_FFN dut.u_kwt_engine.compute.layer.main.ffn
`define G0_PAIR dut.u_kwt_engine.compute.layer.main.ffn.direct
integer g0_pair_words=0,g0_scalar_words=0,g0_peak_bytes=0,g0_input_wait=0;
longint unsigned g0_byte_cycles=0;
reg g0_printed=0;
always @(posedge dut.kwt_clk)begin : g0_ownership
 integer live_bytes;
 if(!dut.kwt_rst_n || !`G0_FFN.child_reset)begin
  g0_pair_words=0;g0_scalar_words=0;g0_peak_bytes=0;g0_input_wait=0;g0_byte_cycles=0;g0_printed=0;
 end else if(!g0_printed)begin
  live_bytes=`G0_PAIR.pair_used*8;
  if((g0_pair_words-g0_scalar_words)*4!=live_bytes)$fatal(1,"G0 direct pair ownership not conserved");
  g0_byte_cycles=g0_byte_cycles+live_bytes;if(live_bytes>g0_peak_bytes)g0_peak_bytes=live_bytes;
  if(`G0_PAIR.p_valid && !`G0_PAIR.p_ready)g0_input_wait=g0_input_wait+1;
  if(`G0_PAIR.p_valid && `G0_PAIR.p_ready)g0_pair_words=g0_pair_words+2;
  for(integer lane=0;lane<2;lane=lane+1)
   if(`G0_PAIR.shared_s_valid[lane] && `G0_PAIR.shared_s_ready[lane])g0_scalar_words=g0_scalar_words+2;
  if(`G0_PAIR.done)begin
   if(`G0_PAIR.error || g0_pair_words!=25344 || g0_scalar_words!=25344 || live_bytes!=0 || g0_peak_bytes>16 ||
    `G0_PAIR.outputs[0]!=396 || `G0_PAIR.outputs[1]!=396 || `G0_PAIR.statuses[0]!=396 || `G0_PAIR.statuses[1]!=396)
    $fatal(1,"G0 full layer projection accounting");
   $display("G2_DIRECT_OWNERSHIP job=%0d pair_words=%0d scalar_words=%0d packets=792 statuses=792 peak_bytes=%0d logical_bytes=16 register_bytes=16 byte_cycles=%0d input_wait=%0d",submissions-1,g0_pair_words,g0_scalar_words,g0_peak_bytes,g0_byte_cycles,g0_input_wait);
   g0_printed=1;
  end
 end
end
`undef G0_FFN
`undef G0_PAIR
