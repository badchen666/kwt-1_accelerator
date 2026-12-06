// Own P0 register payload and the unchanged 99->4x32 probability protocol.
`define P0_SM dut.u_kwt_engine.compute.layer.main.score.softmax
reg [31:0] p0_owned[0:1];reg p0_printed=0;
integer p0_written=0,p0_read=0,p0_output=0,p0_padding=0,p0_blocks=0,p0_rows=0,p0_peak_bits=0,p0_output_wait=0;
longint unsigned p0_bit_cycles=0;
always @(posedge dut.kwt_clk)begin : p0_ownership
 integer live_bits,bank,address;
 if(!dut.kwt_rst_n || !`P0_SM.rst_n)begin
  p0_owned[0]=0;p0_owned[1]=0;p0_printed=0;p0_written=0;p0_read=0;p0_output=0;
  p0_padding=0;p0_blocks=0;p0_rows=0;p0_peak_bits=0;p0_output_wait=0;p0_bit_cycles=0;
 end else if(!p0_printed)begin
  live_bits=($countones(p0_owned[0])+$countones(p0_owned[1]))*17;
  if(live_bits>1088 || live_bits!=(p0_written-(p0_output-p0_padding))*17)$fatal(1,"P0 register ownership not conserved");
  if(live_bits>p0_peak_bits)p0_peak_bits=live_bits;p0_bit_cycles=p0_bit_cycles+live_bits;
  if(`P0_SM.m_valid && !`P0_SM.m_ready)p0_output_wait=p0_output_wait+1;
  if(`P0_SM.norm_accept)begin
   bank=int'(`P0_SM.p_allocate);address=int'(`P0_SM.p_input_index);
   if(p0_owned[bank][address])$fatal(1,"P0 unconsumed probability overwrite");
   p0_owned[bank][address]=1;p0_written=p0_written+1;
   if(address==31 || `P0_SM.norm_read_index==98)p0_blocks=p0_blocks+1;
  end
  if(`P0_SM.p_payload_read)begin
   if(!p0_owned[`P0_SM.p_retire][`P0_SM.p_issue_index[4:0]])$fatal(1,"P0 unowned probability read");
   p0_read=p0_read+1;
  end
  if(`P0_SM.m_valid && `P0_SM.m_ready)begin
   bank=int'(`P0_SM.p_retire);address=int'(`P0_SM.p_output_index);p0_output=p0_output+1;
   if(address<int'(`P0_SM.p_length[bank]))begin
    if(!p0_owned[bank][address])$fatal(1,"P0 missing probability on retirement");p0_owned[bank][address]=0;
   end else begin
    if(`P0_SM.output_probability!=0 || `P0_SM.m_data!==8'h80)$fatal(1,"P0 padded probability is not zero");
    p0_padding=p0_padding+1;
   end
  end
  if(`P0_SM.status_valid && `P0_SM.status_ready)begin
   if(`P0_SM.status_code!=0)$fatal(1,"P0 full numerical row status");p0_rows=p0_rows+1;
   if(p0_rows==99)begin
    if(p0_written!=9801 || p0_read!=9801 || p0_output!=12672 || p0_padding!=2871 || p0_blocks!=396 ||
     p0_owned[0]!=0 || p0_owned[1]!=0)$fatal(1,"P0 full layer register accounting");
    $display("P0_REGISTER_OWNERSHIP job=%0d probabilities=%0d reads=%0d output_bytes=%0d padding_bytes=%0d blocks=%0d rows=%0d peak_live_bits=%0d logical_bits=1088 payload_register_bits=1088 return_register_bits=34 bit_cycles=%0d output_wait=%0d",submissions-1,p0_written,p0_read,p0_output,p0_padding,p0_blocks,p0_rows,p0_peak_bits,p0_bit_cycles,p0_output_wait);
    p0_printed=1;
   end
  end
 end
end
`undef P0_SM
