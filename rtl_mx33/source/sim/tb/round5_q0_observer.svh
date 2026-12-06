// Observe the real 64-bit Q0 pair register and every accepted scalar.
// Removed raw SRAM banks are absent rather than represented by zero-capacity
// SRAM instances. Their replacement payload is included in the R5 live sum.
`define Q0_RAW dut.u_kwt_engine.compute.layer.preparation.raw_sink
integer q0_pair_words=0,q0_scalar_words=0,q0_peak_bytes=0,q0_input_wait=0;
longint unsigned q0_byte_cycles=0;
reg q0_observing=0;
always @(posedge dut.kwt_clk)begin : q0_ownership
 integer live_bytes;
 if(!dut.kwt_rst_n)begin
  q0_observing=0;q0_pair_words=0;q0_scalar_words=0;q0_peak_bytes=0;q0_input_wait=0;q0_byte_cycles=0;
 end else if(`Q0_RAW.start_valid && `Q0_RAW.start_ready)begin
  q0_observing=1;q0_pair_words=0;q0_scalar_words=0;q0_peak_bytes=0;q0_input_wait=0;q0_byte_cycles=0;
 end else if(q0_observing)begin
  live_bytes=`Q0_RAW.pair_full?(`Q0_RAW.pair_half?4:8):0;
  if(`Q0_RAW.child_reset)begin
   if((q0_pair_words-q0_scalar_words)*4!=live_bytes)$fatal(1,"Q0 direct pair ownership not conserved");
   q0_byte_cycles=q0_byte_cycles+live_bytes;
   if(live_bytes>q0_peak_bytes)q0_peak_bytes=live_bytes;
   if(`Q0_RAW.p_valid && !`Q0_RAW.p_ready)q0_input_wait=q0_input_wait+1;
   if(`Q0_RAW.p_valid && `Q0_RAW.p_ready)q0_pair_words=q0_pair_words+2;
   for(integer lane=0;lane<2;lane=lane+1)
    if(`Q0_RAW.shared_s_valid[lane] && `Q0_RAW.shared_s_ready[lane])q0_scalar_words=q0_scalar_words+1;
  end
  if(`Q0_RAW.done)begin
   if(`Q0_RAW.error!=0 || q0_pair_words!=6336 || q0_scalar_words!=6336 || live_bytes!=0 ||
      `Q0_RAW.outputs!=198 || `Q0_RAW.statuses!=198 || q0_peak_bytes>8)$fatal(1,"Q0 projection accounting");
   $display("Q0_DIRECT_OWNERSHIP job=%0d op=%0d pair_words=%0d scalar_words=%0d packets=%0d statuses=%0d peak_bytes=%0d logical_bytes=8 register_bytes=8 byte_cycles=%0d input_wait=%0d",submissions-1,`Q0_RAW.op,q0_pair_words,q0_scalar_words,`Q0_RAW.outputs,`Q0_RAW.statuses,q0_peak_bytes,q0_byte_cycles,q0_input_wait);
   q0_observing=0;
  end
 end
end
`undef Q0_RAW
