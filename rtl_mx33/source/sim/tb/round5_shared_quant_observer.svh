// Quant sharing counters use the full preparation/main windows. A reserved
// write grant without valid data is reported separately from a real SRAM write.
`define R5_SQ_L dut.u_kwt_engine.compute.layer
 initial begin
`ifdef KWT_S1
  if(`R5_SQ_L.shared_quant_payload.CROSS_PAIR!=1)$fatal(1,"S1 top-level pairing was not propagated");
`else
  if(`R5_SQ_L.shared_quant_payload.CROSS_PAIR!=0)$fatal(1,"S0 top-level pairing mismatch");
`endif
 end
 generate for(genvar sql=0;sql<4;sql=sql+1)begin: shared_quant_lane_observations
  integer window[0:1],cmds[0:1],inputs[0:1],input_valid_cycles[0:1],packets[0:1],statuses[0:1];
  integer read_requests[0:1],write_requests[0:1],read_grants[0:1],write_grants[0:1],reads[0:1],writes[0:1],empty_writes[0:1];
  integer read_wait=0,write_wait=0,max_read_wait[0:1],max_write_wait[0:1],max_returns[0:1],peak_slots[0:1];
  always @(posedge dut.kwt_clk)begin: sample_lane
   integer phase,owners;
   if(!dut.kwt_rst_n || (`R5_SQ_L.start_valid && `R5_SQ_L.start_ready))begin
    read_wait=0;write_wait=0;
    for(integer p=0;p<2;p=p+1)begin
     window[p]=0;cmds[p]=0;inputs[p]=0;input_valid_cycles[p]=0;packets[p]=0;statuses[p]=0;
     read_requests[p]=0;write_requests[p]=0;read_grants[p]=0;write_grants[p]=0;reads[p]=0;writes[p]=0;empty_writes[p]=0;
     max_read_wait[p]=0;max_write_wait[p]=0;max_returns[p]=0;peak_slots[p]=0;
    end
   end else if(`R5_SQ_L.reset_clients)begin
    phase=int'(`R5_SQ_L.v_done);window[phase]=window[phase]+1;
    if(`R5_SQ_L.pool_reset_n)begin
     if(`R5_SQ_L.pool_cmd_valid[sql] && `R5_SQ_L.pool_cmd_ready[sql])cmds[phase]=cmds[phase]+1;
     if(`R5_SQ_L.pool_s_valid[sql])input_valid_cycles[phase]=input_valid_cycles[phase]+1;
     if(`R5_SQ_L.pool_s_valid[sql] && `R5_SQ_L.pool_s_ready[sql])inputs[phase]=inputs[phase]+1;
     if(`R5_SQ_L.pool_m_valid[sql] && `R5_SQ_L.pool_m_ready[sql])packets[phase]=packets[phase]+1;
     if(`R5_SQ_L.pool_status_valid[sql] && `R5_SQ_L.pool_status_ready[sql])statuses[phase]=statuses[phase]+1;
     if(`R5_SQ_L.sq_read_request[sql])read_requests[phase]=read_requests[phase]+1;
     if(`R5_SQ_L.sq_write_request[sql])write_requests[phase]=write_requests[phase]+1;
     if(`R5_SQ_L.sq_read_grant[sql])read_grants[phase]=read_grants[phase]+1;
     if(`R5_SQ_L.sq_write_grant[sql])write_grants[phase]=write_grants[phase]+1;
     if(`R5_SQ_L.sq_read_fire[sql])reads[phase]=reads[phase]+1;
     if(`R5_SQ_L.sq_write_fire[sql])writes[phase]=writes[phase]+1;
     if(`R5_SQ_L.sq_write_grant[sql] && !`R5_SQ_L.sq_write_fire[sql])empty_writes[phase]=empty_writes[phase]+1;
     if(`R5_SQ_L.sq_read_request[sql] && !`R5_SQ_L.sq_read_grant[sql])read_wait=read_wait+1;else read_wait=0;
     if(`R5_SQ_L.sq_write_request[sql] && !`R5_SQ_L.sq_write_grant[sql])write_wait=write_wait+1;else write_wait=0;
     if(read_wait>max_read_wait[phase])max_read_wait[phase]=read_wait;
     if(write_wait>max_write_wait[phase])max_write_wait[phase]=write_wait;
     if(`R5_SQ_L.quantizers[sql].quant.quant.used>max_returns[phase])max_returns[phase]=`R5_SQ_L.quantizers[sql].quant.quant.used;
     owners=int'(`R5_SQ_L.quantizers[sql].quant.quant.state[0]!=0)+int'(`R5_SQ_L.quantizers[sql].quant.quant.state[1]!=0);
`ifdef KWT_V1_S_LOAN
     owners=owners+int'(`R5_SQ_L.quantizers[sql].quant.quant.state[2]!=0)+int'(`R5_SQ_L.quantizers[sql].quant.quant.state[3]!=0);
`endif
     if(owners>peak_slots[phase])peak_slots[phase]=owners;
    end else begin read_wait=0;write_wait=0;end
   end
   if(`R5_SQ_L.done && `R5_SQ_L.error==0)begin
    if(reads[0]+reads[1]!=(sql<2?19008:12672) || writes[0]+writes[1]!=(sql<2?19008:12672) || cmds[0]+cmds[1]!=(sql<2?623:396) || packets[0]+packets[1]!=cmds[0]+cmds[1] || statuses[0]+statuses[1]!=cmds[0]+cmds[1])$fatal(1,"Shared quant layer lane conservation");
    for(integer p=0;p<2;p=p+1)begin
`ifdef KWT_V1_S_LOAN
     if(max_read_wait[p]>3 || max_write_wait[p]>3 || max_returns[p]>2 || peak_slots[p]>(p==0 && sql<2?4:2))$fatal(1,"Loan quant lane credit/fairness bounds");
`else
     if(max_read_wait[p]>3 || max_write_wait[p]>3 || max_returns[p]>2 || peak_slots[p]>2)$fatal(1,"Shared quant lane credit/fairness bounds");
`endif
     $display("S0_LANE job=%0d lane=%0d phase=%0d window=%0d commands=%0d input_valid_cycles=%0d input_accepted=%0d packets=%0d statuses=%0d read_requests=%0d write_reservations=%0d read_grants=%0d write_grants=%0d real_reads=%0d real_writes=%0d empty_write_grants=%0d max_read_wait=%0d max_write_wait=%0d max_returns=%0d peak_slots=%0d",submissions-1,sql,p,window[p],cmds[p],input_valid_cycles[p],inputs[p],packets[p],statuses[p],read_requests[p],write_requests[p],read_grants[p],write_grants[p],reads[p],writes[p],empty_writes[p],max_read_wait[p],max_write_wait[p],max_returns[p],peak_slots[p]);
    end
   end
  end
 end
 for(genvar sqb=0;sqb<2;sqb=sqb+1)begin: shared_quant_bank_observations
`ifdef KWT_S1
  localparam OTHER=3-sqb;
`else
  localparam OTHER=sqb+2;
`endif
  integer window[0:1],requests[0:1],grants[0:1],reads[0:1],writes[0:1],conflicts[0:1],empty_writes[0:1];
  always @(posedge dut.kwt_clk)begin: sample_bank
   integer phase;
   if(!dut.kwt_rst_n || (`R5_SQ_L.start_valid && `R5_SQ_L.start_ready))begin
    for(integer p=0;p<2;p=p+1)begin window[p]=0;requests[p]=0;grants[p]=0;reads[p]=0;writes[p]=0;conflicts[p]=0;empty_writes[p]=0;end
   end else if(`R5_SQ_L.reset_clients)begin
    phase=int'(`R5_SQ_L.v_done);window[phase]=window[phase]+1;
    if(`R5_SQ_L.pool_reset_n)begin
     requests[phase]=requests[phase]+$countones(`R5_SQ_L.shared_quant_payload.banks[sqb].requests);
     grants[phase]=grants[phase]+$countones(`R5_SQ_L.shared_quant_payload.banks[sqb].grants);
     if($countones(`R5_SQ_L.shared_quant_payload.banks[sqb].requests)>1)conflicts[phase]=conflicts[phase]+1;
     if(`R5_SQ_L.shared_quant_payload.banks[sqb].rd)reads[phase]=reads[phase]+1;
     if(`R5_SQ_L.shared_quant_payload.banks[sqb].wr)writes[phase]=writes[phase]+1;
     if((`R5_SQ_L.sq_write_grant[sqb] && !`R5_SQ_L.sq_write_fire[sqb]) || (`R5_SQ_L.sq_write_grant[OTHER] && !`R5_SQ_L.sq_write_fire[OTHER]))empty_writes[phase]=empty_writes[phase]+1;
    end
   end
   if(`R5_SQ_L.done && `R5_SQ_L.error==0)begin
    if(reads[0]+reads[1]!=31680 || writes[0]+writes[1]!=31680)$fatal(1,"Shared quant physical bank operation conservation");
    for(integer p=0;p<2;p=p+1)begin
     if(grants[p]!=reads[p]+writes[p]+empty_writes[p] || grants[p]>window[p])$fatal(1,"Shared quant bank grant accounting");
     $display("S0_BANK job=%0d bank=%0d phase=%0d cross_pair=%0d window=%0d requests=%0d grants=%0d real_reads=%0d real_writes=%0d conflict_cycles=%0d empty_write_grants=%0d physical_bytes=512 logical_bytes=512",submissions-1,sqb,p,`R5_SQ_L.QUANT_CROSS_PAIR,window[p],requests[p],grants[p],reads[p],writes[p],conflicts[p],empty_writes[p]);$fflush();
    end
   end
  end
 end endgenerate
`ifdef KWT_V1_S_LOAN
 integer loan_acquires=0,loan_returns=0,loan_v_cycles=0,loan_excluded_cycles=0,loan_quiet_checks=0;
 reg loan_previous=0,loan_previous_pool_reset=0;
 always @(posedge dut.kwt_clk)begin
  if(!dut.kwt_rst_n || (`R5_SQ_L.start_valid && `R5_SQ_L.start_ready))begin
   loan_acquires=0;loan_returns=0;loan_v_cycles=0;loan_excluded_cycles=0;loan_quiet_checks=0;
   loan_previous=0;loan_previous_pool_reset=0;
  end else begin
   if(loan_previous!=`R5_SQ_L.loan_borrowed)begin
    if(`R5_SQ_L.loan_idle!=15 || (|`R5_SQ_L.sq_read_fire) || (|`R5_SQ_L.sq_write_fire))$fatal(1,"Layer loan changed with live owner or read tail");
    if(`R5_SQ_L.loan_borrowed)loan_acquires=loan_acquires+1;else loan_returns=loan_returns+1;
    loan_quiet_checks=loan_quiet_checks+1;
   end
   if(`R5_SQ_L.loan_borrowed)begin
    loan_v_cycles=loan_v_cycles+1;
    if((|`R5_SQ_L.loan_accept[3:2]) || (|`R5_SQ_L.sq_read_fire[3:2]) || (|`R5_SQ_L.sq_write_fire[3:2]) || `R5_SQ_L.v_done)$fatal(1,"Layer loan leaked normal-owner access");
    loan_excluded_cycles=loan_excluded_cycles+1;
   end
   if(loan_previous_pool_reset && !`R5_SQ_L.pool_reset_n && `R5_SQ_L.reset_clients && `R5_SQ_L.loan_idle!=15)$fatal(1,"Layer reset hid an undrained quant owner");
   loan_previous=`R5_SQ_L.loan_borrowed;loan_previous_pool_reset=`R5_SQ_L.pool_reset_n;
   if(`R5_SQ_L.done && `R5_SQ_L.error==0)begin
    if(loan_acquires!=1 || loan_returns!=1 || loan_quiet_checks!=2 || !`R5_SQ_L.loan_normal_ready || `R5_SQ_L.loan_borrowed || loan_v_cycles==0)$fatal(1,"Layer loan did not close ownership");
    $display("QUANT_LOAN job=%0d acquires=%0d returns=%0d quiet_checks=%0d borrowed_cycles=%0d excluded_cycles=%0d normal_ready=1 physical_bytes=1024",submissions-1,loan_acquires,loan_returns,loan_quiet_checks,loan_v_cycles,loan_excluded_cycles);$fflush();
   end
  end
 end
`endif
`undef R5_SQ_L
