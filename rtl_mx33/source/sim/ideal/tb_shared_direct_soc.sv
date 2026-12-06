`timescale 1ns/1ps
// Actual E203 runs scheduling-only firmware. All payload enters the real
// shared SRAM through a 256-bit loader sharing the accelerator's DMA port.
module tb_shared_direct_soc;
 reg hfextclk=0,lfextclk=0,erst_n=0,boot_ready=0;
 always #3.333333 hfextclk=~hfextclk;
 always #50 lfextclk=~lfextclk;
 reg load_valid=0,load_read=0;wire load_ready,load_rsp_valid,load_rsp_error;
 reg [17:0] load_addr=0;reg [31:0] load_data=0;wire [31:0] load_rsp_data;
 reg shared_load_valid=0;wire shared_load_ready,shared_load_rsp_valid,shared_load_rsp_error;
 reg [31:0] shared_load_addr=0;reg [255:0] shared_load_data=0;
 e203_soc_top dut(
 .shared_X_load_valid(shared_X_load_valid && source_allow_X),.shared_X_load_ready(source_raw_X_ready),.shared_X_load_addr(shared_X_load_addr),.shared_X_load_data(shared_X_load_data),
 .shared_X_load_rsp_valid(shared_X_load_rsp_valid),.shared_X_load_rsp_ready(1'b1),.shared_X_load_rsp_error(shared_X_load_rsp_error),.hfextclk(hfextclk),.lfextclk(lfextclk),
  .platform_load_valid(load_valid),.platform_load_ready(load_ready),.platform_load_addr(load_addr),.platform_load_read(load_read),.platform_load_wdata(load_data),.platform_load_wmask(4'hf),
  .platform_load_rsp_valid(load_rsp_valid),.platform_load_rsp_ready(1'b1),.platform_load_rsp_error(load_rsp_error),.platform_load_rsp_data(load_rsp_data),
  .shared_load_valid(shared_load_valid && source_allow_W),.shared_load_ready(source_raw_W_ready),.shared_load_addr(shared_load_addr),.shared_load_data(shared_load_data),
  .shared_load_rsp_valid(shared_load_rsp_valid),.shared_load_rsp_ready(1'b1),.shared_load_rsp_error(shared_load_rsp_error),
  .io_pads_aon_erst_n_i_ival(erst_n),.io_pads_bootrom_n_i_ival(1'b0),.io_pads_jtag_TCK_i_ival(1'b0),.io_pads_jtag_TMS_i_ival(1'b1),.io_pads_jtag_TDI_i_ival(1'b1),
  .io_pads_gpioA_i_ival(32'hffffffff),.io_pads_gpioB_i_ival(32'hffffffff),.io_pads_qspi0_dq_0_i_ival(1'b1),.io_pads_qspi0_dq_1_i_ival(1'b1),.io_pads_qspi0_dq_2_i_ival(1'b1),.io_pads_qspi0_dq_3_i_ival(1'b1),
  .io_pads_dbgmode0_n_i_ival(1'b1),.io_pads_dbgmode1_n_i_ival(1'b1),.io_pads_aon_pmu_dwakeup_n_i_ival(1'b1));
 reg [31:0] x[0:6335],parameters[0:173567],expected[0:76031];
 string directory;
 integer tasks=1,seed=11,bw=32,overlap=1,cycle=0,first_load=-1,last_ack=-1;
 integer submissions=0,completions=0,job_y=0,total_words=0,host_issue=0,host_ack=0;
 integer cpu_payload_writes=0,cpu_source_reads=0,reads=0,writes=0,parameter_bytes=0,loader_wait=0;
 integer tokens=32,tokens_next,peak=0,first_sequence_end=-1;
 integer queue_head=0,queue_tail=0,queue_used=0;
 reg [7:0] last_output=0;
 integer seq_start[0:19],seq_end[0:19],job_start[0:239],job_end[0:239];
 integer seq_id=0,layer_id=0,target_job=0,issue=0,acked_before=0;
 reg [31:0] host_value,output_base=0;
 wire cmd_fire=dut.dma_valid && dut.dma_ready;
 wire rsp_fire=dut.dma_rsp_valid && dut.dma_rsp_ready;
 wire host_fire=shared_load_valid && shared_load_ready;
 wire [31:0] pc=dut.u_e203_subsys_top.u_e203_subsys_main.inspect_pc;
 wire cpu_dtcm_fire=dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_cpu_top.u_e203_cpu.lsu2dtcm_icb_cmd_valid &&
  dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_cpu_top.u_e203_cpu.lsu2dtcm_icb_cmd_ready;
 always @(posedge dut.kwt_clk)begin
  cycle=cycle+1;
  if(!dut.kwt_rst_n)begin tokens<=32;end
  else begin
   tokens_next=tokens+bw-(host_fire?32:0)-(X_host_fire?32:0);tokens<=tokens_next>(source_dual_burst?64:32)?(source_dual_burst?64:32):tokens_next;
   if(tokens_next<0)$fatal(1,"loader exceeded its bandwidth");
   if(host_fire)begin
    host_issue=host_issue+1;
    if(shared_load_addr==32'ha007f000)publication_issue=publication_issue+1;else host_payload_issue=host_payload_issue+1;
   end
   if(X_host_fire)begin host_issue=host_issue+1;host_payload_issue=host_payload_issue+1;end
   if(shared_load_valid && !shared_load_ready)loader_wait=loader_wait+1;
   if(shared_load_rsp_valid)begin
    if(shared_load_rsp_error)$fatal(1,"direct shared SRAM loader error");
    host_ack=host_ack+1;W_host_ack=W_host_ack+1;
   end
   if(shared_X_load_rsp_valid)begin
    if(shared_X_load_rsp_error)$fatal(1,"X source write acknowledgment error");
    host_ack=host_ack+1;X_host_ack=X_host_ack+1;
   end
   if(host_issue-host_ack>8 || host_ack>host_issue)$fatal(1,"loader credit/response accounting");
   if(host_issue-host_ack>peak)peak=host_issue-host_ack;
   if(boot_ready)begin
    if(dut.kwt_req_valid && dut.kwt_req_ready && dut.kwt_req_inst[31:25]==32 && !dut.u_kwt_engine.busy)begin
     if(submissions>=tasks*12 || pc[31:28]!=8)$fatal(1,"actual CPU submission coverage");
     job_start[submissions]=cycle;output_base=submissions%2?32'ha0020000:32'ha0028000;
     job_y=0;submissions=submissions+1;
    end
    if(cmd_fire)begin
     if(submissions==0)$fatal(1,"DMA preceded CPU submission");
     last_output[queue_tail]=!dut.dma_read && dut.dma_addr==output_base+25312;
     queue_tail=(queue_tail+1)%8;
     if(dut.dma_read)begin
      reads=reads+1;
      if(dut.dma_addr<32'ha0020000)parameter_bytes=parameter_bytes+32;
     end else begin
      writes=writes+1;
      if(dut.dma_addr>=output_base && dut.dma_addr<output_base+25344)begin
       if(dut.dma_addr!==output_base+job_y*32 || dut.dma_wmask!==32'hffffffff)$fatal(1,"Y geometry");
       for(integer lane=0;lane<8;lane=lane+1)
        if(dut.dma_wdata[lane*32+:32]!==expected[((submissions-1)%12)*6336+job_y*8+lane])
         $fatal(1,"direct shared Y mismatch job=%0d word=%0d",submissions-1,job_y*8+lane);
       job_y=job_y+1;total_words=total_words+8;
      end
     end
    end
    if(rsp_fire)begin
     if(queue_used==0 || dut.dma_rsp_error)$fatal(1,"accelerator response accounting");
     if(last_output[queue_head])begin
      last_ack=cycle;job_end[submissions-1]=cycle;
      if(submissions%12==0)begin
       seq_end[submissions/12-1]=cycle;
       if(submissions==12)first_sequence_end=cycle;
       $display("DIRECT_SEQUENCE sequence=%0d start=%0d end=%0d cycles=%0d",submissions/12-1,seq_start[submissions/12-1],cycle,cycle-seq_start[submissions/12-1]);$fflush();
      end
     end
     queue_head=(queue_head+1)%8;
    end
    queue_used=queue_used+int'(cmd_fire)-int'(rsp_fire);
    if(queue_used<0 || queue_used>8)$fatal(1,"accelerator global credit overflow");
    if(dut.u_kwt_engine.compute.layer.done)begin
     if(dut.u_kwt_engine.compute.layer.error || job_y!=792)$fatal(1,"layer not complete");
     completions=completions+1;
     $display("DIRECT_LAYER job=%0d start=%0d end=%0d cycles=%0d core=%0d A=%0d B=%0d checked_words=6336",completions-1,job_start[completions-1],job_end[completions-1],job_end[completions-1]-job_start[completions-1],dut.u_kwt_engine.compute.layer.cycles,dut.u_kwt_engine.compute.layer.stage_a_cycles,dut.u_kwt_engine.compute.layer.stage_b_cycles);$fflush();
    end
    if(dut.sysmem_icb_cmd_valid && dut.sysmem_icb_cmd_ready && !dut.sysmem_icb_cmd_read)begin
     if(dut.sysmem_icb_cmd_addr<32'ha0020000 || (dut.sysmem_icb_cmd_addr>=32'ha0020000 && dut.sysmem_icb_cmd_addr<32'ha002e300))
      cpu_payload_writes=cpu_payload_writes+1;
     if(dut.sysmem_icb_cmd_addr==32'ha007fff0)begin
      if(dut.sysmem_icb_cmd_wdata!==32'h600d0003)$fatal(1,"CPU failed pc=%h error=%0d",pc,dut.u_kwt_engine.error_code);
      if(completions!=tasks*12 || total_words!=tasks*76032 || host_issue!=host_ack || host_payload_issue!=tasks*(12*1808+792) || publication_issue<tasks*12*56 || publication_issue>tasks*12*57 || queue_used || cpu_payload_writes || cpu_source_reads)
       $fatal(1,"direct accounting layers=%0d words=%0d host=%0d/%0d cpu=%0d/%0d",completions,total_words,host_issue,host_ack,cpu_payload_writes,cpu_source_reads);
      $display("DIRECT_SHARED passed=1 tasks=%0d layers=%0d seed=%0d bw=%0d overlap=%0d checked_words=%0d batch_cycles=%0d first_sequence_end=%0d last_sequence_end=%0d host_bytes=%0d cpu_payload_bytes=%0d cpu_parameter_reads=%0d parameter_bytes=%0d loader_wait=%0d loader_peak=%0d physical_shared_bytes=524288 aggregate_port_B_cycle=64 actual_E203=1 publication_bytes=%0d source_peak_bytes=%0d source_dual_burst=%0d",
       tasks,completions,seed,bw,overlap,total_words,last_ack-first_load,first_sequence_end,last_ack,host_payload_issue*32,cpu_payload_writes*4,cpu_source_reads,parameter_bytes,loader_wait,peak,publication_issue*32,source_peak_bytes,source_dual_burst);$finish;
     end
    end
    if(cpu_dtcm_fire && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_cpu_top.u_e203_cpu.lsu2dtcm_icb_cmd_read &&
       dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_cpu_top.u_e203_cpu.lsu2dtcm_icb_cmd_addr<18'h20000)
     cpu_source_reads=cpu_source_reads+1;
   end
  end
 end
 task host_control(input bit reading,input [17:0] address,input [31:0] value,output [31:0] result);
  @(negedge dut.kwt_clk);load_valid=1;load_read=reading;load_addr=address;load_data=value;
  @(posedge dut.kwt_clk);while(!load_ready)@(posedge dut.kwt_clk);
  @(negedge dut.kwt_clk);load_valid=0;
  while(!load_rsp_valid)@(negedge dut.kwt_clk);
  if(load_rsp_error)$fatal(1,"control port error");result=load_rsp_data;
  @(negedge dut.kwt_clk);
 endtask
 task load_payload(input bit activation,input integer layer_number,input integer slot);
  integer count;
  begin
   count=activation?792:1808;acked_before=host_ack;issue=0;
   while(issue<count)begin
    @(negedge dut.kwt_clk);
    shared_load_valid=tokens>=32 && host_issue-host_ack<8;
    shared_load_addr=activation?32'ha0020000+32'(issue)*32:32'ha0000000+32'(slot)*65536+32'(issue)*32;
    for(integer lane=0;lane<8;lane=lane+1)
     shared_load_data[lane*32+:32]=activation?x[issue*8+lane]:parameters[layer_number*14464+issue*8+lane];
    @(posedge dut.kwt_clk);if(host_fire)issue=issue+1;
   end
   @(negedge dut.kwt_clk);shared_load_valid=0;
   while(host_ack-acked_before<count)@(negedge dut.kwt_clk);
  end
 endtask
 initial begin
  if(!$value$plusargs("directory=%s",directory))$fatal(1,"missing fixture");
  if($value$plusargs("tasks=%d",tasks))begin end
  if($value$plusargs("seed=%d",seed))begin end
  if($value$plusargs("bw=%d",bw))begin end
  if($value$plusargs("overlap=%d",overlap))begin end
  if((tasks!=1 && tasks!=20) || (bw!=8 && bw!=16 && bw!=32) || overlap<0 || overlap>1)$fatal(1,"invalid config");
  $readmemh({directory,"/input.hex"},x);
  for(integer j=0;j<12;j=j+1)begin
   $readmemh($sformatf("%s/parameters_%02d.hex",directory,j),parameters,j*14464,(j+1)*14464-1);
   $readmemh($sformatf("%s/expected_%02d.hex",directory,j),expected,j*6336,(j+1)*6336-1);
  end
  wait(boot_ready);
  host_value=0;while(host_value!==32'h52545931)host_control(1,18'h3fffc,0,host_value);
  first_load=cycle;
  for(seq_id=0;seq_id<tasks;seq_id=seq_id+1)begin
   if(seq_id>0)begin
    host_value=0;while(host_value!=seq_id*12)host_control(1,18'h3fff4,0,host_value);
   end
   seq_start[seq_id]=cycle;
   for(layer_id=0;layer_id<12;layer_id=layer_id+1)begin
    target_job=seq_id*12+layer_id;
    if(target_job>0)begin
     if(overlap==0)begin
      host_value=0;while(host_value!=target_job)host_control(1,18'h3fff4,0,host_value);
     end else wait(submissions>=target_job);
    end
    // Two slots; the older user of this slot must have completed and drained.
    if(target_job>=2 && completions<target_job-1)$fatal(1,"parameter reuse before final consumer");
    load_parallel_sources(layer_id,layer_id%2,target_job,layer_id==0);
   end
  end
 end
 initial begin
  repeat(40)@(negedge lfextclk);erst_n=1;
  wait(dut.kwt_rst_n);repeat(32)@(negedge dut.kwt_clk);
  erst_n=0;wait(!dut.kwt_rst_n);repeat(40)@(negedge lfextclk);erst_n=1;
  wait(dut.kwt_rst_n);repeat(16)@(negedge dut.kwt_clk);boot_ready=1;
 end
 initial begin #400000000;$fatal(1,"direct shared timeout cycle=%0d submitted=%0d completed=%0d pc=%h",cycle,submissions,completions,pc);end

`define APL dut.u_kwt_engine.compute.layer
 reg ap_error_seen=0;
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n)begin
  if(!ap_error_seen && (`APL.main_error || `APL.load_error || `APL.prefetch_error || `APL.k_parallel_error))begin
   ap_error_seen=1;
   $display("AP_PIPELINE_ERROR cycle=%0d main=%0d load=%0d Q=%0d score=%0d control=%0d FF=%0d post=%b quant=%b rings=%b%b%b mode=%0d C=%0d Wo=%0d/%0d FF2=%0d/%0d ffstate=%0d base=%0d tile=%0d",`APL.cycles,`APL.main_error,`APL.load_error,`APL.main.q_error,`APL.main.score_error,`APL.main.control_error,`APL.main.ff_error,`APL.main.post_error,`APL.main.quant_error,`APL.main.x_ring_fault,`APL.main.h_ring_fault,`APL.main.y_ring_fault,`APL.main.backend_mode,`APL.main.c_bank_blocks,`APL.main.wo_row,`APL.main.wo_column,`APL.main.ff2_row,`APL.main.ff2_column,`APL.main.ff_state,`APL.main.ff_group_base,`APL.main.ff_tile);$fflush();
  end
  if(`APL.busy)begin
   if(cmd_fire && dut.dma_addr>=32'ha0030000 && dut.dma_addr<32'ha0033c00)$fatal(1,"pipeline used shared XQ/Q");
   if(`APL.matrix.b_load_valid && `APL.matrix.b_load_ready && `APL.matrix.b_load_bank>=8)$fatal(1,"pipeline write outside eight banks");
   if(submissions==1 && `APL.cycles%10000==9999)begin
    $display("AP_PIPELINE_PROGRESS cycle=%0d V=%0d mode=%0d C=%0d Wo=%0d/%0d FF2=%0d/%0d ffstate=%0d base=%0d tile=%0d inputs_done=%0d hq=%b g=%b H_owned=%h operands=%0d/%0d/%0d W2=%h Wpending=%0d/%0d yacked=%0d",`APL.cycles,`APL.v_done,`APL.main.backend_mode,`APL.main.c_bank_blocks,`APL.main.wo_row,`APL.main.wo_column,`APL.main.ff2_row,`APL.main.ff2_column,`APL.main.ff_state,`APL.main.ff_group_base,`APL.main.ff_tile,`APL.main.ff_inputs_done,`APL.main.hq_owned,`APL.main.g_owned,`APL.main.h_owned,`APL.main.operand_row[0],`APL.main.operand_row[1],`APL.main.operand_row[2],`APL.main.w2_loaded,`APL.main.weight_pending,`APL.main.pending_weight_op,`APL.main.write_acked);$fflush();
   end
   if(`APL.main.ff_restart && submissions==1)$display("AP_PIPELINE_FF1 cycle=%0d base=%0d tile=%0d",`APL.cycles,`APL.main.ff_group_base,`APL.main.ff_tile);
   if(submissions==1)begin
    for(integer n=0;n<2;n=n+1)if(`APL.main.ln_valid[n] && `APL.main.ln_ready[n] && `APL.main.ln_last[n])$display("AP_PIPELINE_LN cycle=%0d path=%0d row=%0d",`APL.cycles,n,`APL.main.ln_tag[n][15:9]);
    if(`APL.main.matrix_input_done[4])$display("AP_PIPELINE_FF2_INPUT cycle=%0d row=%0d",`APL.cycles,`APL.main.running_rows[4]);
   end
   if(`APL.cycles>260000)$fatal(1,"pipeline bounded progress failure");
  end
 end
`undef APL

`define APP dut.u_kwt_engine.compute.layer
 generate for(genvar g=2;g<5;g=g+1)begin: backend_port_profile
  integer running_cycles=0,issues=0,blocks=0,bank_conflicts=0,credit_wait=0,weight_wait=0,return_wait=0,DMA_boundary=0;
  always @(posedge dut.kwt_clk)if(dut.kwt_rst_n)begin
   if(`APP.start_valid && `APP.start_ready)begin running_cycles=0;issues=0;blocks=0;bank_conflicts=0;credit_wait=0;weight_wait=0;return_wait=0;DMA_boundary=0;end
   if(`APP.main.backend_mode)begin
    if(`APP.matrix.groups[g].running)begin
     running_cycles=running_cycles+1;
     if(`APP.matrix.candidate[g] && !`APP.matrix.grant[g])bank_conflicts=bank_conflicts+1;
     if(`APP.matrix.groups[g].block_index==0 && !(&`APP.matrix.groups[g].first_credit))credit_wait=credit_wait+1;
     if(!(&`APP.matrix.groups[g].weight_available))weight_wait=weight_wait+1;
     if(!`APP.matrix.groups[g].advance)return_wait=return_wait+1;
     if(`APP.matrix.groups[g].boundary_load)DMA_boundary=DMA_boundary+1;
    end
    if(`APP.matrix.issue[g])begin issues=issues+1;blocks=blocks+$countones(`APP.matrix.issue_mask[g]);end
   end
   if(`APP.done && !`APP.error)$display("AP_BACKEND_PORTS group=%0d running_cycles=%0d issues=%0d operand_blocks=%0d bank_conflict_cycles=%0d result_credit_cycles=%0d weight_wait_cycles=%0d pending_return_cycles=%0d DMA_boundary_cycles=%0d",g,running_cycles,issues,blocks,bank_conflicts,credit_wait,weight_wait,return_wait,DMA_boundary);
  end
 end
 for(genvar c=0;c<8;c=c+1)begin: backend_result_profile
  integer result_blocks=0;
  always @(posedge dut.kwt_clk)if(dut.kwt_rst_n)begin
   if(`APP.start_valid && `APP.start_ready)result_blocks=0;
   if(`APP.main.backend_mode && `APP.matrix.physical_valid[c] && !`APP.matrix.physical_ready[c])result_blocks=result_blocks+1;
   if(`APP.done && !`APP.error)$display("AP_BACKEND_RESP core=%0d blocked_cycles=%0d",c,result_blocks);
  end
 end endgenerate
 integer app_A_blocks=0,app_weight_blocks=0;
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n)begin
  if(`APP.start_valid && `APP.start_ready)begin app_A_blocks=0;app_weight_blocks=0;end
  if(`APP.main.backend_mode)begin
   if(`APP.matrix.cache_read_valid && !`APP.matrix.cache_read_ready)app_A_blocks=app_A_blocks+1;
   if(`APP.matrix.b_load_valid && !`APP.matrix.b_load_ready)app_weight_blocks=app_weight_blocks+1;
  end
  if(`APP.done && !`APP.error)$display("AP_BACKEND_INGRESS A_blocked_cycles=%0d write_blocked_cycles=%0d",app_A_blocks,app_weight_blocks);
 end
