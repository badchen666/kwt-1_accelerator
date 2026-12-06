// Read-only report witnesses. No DUT, stimulus, clock, or ready assignments.
`define RCL dut.u_kwt_engine.compute.layer
`define RCM dut.u_kwt_engine.compute.layer.matrix
`define RCN dut.u_kwt_engine.compute.layer.main
`define RCS dut.u_kwt_engine.compute.layer.main.score.softmax
localparam RCC_LN_CONTEXTS=2;
integer rcc_cache_file,rcc_task_file,rcc_job=-1;
integer rcc_prev_cycle=-1,rcc_begin=0,rcc_prev_job=-1;
reg [255:0] rcc_previous=0;
wire [3:0] rcc_input_op[0:7];
generate for(genvar rcc_core=0;rcc_core<4;rcc_core=rcc_core+1)begin: rcc_core_tasks
 integer previous_op=-1,first_cycle=0,last_cycle=-1;
 assign rcc_input_op[rcc_core]=`RCM.cores[rcc_core].active_core.dot.s_valid?
     `RCM.cores[rcc_core].active_core.dot.s_tag[19:16]:4'd0;
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n)begin
  if(`RCL.start_valid && `RCL.start_ready)begin previous_op=-1;first_cycle=0;last_cycle=-1;end
  if(`RCL.busy && submissions<=2)begin
   if(int'(rcc_input_op[rcc_core])!=previous_op)begin
    if(previous_op>=0)$fwrite(rcc_task_file,"%0d,%0d,%0d,%0d,%0d\n",submissions-1,rcc_core,first_cycle,`RCL.cycles,previous_op);
    first_cycle=int'(`RCL.cycles);previous_op=int'(rcc_input_op[rcc_core]);
   end
   last_cycle=int'(`RCL.cycles);
  end
  if(`RCL.done && submissions<=2 && previous_op>=0)begin
   $fwrite(rcc_task_file,"%0d,%0d,%0d,%0d,%0d\n",submissions-1,rcc_core,first_cycle,last_cycle+1,previous_op);previous_op=-1;
  end
 end
end endgenerate
generate for(genvar removed=4;removed<8;removed=removed+1)begin: removed_core_observation
 assign rcc_input_op[removed]=0;
end endgenerate
initial begin
 rcc_cache_file=$fopen("report_cache.csv","w");rcc_task_file=$fopen("report_core_tasks.csv","w");
 $fwrite(rcc_cache_file,"job,begin,end,packed_state\n");
 $fwrite(rcc_task_file,"job,core,begin,end,op\n");
end
final begin $fclose(rcc_cache_file);$fclose(rcc_task_file);end
// Byte-packed fields, interpreted exactly by the report exporter.
integer rcc_ln1,rcc_ln2,rcc_smdesc;
wire [255:0] rcc_sample={64'd0,
 8'(`RCL.state),8'(`RCL.projection),8'(`RCN.ff_tile),8'(`RCN.ff_group_base),
 8'(`RCN.residual_paths[1].path.norm.nbusy),8'(`RCN.residual_paths[1].path.norm.ibusy),8'(`RCN.residual_paths[1].path.norm.vbusy),
 8'(`RCN.residual_paths[0].path.norm.nbusy),8'(`RCN.residual_paths[0].path.norm.ibusy),8'(`RCN.residual_paths[0].path.norm.vbusy),
 8'(`RCS.norm_active),8'(`RCS.recip_phase!=0),8'(`RCS.exp_active),
 8'($countones(`RCN.y_rows)),8'($countones(`RCN.y_owned)),8'($countones(`RCN.h_rows)),8'($countones(`RCN.h_owned)),
 8'($countones(`RCN.x_rows)),8'($countones(`RCN.x_owned)),
 8'($countones(`RCS.exponent_used)),8'($countones(`RCS.input_used)),8'(rcc_smdesc),8'(rcc_ln2),8'(rcc_ln1)};
// Histograms cover all twelve complete layer-busy windows, not only the plotted two.
integer rcc_hist[0:7][0:16],rcc_cycles;
integer rcc_reads[0:7],rcc_writes[0:7],rcc_bank_conflicts[0:7];
integer rcc_lnr[0:1],rcc_lnw[0:1],rcc_lnnr[0:1],rcc_lnnw[0:1];
integer rcc_occ[0:7];
wire [1:0] rcc_nread,rcc_nwrite;
generate for(genvar rcc_n=0;rcc_n<2;rcc_n=rcc_n+1)begin: rcc_ln_ports
 assign rcc_nread[rcc_n]=`RCN.residual_paths[rcc_n].path.norm.normalized_memory.read_en;
 assign rcc_nwrite[rcc_n]=`RCN.residual_paths[rcc_n].path.norm.normalized_memory.write_en;