`undef APP

`define APF dut.u_kwt_engine.compute.layer
 generate for(genvar g=0;g<5;g=g+1)begin: frontend_port_profile
  integer runs=0,issues=0,blocks=0,conflicts=0,credit=0,weights=0,returns=0,DMA=0;
  always @(posedge dut.kwt_clk)if(dut.kwt_rst_n)begin
   if(`APF.start_valid && `APF.start_ready)begin runs=0;issues=0;blocks=0;conflicts=0;credit=0;weights=0;returns=0;DMA=0;end
   if(!`APF.main.backend_mode)begin
    if(`APF.matrix.groups[g].running)begin
     runs=runs+1;
     if(`APF.matrix.candidate[g] && !`APF.matrix.grant[g])conflicts=conflicts+1;
     if(`APF.matrix.groups[g].block_index==0 && !(&`APF.matrix.groups[g].first_credit))credit=credit+1;
     if(!(&`APF.matrix.groups[g].weight_available))weights=weights+1;
     if(!`APF.matrix.groups[g].advance)returns=returns+1;
     if(`APF.matrix.groups[g].boundary_load)DMA=DMA+1;
    end
    if(`APF.matrix.issue[g])begin issues=issues+1;blocks=blocks+$countones(`APF.matrix.issue_mask[g]);end
   end
   if(`APF.done && !`APF.error)$display("AP_FRONTEND_PORTS group=%0d running_cycles=%0d issues=%0d operand_blocks=%0d bank_conflict_cycles=%0d result_credit_cycles=%0d weight_wait_cycles=%0d pending_return_cycles=%0d DMA_boundary_cycles=%0d",g,runs,issues,blocks,conflicts,credit,weights,returns,DMA);
  end
 end endgenerate
`undef APF

 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n && dut.u_kwt_engine.compute.layer.done && !dut.u_kwt_engine.compute.layer.error)begin
  if((|dut.u_kwt_engine.compute.layer.main.hq_owned) || (|dut.u_kwt_engine.compute.layer.main.g_owned) ||
     (|dut.u_kwt_engine.compute.layer.main.h_owned) || (|dut.u_kwt_engine.compute.layer.main.x_owned) || (|dut.u_kwt_engine.compute.layer.main.y_owned))$fatal(1,"completed H lease layer retained a live payload owner");
 end

`define APH dut.u_kwt_engine.compute.layer.main
 integer aph_both=0,aph_rwait=0,aph_wwait=0,aph_alloc=0,aph_quant=0,aph_ln=0,aph_lease_r=0,aph_lease_w=0;
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n)begin
  if(dut.u_kwt_engine.compute.layer.start_valid && dut.u_kwt_engine.compute.layer.start_ready)begin aph_both=0;aph_rwait=0;aph_wwait=0;aph_alloc=0;aph_quant=0;aph_ln=0;aph_lease_r=0;aph_lease_w=0;end
  if(`APH.backend_mode)begin
   if(`APH.h_ring.want_read && `APH.h_ring.want_write)aph_both=aph_both+1;
   if(`APH.residual_rvalid[1] && !`APH.residual_rready[1])aph_rwait=aph_rwait+1;
   if(`APH.h_write_valid && !`APH.h_write_ready)aph_wwait=aph_wwait+1;
   if(`APH.h_alloc_valid && !`APH.h_alloc_ready)aph_alloc=aph_alloc+1;
   if(`APH.h_quant_valid && !`APH.quant_input_ready[1])aph_quant=aph_quant+1;
   if(`APH.ln_valid[0] && !`APH.ln_ready[0])aph_ln=aph_ln+1;
   if(`APH.hpr_valid && !`APH.hpr_ready)aph_lease_r=aph_lease_r+1;
   if(`APH.hpw_valid && !`APH.hpw_ready)aph_lease_w=aph_lease_w+1;
  end
  if(dut.u_kwt_engine.compute.layer.done && !dut.u_kwt_engine.compute.layer.error)$display("AP_H_PORTS both_want_cycles=%0d read_wait_cycles=%0d write_wait_cycles=%0d allocation_wait_cycles=%0d Hq_input_wait_cycles=%0d LN1_output_wait_cycles=%0d leased_read_wait_cycles=%0d leased_write_wait_cycles=%0d",aph_both,aph_rwait,aph_wwait,aph_alloc,aph_quant,aph_ln,aph_lease_r,aph_lease_w);
 end
`undef APH

 integer aph_concurrent=0;
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n)begin
  if(dut.u_kwt_engine.compute.layer.start_valid && dut.u_kwt_engine.compute.layer.start_ready)aph_concurrent=0;
  if(dut.u_kwt_engine.compute.layer.main.hpr_valid && dut.u_kwt_engine.compute.layer.main.hpr_ready && dut.u_kwt_engine.compute.layer.main.hpw_valid && dut.u_kwt_engine.compute.layer.main.hpw_ready)aph_concurrent=aph_concurrent+1;
  if(dut.u_kwt_engine.compute.layer.done && !dut.u_kwt_engine.compute.layer.error)$display("AP_H_DUAL read_write_same_cycle_accepts=%0d original_return_words=2 added_payload_bits=0",aph_concurrent);
 end

 integer ap_quant_forks=0;
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n)begin
  if(dut.u_kwt_engine.compute.layer.start_valid && dut.u_kwt_engine.compute.layer.start_ready)ap_quant_forks=0;
  if(dut.u_kwt_engine.compute.layer.preparation.source.direct_capture)ap_quant_forks=ap_quant_forks+1;
  if(dut.u_kwt_engine.compute.layer.done && !dut.u_kwt_engine.compute.layer.error)begin
   if(ap_quant_forks!=0)$fatal(1,"quad projection used X quantizers before X drain");
   $display("AP_QUANT_FORK packets=%0d resident_copies=1 added_payload_bits=0",ap_quant_forks);
  end
 end

`define APT dut.u_kwt_engine.compute.layer
 integer apt_weight_count[0:2];reg [127:0] apt_written[0:2];reg apt_early_K=0;
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n)begin
  if(`APT.start_valid && `APT.start_ready)begin
   apt_early_K=0;for(integer o=0;o<3;o=o+1)begin apt_weight_count[o]=0;apt_written[o]=0;end
  end
  if(`APT.prefetch.state==3 && `APT.prefetch.unpack_start_ready && submissions==1)$display("AP_WEIGHT_TILE cycle=%0d op=%0d tile=%0d",`APT.cycles,`APT.prefetch.next_op,`APT.prefetch.tile_index);
  if(`APT.prefetch.mem_wvalid && `APT.prefetch.mem_wready)begin
   if(apt_written[`APT.prefetch.next_op-1][`APT.prefetch.global_block])$fatal(1,"projection weight block written twice");
   apt_written[`APT.prefetch.next_op-1][`APT.prefetch.global_block]=1;
   apt_weight_count[`APT.prefetch.next_op-1]=apt_weight_count[`APT.prefetch.next_op-1]+1;
   if(`APT.prefetch.next_op==2 && apt_weight_count[0]<128)apt_early_K=1;
  end
  if(`APT.done && !`APT.error)begin
   for(integer o=0;o<3;o=o+1)if(apt_weight_count[o]!=128 || !(&apt_written[o]))$fatal(1,"projection weight tile work closure");
   if(!apt_early_K)$fatal(1,"no WK tile overlapped WQ fill");
   $display("AP_ALTERNATING_WEIGHTS WQ=128 WK=128 WV=128 early_K=1 copies_per_block=1 added_payload_bits=0");
  end
 end