end endgenerate
always @*begin
 rcc_ln1=0;rcc_ln2=0;rcc_smdesc=0;
 for(integer i=0;i<RCC_LN_CONTEXTS;i=i+1)begin
  if(`RCN.residual_paths[0].path.norm.state[i]!=0)rcc_ln1=rcc_ln1+1;
  if(`RCN.residual_paths[1].path.norm.state[i]!=0)rcc_ln2=rcc_ln2+1;
 end
 for(integer i=0;i<4;i=i+1)if(`RCS.state[i]!=0)rcc_smdesc=rcc_smdesc+1;
 rcc_occ[0]=rcc_ln1;rcc_occ[1]=rcc_ln2;rcc_occ[2]=rcc_smdesc;
 rcc_occ[3]=$countones(`RCS.input_used);rcc_occ[4]=$countones(`RCS.exponent_used);
 rcc_occ[5]=$countones(`RCN.x_owned);rcc_occ[6]=$countones(`RCN.h_owned);rcc_occ[7]=$countones(`RCN.y_owned);
end
always @(posedge dut.kwt_clk)if(dut.kwt_rst_n)begin
 if(`RCL.start_valid && `RCL.start_ready)begin
  rcc_cycles=0;rcc_prev_cycle=-1;
  for(integer i=0;i<8;i=i+1)begin
   rcc_reads[i]=0;rcc_writes[i]=0;rcc_bank_conflicts[i]=0;
   for(integer n=0;n<=16;n=n+1)rcc_hist[i][n]=0;
  end
  for(integer n=0;n<2;n=n+1)begin rcc_lnr[n]=0;rcc_lnw[n]=0;rcc_lnnr[n]=0;rcc_lnnw[n]=0;end
 end
 if(`RCL.busy)begin
  rcc_cycles=rcc_cycles+1;
  for(integer i=0;i<8;i=i+1)begin
   if(rcc_occ[i]<0 || rcc_occ[i]>16)$fatal(1,"report occupancy outside physical/descriptor bound");
   rcc_hist[i][rcc_occ[i]]=rcc_hist[i][rcc_occ[i]]+1;
   if(`RCM.bank_read[i])rcc_reads[i]=rcc_reads[i]+1;
   if(`RCM.b_load_valid && `RCM.b_load_ready && !`RCM.b_load_shadow && `RCM.b_load_bank==i)rcc_writes[i]=rcc_writes[i]+1;
   if(`RCM.bank_read[i] && `RCM.b_load_valid && `RCM.b_load_ready && !`RCM.b_load_shadow && `RCM.b_load_bank==i)rcc_bank_conflicts[i]=rcc_bank_conflicts[i]+1;
  end
  for(integer i=0;i<2;i=i+1)begin
   if(rcc_nread[i])rcc_lnnr[i]=rcc_lnnr[i]+1;
   if(rcc_nwrite[i])rcc_lnnw[i]=rcc_lnnw[i]+1;
  end
  if(submissions<=2)begin
   if(rcc_prev_cycle<0)begin rcc_begin=int'(`RCL.cycles);rcc_previous=rcc_sample;rcc_prev_job=submissions-1;end
   else if(rcc_sample!=rcc_previous)begin
    $fwrite(rcc_cache_file,"%0d,%0d,%0d,%064x\n",submissions-1,rcc_begin,`RCL.cycles,rcc_previous);
    rcc_begin=int'(`RCL.cycles);rcc_previous=rcc_sample;
   end
   rcc_prev_cycle=int'(`RCL.cycles);
  end
 end
 if(`RCL.done && `RCL.error==0)begin
  if(submissions<=2 && rcc_prev_cycle>=0)$fwrite(rcc_cache_file,"%0d,%0d,%0d,%064x\n",submissions-1,rcc_begin,rcc_prev_cycle+1,rcc_previous);
  for(integer i=0;i<8;i=i+1)begin
   $display("RCC_BANK job=%0d bank=%0d cycles=%0d reads=%0d writes=%0d simultaneous=%0d",submissions-1,i,rcc_cycles,rcc_reads[i],rcc_writes[i],rcc_bank_conflicts[i]);
   for(integer n=0;n<=16;n=n+1)if(rcc_hist[i][n])$display("RCC_HIST job=%0d cache=%0d occupancy=%0d cycles=%0d",submissions-1,i,n,rcc_hist[i][n]);
  end
  for(integer i=0;i<2;i=i+1)$display("RCC_LN_PORT job=%0d path=%0d reads=%0d writes=%0d",submissions-1,i,rcc_lnnr[i],rcc_lnnw[i]);
 end
end
`undef RCL
`undef RCM
`undef RCN
`undef RCS