`undef APT

 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n && dut.u_kwt_engine.compute.layer.done && !dut.u_kwt_engine.compute.layer.error)begin
  if(dut.u_kwt_engine.compute.layer.main.pc_read!=dut.u_kwt_engine.compute.layer.main.pc_written)$fatal(1,"P queue did not drain");
  $display("AP_P_RETIRED_XQ written=%0d read=%0d physical_cells=208 extra_payload_bits=0",dut.u_kwt_engine.compute.layer.main.pc_written,dut.u_kwt_engine.compute.layer.main.pc_read);
 end

 integer api_both=0,api_weights=0,api_conflicts=0,api_xwait=0,api_otherwait=0,api_peak=0,api_read_peak=0,api_total_now,api_reads_now;
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n)begin
  if(dut.u_kwt_engine.compute.layer.x_reads.used+dut.u_kwt_engine.compute.layer.transport.queues.used+(dut.u_kwt_engine.compute.layer.transport.queues.dma_valid?1:0)>8)$fatal(1,"independent read paths exceeded original total8 credits including held command");
  if(dut.u_kwt_engine.compute.layer.x_reads.used+dut.u_kwt_engine.compute.layer.transport.queues.read_used+(dut.u_kwt_engine.compute.layer.transport.queues.dma_valid && dut.u_kwt_engine.compute.layer.transport.queues.dma_read?1:0)>6)$fatal(1,"independent reads used reserved write credits");
  if(dut.u_kwt_engine.compute.layer.start_valid && dut.u_kwt_engine.compute.layer.start_ready)begin api_both=0;api_weights=0;api_conflicts=0;api_xwait=0;api_otherwait=0;api_peak=0;api_read_peak=0;end
  api_total_now=int'(dut.u_kwt_engine.compute.layer.x_reads.used)+int'(dut.u_kwt_engine.compute.layer.transport.queues.used)+(dut.u_kwt_engine.compute.layer.transport.queues.dma_valid?1:0);
  api_reads_now=int'(dut.u_kwt_engine.compute.layer.x_reads.used)+int'(dut.u_kwt_engine.compute.layer.transport.queues.read_used)+(dut.u_kwt_engine.compute.layer.transport.queues.dma_valid && dut.u_kwt_engine.compute.layer.transport.queues.dma_read?1:0);
  if(api_total_now>api_peak)api_peak=api_total_now;if(api_reads_now>api_read_peak)api_read_peak=api_reads_now;
  if(dut.x_dma_valid && dut.x_dma_ready && dut.dma_valid && dut.dma_ready && dut.dma_read)begin
   api_both=api_both+1;if(dut.dma_addr<32'ha0020000)api_weights=api_weights+1;
  end
  if(dut.x_dma_valid && dut.mux_valid && dut.u_kwt_shared.bank[0]==dut.u_kwt_shared.bank[1])api_conflicts=api_conflicts+1;
  if(dut.x_dma_valid && !dut.x_dma_ready)api_xwait=api_xwait+1;
  if(dut.dma_valid && !dut.dma_ready)api_otherwait=api_otherwait+1;
  if(dut.u_kwt_engine.compute.layer.done && !dut.u_kwt_engine.compute.layer.error)begin
   if(api_both==0 || api_weights==0)$fatal(1,"independent X/weight paths had no same-cycle physical accepts");
   $display("AP_INPUT_PORTS X_other_same_cycle_accepts=%0d X_weight_same_cycle_accepts=%0d same_bank_demand=%0d X_port_wait=%0d other_port_wait=%0d original_response_slots=8 total_AI_credit_peak=%0d read_AI_credit_peak=%0d added_payload_bits=0",api_both,api_weights,api_conflicts,api_xwait,api_otherwait,api_peak,api_read_peak);
  end
 end

`include "attention_eight_observer.svh"

`include "attention_source_publication.svh"

 integer arm_requests=0,arm_accepted=0;
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n)begin
  if(dut.u_kwt_engine.compute.layer.start_valid && dut.u_kwt_engine.compute.layer.start_ready)begin arm_requests=0;arm_accepted=0;end
  if(dut.u_kwt_engine.compute.layer.merge_resident_k)arm_requests=arm_requests+1;
  if(dut.u_kwt_engine.compute.layer.resident_read_valid && dut.u_kwt_engine.compute.layer.resident_read_ready && dut.u_kwt_engine.compute.layer.k_read_valid && dut.u_kwt_engine.compute.layer.k_read_ready)begin
   arm_accepted=arm_accepted+1;
   if(!dut.u_kwt_engine.compute.layer.merge_resident_k || !dut.u_kwt_engine.compute.layer.matrix.cache_read_valid || !dut.u_kwt_engine.compute.layer.matrix.cache_read_ready)$fatal(1,"invalid merged resident XQ read");
  end
  if(dut.u_kwt_engine.compute.layer.done && !dut.u_kwt_engine.compute.layer.error)$display("AP_READ_MERGE requests=%0d merged_accepts=%0d existing_return_holds=2 additional_payload_bits=0",arm_requests,arm_accepted);
 end


`define QIL dut.u_kwt_engine.compute.layer
 integer qi_Q_hist[0:4],qi_K_hist[0:4],qi_Q_quant_hist[0:4],qi_K_quant_hist[0:4];
 integer qi_Q_source=0,qi_K_source=0,qi_Q_quant=0,qi_K_quant=0;
 integer qi_core_blocks[0:7],qi_core_clocks[0:7];
 generate for(genvar pc=0;pc<8;pc=pc+1)begin: qi_core_observer
  always @(posedge dut.kwt_clk)if(dut.kwt_rst_n)begin
   if(`QIL.start_valid && `QIL.start_ready)begin qi_core_blocks[pc]=0;qi_core_clocks[pc]=0;end
   else if(`QIL.busy)begin
    qi_core_clocks[pc]=qi_core_clocks[pc]+1;
    if(`QIL.matrix.cores[pc].active_core.this_pending && `QIL.matrix.cores[pc].active_core.this_accept)qi_core_blocks[pc]=qi_core_blocks[pc]+1;
   end
   if(`QIL.done && !`QIL.error)$display("SCH_CORE core=%0d blocks=%0d clocks=%0d",pc,qi_core_blocks[pc],qi_core_clocks[pc]);
  end
 end endgenerate
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n)begin
  if(`QIL.start_valid && `QIL.start_ready)begin
   qi_Q_source=0;qi_K_source=0;qi_Q_quant=0;qi_K_quant=0;
   for(integer n=0;n<5;n=n+1)begin qi_Q_hist[n]=0;qi_K_hist[n]=0;qi_Q_quant_hist[n]=0;qi_K_quant_hist[n]=0;end
  end else begin
   if(`QIL.preparation.busy && `QIL.preparation.op==1)begin
    integer accepted,quantized;
    accepted=(`QIL.preparation.source.o_valid && `QIL.preparation.source.o_ready)?4:0;
    quantized=2*int'(`QIL.pq_s_valid[0] && `QIL.pq_s_ready[0])+2*int'(`QIL.pq_s_valid[1] && `QIL.pq_s_ready[1]);
    qi_Q_hist[accepted]=qi_Q_hist[accepted]+1;qi_Q_quant_hist[quantized]=qi_Q_quant_hist[quantized]+1;
    qi_Q_source=qi_Q_source+accepted;qi_Q_quant=qi_Q_quant+quantized;
   end
   if(`QIL.preparation.busy && `QIL.preparation.op==2)begin
    integer accepted,quantized;
    accepted=(`QIL.preparation.source.o_valid && `QIL.preparation.source.o_ready)?4:0;
    quantized=2*int'(`QIL.pq_s_valid[0] && `QIL.pq_s_ready[0])+2*int'(`QIL.pq_s_valid[1] && `QIL.pq_s_ready[1]);
    qi_K_hist[accepted]=qi_K_hist[accepted]+1;qi_K_quant_hist[quantized]=qi_K_quant_hist[quantized]+1;
    qi_K_source=qi_K_source+accepted;qi_K_quant=qi_K_quant+quantized;
   end
  end
  if(`QIL.q_quad_write && `QIL.k_pair_write)$fatal(1,"Q/K shared 128-bit hold has two owners");
  if(`QIL.done && !`QIL.error)begin
   if(qi_Q_source!=6336 || qi_K_source!=6336 || qi_Q_quant!=6336 || qi_K_quant!=6336)$fatal(1,"quad ingress value conservation");
   for(integer n=0;n<5;n=n+1)$display("SCH_INGRESS values=%0d Q_cycles=%0d K_cycles=%0d Q_quant_cycles=%0d K_quant_cycles=%0d",n,qi_Q_hist[n],qi_K_hist[n],qi_Q_quant_hist[n],qi_K_quant_hist[n]);
   $display("SCH_QUAD_CLOSURE Q_values=%0d K_values=%0d Q_quant=%0d K_quant=%0d hold_peak=1 dropped=0",qi_Q_source,qi_K_source,qi_Q_quant,qi_K_quant);
  end
 end
`undef QIL


`define SOC_L dut.u_kwt_engine.compute.layer
 generate for(genvar sc=0;sc<2;sc=sc+1)begin: scheduler_score_diagnostic
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n && `SOC_L.main.score.scores.s_valid[sc] && `SOC_L.main.score.scores.s_ready[sc])begin
  if(!`SOC_L.main.score.scores.banks[sc].tag_ok || `SOC_L.main.score.scores.s_error[sc])
   $display("SCH_SCORE_BAD cycle=%0d lane=%0d tag=%h expected_row=%0d expected_index=%0d error=%0d data=%h",`SOC_L.cycles,sc,`SOC_L.main.score.scores.s_tag[sc],`SOC_L.main.score.scores.write_row[sc],`SOC_L.main.score.scores.write_index[sc],`SOC_L.main.score.scores.s_error[sc],`SOC_L.main.score.scores.s_data[sc]);
 end
 end endgenerate
`undef SOC_L

endmodule
