`timescale 1ns/1ps
module tb_soc_steps;
`ifdef KWT_V1
 localparam V_QUANT_DEPTH=128;
`ifndef KWT_V1_I
`define KWT_V1_SHARED_TILES
`endif
`else
 localparam V_QUANT_DEPTH=64;
`endif
`ifdef KWT_V0
 localparam V_TILE_DEPTH=128,V_TILE_PAIRS=4;
 wire v_final_column_group=dut.u_kwt_engine.compute.layer.pc_column_base==56;
`else
 localparam V_TILE_DEPTH=1024,V_TILE_PAIRS=32;
 wire v_final_column_group=1'b1;
`endif
 reg first_error=0;integer last_submit_cycle=0;
 reg hfextclk=0,lfextclk=0,erst_n=0,simulation_boot_ready=0;
 always #3.333333 hfextclk=~hfextclk;always #50 lfextclk=~lfextclk;
 reg load_valid=0,load_read=0;wire load_ready,load_rsp_valid,load_rsp_error;
 reg [17:0] load_addr=0;reg [31:0] load_data=0;wire [31:0] load_rsp_data;
 e203_soc_top dut(.hfextclk(hfextclk),.lfextclk(lfextclk),
  .platform_load_valid(load_valid),.platform_load_ready(load_ready),.platform_load_addr(load_addr),.platform_load_read(load_read),.platform_load_wdata(load_data),.platform_load_wmask(4'hf),
  .platform_load_rsp_valid(load_rsp_valid),.platform_load_rsp_ready(1'b1),.platform_load_rsp_error(load_rsp_error),.platform_load_rsp_data(load_rsp_data),
  .io_pads_aon_erst_n_i_ival(erst_n),.io_pads_bootrom_n_i_ival(1'b0),.io_pads_jtag_TCK_i_ival(1'b0),.io_pads_jtag_TMS_i_ival(1'b1),.io_pads_jtag_TDI_i_ival(1'b1),
  .io_pads_gpioA_i_ival(32'hffffffff),.io_pads_gpioB_i_ival(32'hffffffff),.io_pads_qspi0_dq_0_i_ival(1'b1),.io_pads_qspi0_dq_1_i_ival(1'b1),.io_pads_qspi0_dq_2_i_ival(1'b1),.io_pads_qspi0_dq_3_i_ival(1'b1),
  .io_pads_dbgmode0_n_i_ival(1'b1),.io_pads_dbgmode1_n_i_ival(1'b1),.io_pads_aon_pmu_dwakeup_n_i_ival(1'b1));
 reg [31:0] x[0:6335],parameters[0:14463],expected[0:76031],temp_y[0:6335];
 integer cycle=0,first_load=-1,last_ack=-1,submissions=0,completions=0;
 integer reads=0,writes=0,y_beats=0,cpu_words=0,host_words=0,job_y_beats=0,tasks=1,seed=11;
 integer task_start[0:19],task_end[0:19],first_q[0:239],full_ready[0:239];
 integer host_wait=0,host_transactions=0,queue_head=0,queue_tail=0,queue_used=0,directory_epoch=0;
 reg [31:0] output_base;reg [7:0] last_output;reg marker=0;
 string directory;reg [31:0] host_value,random_state=1;
 reg [7:0] host_order[0:10];string host_order_path;
 wire [31:0] pc=dut.u_e203_subsys_top.u_e203_subsys_main.inspect_pc;
 wire cmd_fire=dut.dma_valid && dut.dma_ready;
 wire rsp_fire=dut.dma_rsp_valid && dut.dma_rsp_ready;
 always @(posedge dut.kwt_clk)begin
  cycle=cycle+1;
  if(dut.kwt_rst_n && simulation_boot_ready)begin
   if(dut.kwt_req_valid && dut.kwt_req_ready && dut.kwt_req_inst[31:25]==32 && !dut.u_kwt_engine.busy)begin
    if(submissions>=tasks*12 || pc[31:28]!=8)$fatal(1,"CPU submission coverage");
    output_base=submissions%2?32'ha0020000:32'ha0028000;job_y_beats=0;last_submit_cycle=cycle;first_q[submissions]=0;submissions=submissions+1;
   end
   update_shared_resources();
   update_resources();
`ifdef KWT_BCR0
   update_bcr_profile();
`ifdef KWT_BCR1
   update_bcr_source();
`endif
`endif
`ifndef KWT_BCR0
   update_transfer_profile();
   update_round5_blocks();
`endif
   if(cmd_fire)begin
    if(submissions==0)$fatal(1,"DMA preceded CPU submission");
    last_output[queue_tail]=!dut.dma_read && dut.dma_addr==output_base+25312;
    queue_tail=(queue_tail+1)%8;
    if(dut.dma_read)reads=reads+1;
    else begin
     writes=writes+1;
     if(dut.dma_addr>=output_base && dut.dma_addr<output_base+25344)begin
      if(dut.dma_addr!==output_base+job_y_beats*32 || dut.dma_wmask!==32'hffffffff)$fatal(1,"Y geometry");
      for(integer lane=0;lane<8;lane=lane+1)
       if(dut.dma_wdata[lane*32+:32]!==expected[((submissions-1)%12)*6336+job_y_beats*8+lane])$fatal(1,"Y mismatch task=%0d layer=%0d word=%0d",(submissions-1)/12,(submissions-1)%12,job_y_beats*8+lane);
      job_y_beats=job_y_beats+1;y_beats=y_beats+1;
     end
    end
   end
   if(rsp_fire)begin
    if(queue_used==0 || dut.dma_rsp_error)$fatal(1,"DMA response accounting");
    if(last_output[queue_head])begin
     last_ack=cycle;
     if(submissions%12==0)begin task_end[submissions/12-1]=cycle;$display("TASK_END task=%0d cycle=%0d latency=%0d",submissions/12-1,cycle,cycle-task_start[submissions/12-1]);$fflush();end
    end
    queue_head=(queue_head+1)%8;
   end
   queue_used=queue_used+int'(cmd_fire)-int'(rsp_fire);
   if(queue_used>8)$fatal(1,"global credit limit exceeded");
   if(dut.u_kwt_engine.compute.layer.pc_valid && dut.u_kwt_engine.compute.layer.pc_ready && dut.u_kwt_engine.compute.layer.projection==1 && first_q[submissions-1]==0)begin
    first_q[submissions-1]=cycle;$display("FIRST_Q job=%0d cycle=%0d",submissions-1,cycle);$fflush();
   end
   if(dut.u_kwt_engine.compute.layer.pc_valid && dut.u_kwt_engine.compute.layer.pc_ready && dut.u_kwt_engine.compute.layer.pc_row==0)begin
    $display("PROJECTION_START job=%0d op=%0d cycle=%0d published=%h",submissions-1,dut.u_kwt_engine.compute.layer.pc_op,cycle,dut.u_kwt_engine.compute.layer.published);$fflush();
   end
   if(dut.u_kwt_engine.compute.layer.pc_done && dut.u_kwt_engine.compute.layer.pc_row==99 && (dut.u_kwt_engine.compute.layer.pc_op!=3 || v_final_column_group))begin
    $display("PROJECTION_LAST_CONSUME job=%0d op=%0d cycle=%0d",submissions-1,dut.u_kwt_engine.compute.layer.pc_op,cycle);$fflush();
   end
   for(integer group_index=0;group_index<5;group_index=group_index+1)begin
    if(dut.u_kwt_engine.compute.layer.mc_valid[group_index] && dut.u_kwt_engine.compute.layer.mc_ready[group_index] && dut.u_kwt_engine.compute.layer.mc_row[group_index]==0)begin
     $display("STEP_START job=%0d op=%0d cycle=%0d published=%h weights=%b biases=%b ln=%b",submissions-1,group_index+4,cycle,dut.u_kwt_engine.compute.layer.published,dut.u_kwt_engine.compute.layer.step_weight_ready,dut.u_kwt_engine.compute.layer.step_bias_loaded,dut.u_kwt_engine.compute.layer.step_ln_loaded);$fflush();
    end
    if(dut.u_kwt_engine.compute.layer.mc_done[group_index] && dut.u_kwt_engine.compute.layer.mc_row[group_index]==99)begin
     $display("STEP_LAST_CONSUME job=%0d op=%0d cycle=%0d weight_reference_drained=1",submissions-1,group_index+4,cycle);$fflush();
    end
   end
   if(dut.u_kwt_engine.compute.layer.done)begin
    if(dut.u_kwt_engine.compute.layer.error || job_y_beats!=792)$fatal(1,"layer completion error=%0d beats=%0d pc=%h",dut.u_kwt_engine.compute.layer.error,job_y_beats,pc);
    completions=completions+1;
    $display("LAYER_DONE job=%0d cycle=%0d core=%0d A=%0d B=%0d",completions-1,cycle,dut.u_kwt_engine.compute.layer.cycles,dut.u_kwt_engine.compute.layer.stage_a_cycles,dut.u_kwt_engine.compute.layer.stage_b_cycles);$fflush();
   end
   if(dut.sysmem_icb_cmd_valid && dut.sysmem_icb_cmd_ready && !dut.sysmem_icb_cmd_read)begin
`ifdef KWT_BCR0
    if((dut.sysmem_icb_cmd_addr>=32'ha0000000 && dut.sysmem_icb_cmd_addr<32'ha0003800) ||
       (dut.sysmem_icb_cmd_addr>=32'ha0020000 && dut.sysmem_icb_cmd_addr<32'ha0026300))cpu_words=cpu_words+1;
`else
    if((dut.sysmem_icb_cmd_addr>=32'ha0000000 && dut.sysmem_icb_cmd_addr<32'ha000e200) ||
       (dut.sysmem_icb_cmd_addr>=32'ha0010000 && dut.sysmem_icb_cmd_addr<32'ha001e200) ||
       (dut.sysmem_icb_cmd_addr>=32'ha0020000 && dut.sysmem_icb_cmd_addr<32'ha0026300))cpu_words=cpu_words+1;
`endif
    if(dut.sysmem_icb_cmd_addr==32'ha007f000)directory_epoch=dut.sysmem_icb_cmd_wdata;
    if(dut.sysmem_icb_cmd_addr==32'ha007f004 && dut.sysmem_icb_cmd_wdata==4095)full_ready[directory_epoch/256-1]=cycle;
    if(dut.sysmem_icb_cmd_addr==32'ha007fff0)begin
     if(dut.sysmem_icb_cmd_wdata!==32'h600d0003)$fatal(1,"CPU failed marker=%h error=%0d pc=%h",dut.sysmem_icb_cmd_wdata,dut.u_kwt_engine.error_code,pc);
     marker=1;
    end
   end
   if(marker && dut.sysmem_icb_rsp_valid && dut.sysmem_icb_rsp_ready)begin
    if(submissions!=tasks*12 || completions!=tasks*12 || host_words!=tasks*179904 || cpu_words!=tasks*179904 || y_beats!=tasks*9504 || queue_used!=0)
     $fatal(1,"batch accounting failed submissions=%0d completions=%0d host=%0d cpu=%0d y=%0d",submissions,completions,host_words,cpu_words,y_beats);
    for(integer t=0;t<tasks;t=t+1)if(task_end[t]<=task_start[t])$fatal(1,"task window missing");
    $display("SOC_SEGMENTS passed=1 tasks=%0d layers=%0d checked_words=%0d seed=%0d batch_cycles=%0d single_cycles=%0d host_bytes=%0d cpu_bytes=%0d reads=%0d writes=%0d first_q=%0d full_ready=%0d",tasks,completions,tasks*76032,seed,last_ack-first_load,task_end[0]-task_start[0],host_words*4,cpu_words*4,reads,writes,first_q[0],full_ready[0]);$finish;
   end
  end
 end
 task host_access(input bit reading,input [17:0] address,input [31:0] value,output [31:0] result);
  random_state=random_state*1664525+1013904223;host_transactions=host_transactions+1;
  if(host_transactions%64==0)repeat(random_state[3:0])@(negedge dut.kwt_clk);
  @(negedge dut.kwt_clk);load_valid=1;load_read=reading;load_addr=address;load_data=value;host_wait=0;
  @(posedge dut.kwt_clk);while(load_ready!==1'b1)begin
   host_wait=host_wait+1;if(host_wait>2000)$fatal(1,"loader request stalled");@(posedge dut.kwt_clk);
  end
  @(negedge dut.kwt_clk);load_valid=0;host_wait=0;
  while(load_rsp_valid!==1'b1)begin host_wait=host_wait+1;if(host_wait>2000)$fatal(1,"loader response stalled");@(negedge dut.kwt_clk);end
  if(load_rsp_error)$fatal(1,"external port error");result=load_rsp_data;@(negedge dut.kwt_clk);
 endtask
 `include "round5_host_terminal.svh"
`ifdef KWT_BCR1
 `include "round5_bcr_source_host.svh"
`endif
 initial begin
  integer sequence_number=0,global_layer=0,segment_offset=0,segment_words=0;
  if(!$value$plusargs("directory=%s",directory))$fatal(1,"missing fixture");
  if($value$plusargs("tasks=%d",tasks))begin end
  if($value$plusargs("seed=%d",seed))begin end
  if($value$plusargs("host_order=%s",host_order_path))$readmemh(host_order_path,host_order);
  else begin
   host_order[0]=0;host_order[1]=1;host_order[2]=2;host_order[3]=4;host_order[4]=5;
   host_order[5]=3;host_order[6]=7;host_order[7]=6;host_order[8]=9;host_order[9]=8;host_order[10]=10;
  end
  random_state=32'(seed);
  $readmemh({directory,"/input.hex"},x);
  for(integer j=0;j<12;j=j+1)begin
   $readmemh($sformatf("%s/expected_%02d.hex",directory,j),temp_y);
   for(integer i=0;i<6336;i=i+1)expected[j*6336+i]=temp_y[i];
  end
  wait(simulation_boot_ready);
  for(integer i=0;i<6336;i=i+1)host_access(0,18'h28000+i*4,temp_y[i],host_value);
  host_value=0;while(host_value!==32'h52545931)host_access(1,18'h3fffc,0,host_value);
`ifdef KWT_BCR1
  if($test$plusargs("boot_handshake"))host_source_boot_handshake();
`endif
  first_load=cycle;
  for(integer t=0;t<tasks;t=t+1)begin
   task_start[t]=cycle;
   for(integer i=0;i<6336;i=i+1)begin host_access(0,18'h20000+i*4,x[i],host_value);host_words=host_words+1;end
   for(integer j=0;j<12;j=j+1)begin
    if(global_layer>0)begin
     host_value=0;
     while(host_value!==global_layer)begin host_terminal_probe();host_access(1,18'h3fff4,0,host_value);end
    end
    $readmemh($sformatf("%s/parameters_%02d.hex",directory,j),parameters);
    for(integer s=0;s<11;s=s+1)begin
     case(host_order[s])
      0:begin segment_offset=0;segment_words=1152;end
      1:begin segment_offset=1152;segment_words=1152;end
      2:begin segment_offset=2304;segment_words=1152;end
      3:begin segment_offset=3456;segment_words=1152;end
      4:begin segment_offset=13824;segment_words=64;end
      5:begin segment_offset=14208;segment_words=128;end
      6:begin segment_offset=4608;segment_words=4608;end
      7:begin segment_offset=13888;segment_words=256;end
      8:begin segment_offset=9216;segment_words=4608;end
      9:begin segment_offset=14144;segment_words=64;end
      10:begin segment_offset=14336;segment_words=128;end
     endcase
`ifdef KWT_BCR1
     if(host_order[s]==0 || host_order[s]==1 || host_order[s]==2 || host_order[s]==3 || host_order[s]==6 || host_order[s]==8)begin
      for(integer block_index=0;block_index<segment_words/1152;block_index=block_index+1)
       host_source_weight(global_layer,segment_offset/1152+block_index);
     end else host_source_small(global_layer,segment_offset,segment_words);
`else
     for(integer i=segment_offset;i<segment_offset+segment_words;i=i+1)begin
      host_access(0,18'(i*4),parameters[i],host_value);host_words=host_words+1;
     end
     sequence_number=sequence_number+1;host_access(0,18'h3fff0,sequence_number,host_value);
`endif
    end
    global_layer=global_layer+1;
   end
  end
 end
 initial begin
  repeat(40)@(negedge lfextclk);erst_n=1;
  wait(dut.kwt_rst_n);repeat(32)@(negedge dut.kwt_clk);
  erst_n=0;wait(!dut.kwt_rst_n);repeat(40)@(negedge lfextclk);erst_n=1;
  wait(dut.kwt_rst_n);repeat(16)@(negedge dut.kwt_clk);simulation_boot_ready=1;
 end
 initial begin #400000000;$fatal(1,"batch timeout cycle=%0d submissions=%0d completions=%0d pc=%h",cycle,submissions,completions,pc);end
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n && submissions>completions)begin
  if(cycle%50000==0 || cycle-last_submit_cycle>250000)begin
   $display("STEP_PROGRESS cycle=%0d state=%0d seg=%0d loader_state=%0d loader_issued=%0d loader_received=%0d published=%h weights=%b bias=%b ln=%b v_done=%b params_started=%b rows=%0d/%0d/%0d/%0d/%0d mainerror=%b perror=%0d",cycle,dut.u_kwt_engine.compute.layer.state,dut.u_kwt_engine.compute.layer.parameters.segment,dut.u_kwt_engine.compute.layer.parameters.state,dut.u_kwt_engine.compute.layer.parameters.issued,dut.u_kwt_engine.compute.layer.parameters.received,dut.u_kwt_engine.compute.layer.published,dut.u_kwt_engine.compute.layer.step_weight_ready,dut.u_kwt_engine.compute.layer.step_bias_loaded,dut.u_kwt_engine.compute.layer.step_ln_loaded,dut.u_kwt_engine.compute.layer.v_done,dut.u_kwt_engine.compute.layer.params_started,dut.u_kwt_engine.compute.layer.rows_issued[0],dut.u_kwt_engine.compute.layer.rows_issued[1],dut.u_kwt_engine.compute.layer.rows_issued[2],dut.u_kwt_engine.compute.layer.rows_issued[3],dut.u_kwt_engine.compute.layer.rows_issued[4],dut.u_kwt_engine.compute.layer.main_error,dut.u_kwt_engine.compute.layer.p_error);$fflush();
  end
  if(cycle-last_submit_cycle>250000)$fatal(1,"step progress watchdog");
 end
 always @(posedge dut.kwt_clk)if(!first_error && (dut.u_kwt_engine.compute.layer.load_error || dut.u_kwt_engine.compute.layer.main_error))begin
  first_error=1;
  $display("STEP_ERROR cycle=%0d loader=%b main=%b seg=%0d state=%0d issued=%0d recv=%0d wi=%0d sent=%0d post=%b ff=%b score=%b control=%b q=%b",cycle,dut.u_kwt_engine.compute.layer.load_error,dut.u_kwt_engine.compute.layer.main_error,dut.u_kwt_engine.compute.layer.parameters.segment,dut.u_kwt_engine.compute.layer.parameters.state,dut.u_kwt_engine.compute.layer.parameters.issued,dut.u_kwt_engine.compute.layer.parameters.received,dut.u_kwt_engine.compute.layer.parameters.weight_index,dut.u_kwt_engine.compute.layer.parameters.scalar_sent,dut.u_kwt_engine.compute.layer.main.post_error,dut.u_kwt_engine.compute.layer.main.ff_error,dut.u_kwt_engine.compute.layer.main.score_error,dut.u_kwt_engine.compute.layer.main.control_error,dut.u_kwt_engine.compute.layer.main.q_error);$fflush();
 end

 reg [5:0] previous_matrix_weight_live=0;reg [11:0] previous_published=0;
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n && submissions>0)begin
  if(dut.u_kwt_engine.compute.layer.published!=previous_published)begin
   $display("STEP_PUBLISH job=%0d cycle=%0d mask=%h",submissions-1,cycle,dut.u_kwt_engine.compute.layer.published);$fflush();
   previous_published=dut.u_kwt_engine.compute.layer.published;
  end
  for(integer w=0;w<6;w=w+1)begin
   if(dut.u_kwt_engine.compute.layer.matrix_weight_valid[w] && !previous_matrix_weight_live[w])begin $display("WEIGHT_READY job=%0d op=%0d cycle=%0d location=matrix",submissions-1,w<3?w+1:w+3,cycle);$fflush();end
   if(!dut.u_kwt_engine.compute.layer.matrix_weight_valid[w] && previous_matrix_weight_live[w])begin $display("WEIGHT_FREE job=%0d op=%0d cycle=%0d location=matrix references=0",submissions-1,w<3?w+1:w+3,cycle);$fflush();end
  end
  previous_matrix_weight_live=dut.u_kwt_engine.compute.layer.matrix_weight_valid;
 end
// Verification-only three-level transfer ledger. Every timestamp is a clock
// observed at the real interface, not a bandwidth model.
 integer host_cursor=0,profile_epoch=0;
 integer host_pending_job=-1,host_pending_kind=-1,cpu_pending_job=-1,cpu_pending_kind=-1;
 integer dma_kind_queue[0:7],dma_job_queue[0:7];
 integer host_first[0:239][0:11],host_last_ack[0:239][0:11],host_count[0:239][0:11];
 integer cpu_first[0:239][0:11],cpu_last_ack[0:239][0:11],cpu_count[0:239][0:11];
 integer dma_first[0:239][0:17],dma_last_ack[0:239][0:17],dma_count[0:239][0:17];
 integer cpu_wait_cycles[0:239],cpu_copy_cycles[0:239];
 reg [7:0] firmware_pc_class[0:1023];string pc_map_path;
 initial begin
  if(!$value$plusargs("pc_map=%s",pc_map_path))$fatal(1,"missing firmware PC class map");
  $readmemh(pc_map_path,firmware_pc_class);
 end
 function automatic integer parameter_kind(input integer offset);
  parameter_kind=-1;
  if(offset>=0 && offset<4608)parameter_kind=0;
  if(offset>=4608 && offset<9216)parameter_kind=1;
  if(offset>=9216 && offset<13824)parameter_kind=2;
  if(offset>=13824 && offset<18432)parameter_kind=3;
  if(offset>=55296 && offset<55552)parameter_kind=4;
  if(offset>=56832 && offset<57344)parameter_kind=5;
  if(offset>=18432 && offset<36864)parameter_kind=6;
  if(offset>=55552 && offset<56576)parameter_kind=7;
  if(offset>=36864 && offset<55296)parameter_kind=8;
  if(offset>=56576 && offset<56832)parameter_kind=9;
  if(offset>=57344 && offset<57856)parameter_kind=10;
 endfunction
 function automatic integer shared_parameter_kind(input [31:0] address);
  shared_parameter_kind=(address>=32'ha0000000 && address<32'ha0020000)?parameter_kind(int'(address[15:0])):-1;
 endfunction
 initial begin
  for(integer j=0;j<240;j=j+1)begin
   cpu_wait_cycles[j]=0;cpu_copy_cycles[j]=0;
   for(integer k=0;k<12;k=k+1)begin host_first[j][k]=-1;host_last_ack[j][k]=-1;host_count[j][k]=0;cpu_first[j][k]=-1;cpu_last_ack[j][k]=-1;cpu_count[j][k]=0;end
   for(integer k=0;k<18;k=k+1)begin dma_first[j][k]=-1;dma_last_ack[j][k]=-1;dma_count[j][k]=0;end
  end
 end
 task update_transfer_profile;
  integer kind,job;
  if(first_load>=0)begin
   // Host port has one response owner at a time.
   if(load_valid && load_ready)begin
    host_pending_job=-1;host_pending_kind=-1;
    if(!load_read)begin
     if(load_addr<18'h20000)kind=parameter_kind(int'(load_addr[15:0]));
     else if(load_addr>=18'h20000 && load_addr<18'h26300)kind=11;
     else kind=-1;
     if(kind>=0 && host_cursor<240)begin
      host_pending_job=host_cursor;host_pending_kind=kind;
      if(host_first[host_cursor][kind]<0)host_first[host_cursor][kind]=cycle;
      host_count[host_cursor][kind]=host_count[host_cursor][kind]+1;
     end
     if(load_addr==18'h3fff0)host_cursor=int'(load_data)/11;
    end
   end
   if(load_rsp_valid && host_pending_job>=0)begin
    host_last_ack[host_pending_job][host_pending_kind]=cycle;host_pending_job=-1;
   end
   if(dut.sysmem_icb_cmd_valid && dut.sysmem_icb_cmd_ready)begin
    cpu_pending_job=-1;cpu_pending_kind=-1;
    if(!dut.sysmem_icb_cmd_read)begin
     if(dut.sysmem_icb_cmd_addr==32'ha007f000)profile_epoch=int'(dut.sysmem_icb_cmd_wdata)>>8;
     kind=shared_parameter_kind(dut.sysmem_icb_cmd_addr);job=profile_epoch-1;
     // A fenced next-WQ copy uses the inactive parameter region while the old
     // epoch still owns the engine. Attribute its bytes to the future layer.
     if(kind>=0 && kind<3 && submissions>0 && job==submissions-1 &&
        dut.sysmem_icb_cmd_addr[16]!=dut.u_kwt_engine.compute.layer.parameter_base[16])job=job+1;
     if(dut.sysmem_icb_cmd_addr>=32'ha0020000 && dut.sysmem_icb_cmd_addr<32'ha0026300 && job%12==0)kind=11;
     if(kind>=0 && job>=0 && job<240)begin
      cpu_pending_job=job;cpu_pending_kind=kind;
      if(cpu_first[job][kind]<0)cpu_first[job][kind]=cycle;
      cpu_count[job][kind]=cpu_count[job][kind]+1;
     end
    end
   end
   if(dut.sysmem_icb_rsp_valid && dut.sysmem_icb_rsp_ready && cpu_pending_job>=0)begin
    cpu_last_ack[cpu_pending_job][cpu_pending_kind]=cycle;cpu_pending_job=-1;
   end
   job=profile_epoch-1;
   if(job>=0 && job<240)begin
    if(pc>=32'h80000000 && pc<32'h80001000)begin
     if(firmware_pc_class[pc[11:2]]==1)cpu_copy_cycles[job]=cpu_copy_cycles[job]+1;
     if(firmware_pc_class[pc[11:2]]==2)cpu_wait_cycles[job]=cpu_wait_cycles[job]+1;
    end
   end
   if(cmd_fire)begin
    kind=shared_parameter_kind(dut.dma_addr);
    if(kind<0)begin
     if(dut.dma_addr>=dut.u_kwt_engine.compute.layer.input_base && dut.dma_addr<dut.u_kwt_engine.compute.layer.input_base+25344)kind=11;
     else if(dut.dma_addr>=32'ha0030000 && dut.dma_addr<32'ha0032000)kind=12;
     else if(dut.dma_addr>=32'ha0032000 && dut.dma_addr<32'ha0034000)kind=13;
     else if(dut.dma_addr==32'ha007f000)kind=14;
     else if(dut.dma_addr>=32'ha0044000 && dut.dma_addr<32'ha0044040)kind=15;
     else if(!dut.dma_read)kind=16;else kind=17;
    end
    job=submissions-1;dma_kind_queue[queue_tail]=kind;dma_job_queue[queue_tail]=job;
    if(dma_first[job][kind]<0)dma_first[job][kind]=cycle;
    dma_count[job][kind]=dma_count[job][kind]+1;
   end
   if(rsp_fire)begin
    kind=dma_kind_queue[queue_head];job=dma_job_queue[queue_head];dma_last_ack[job][kind]=cycle;
   end
   if(dut.u_kwt_engine.compute.layer.done)begin
    job=submissions-1;
    for(integer k=0;k<12;k=k+1)$display("TRANSFER_STEP job=%0d segment=%0d host_first=%0d host_last_ack=%0d host_bytes=%0d cpu_first=%0d cpu_last_ack=%0d cpu_bytes=%0d dma_first=%0d dma_last_ack=%0d dma_bytes=%0d",job,k,host_first[job][k],host_last_ack[job][k],host_count[job][k]*4,cpu_first[job][k],cpu_last_ack[job][k],cpu_count[job][k]*4,dma_first[job][k],dma_last_ack[job][k],dma_count[job][k]*32);
    for(integer k=12;k<18;k=k+1)$display("DMA_EXTRA job=%0d class=%0d first=%0d last_ack=%0d bytes=%0d",job,k,dma_first[job][k],dma_last_ack[job][k],dma_count[job][k]*32);
    $display("CPU_PROFILE job=%0d copy_pc_cycles=%0d host_wait_pc_cycles=%0d",job,cpu_copy_cycles[job],cpu_wait_cycles[job]);$fflush();
   end
  end
 endtask

 // A tile remains live through every required row. Arithmetic results already
 // holding products do not retain a reference to its SRAM weight words.
 generate for(genvar tw=0;tw<3;tw=tw+1)begin: audit_weight_group
  localparam BLOCKS=tw==2?8:2,COLS=tw==1?256:64;
  for(genvar tt=0;tt<8;tt=tt+1)begin: audit_tile
   localparam COUNT=(COLS*BLOCKS-tt*`R3_W_TILE)<0?0:
      (COLS*BLOCKS-tt*`R3_W_TILE<`R3_W_TILE?COLS*BLOCKS-tt*`R3_W_TILE:`R3_W_TILE);
   integer consumed,accepted_now;reg seen_ready,seen_start,seen_free;
   always @* begin
    accepted_now=0;
    for(integer core=0;core<16;core=core+1)
     if(!dut.u_kwt_engine.compute.layer.owner_p && dut.u_kwt_engine.compute.layer.matrix.accept_pending[tw+2] &&
        dut.u_kwt_engine.compute.layer.matrix.pending_mask[tw+2][core] &&
        (int'(dut.u_kwt_engine.compute.layer.matrix.tags[tw+2][core][8:1])*BLOCKS)/`R3_W_TILE==tt)
      accepted_now=accepted_now+1;
   end
   always @(posedge dut.kwt_clk)begin
    if(!dut.u_kwt_engine.compute.layer.reset_clients)begin consumed=0;seen_ready=0;seen_start=0;seen_free=0;end
    else begin
     if(dut.u_kwt_engine.compute.layer.weight_tiles_valid[tw][tt] && !seen_ready)begin
      seen_ready=1;
      $display("WEIGHT_TILE_READY job=%0d op=%0d tile=%0d cycle=%0d blocks=%0d",submissions-1,tw+6,tt,cycle,COUNT);
     end
     if(accepted_now!=0)begin
      if(!seen_ready || seen_free)$fatal(1,"tile consumed before ready or after release");
      if(!seen_start)begin
       seen_start=1;
       $display("WEIGHT_TILE_START job=%0d op=%0d tile=%0d cycle=%0d whole_weight_ready=%0d",submissions-1,tw+6,tt,cycle,dut.u_kwt_engine.compute.layer.step_weight_ready[tw]);
      end
      consumed=consumed+accepted_now;
     end
     if(dut.u_kwt_engine.compute.layer.weight_tiles_release[tw][tt])begin
      if(seen_free || consumed!=99*COUNT)$fatal(1,"tile released with missing consumers");
      seen_free=1;
      $display("WEIGHT_TILE_LAST_CONSUME job=%0d op=%0d tile=%0d cycle=%0d consumed_blocks=%0d",submissions-1,tw+6,tt,cycle,consumed);
      $display("WEIGHT_TILE_FREE job=%0d op=%0d tile=%0d cycle=%0d references=0",submissions-1,tw+6,tt,cycle);
     end
     if(dut.u_kwt_engine.compute.layer.done && COUNT>0 && (!seen_ready || !seen_start || !seen_free || consumed!=99*COUNT))
      $fatal(1,"successful layer missed a weight tile lifetime");
    end
   end
  end
 end endgenerate
// Verification only. D/W refer to live payload, not historical SRAM contents.
// Release occurs at the final accepted operand, including its synchronous read
// carry. K/V and model weights are independently classified in shared banks.
 reg [127:0] bank_live[0:15],bank_is_weight[0:15];
 reg [6:0] pending_address[0:15];
 integer born[0:15][0:127],peak_bytes[0:15],peak_d[0:15],peak_w[0:15],oldest[0:15];
 longint unsigned d_integral[0:15],w_integral[0:15],read_count[0:15],write_count[0:15],idle_count[0:15],conflict_count[0:15];
 integer bank_window=0,bank_active_window=0;
 longint unsigned d_active_integral[0:15],w_active_integral[0:15];
 longint unsigned transport_host_reads=0,transport_host_writes=0,transport_cpu_reads=0,transport_cpu_writes=0;
 reg resources_closed=0;
 initial for(integer b=0;b<16;b=b+1)begin
  bank_live[b]=0;bank_is_weight[b]=0;pending_address[b]=0;peak_bytes[b]=0;peak_d[b]=0;peak_w[b]=0;oldest[b]=0;
  d_integral[b]=0;w_integral[b]=0;read_count[b]=0;write_count[b]=0;idle_count[b]=0;conflict_count[b]=0;
  d_active_integral[b]=0;w_active_integral[b]=0;
 end
 task retire_bank_word(input integer b,input integer a);
  if(!bank_live[b][a])$fatal(1,"matrix bank consumer references invalid word b=%0d a=%0d",b,a);
  bank_live[b][a]=0;
  if(cycle-born[b][a]>oldest[b])oldest[b]=cycle-born[b][a];
 endtask
 task update_resources;
  integer g,a,d_bytes,w_bytes,total_bytes,slot;
  reg rd,wr,retire,is_weight;
  if(first_load>=0 && !resources_closed)begin
   bank_window=bank_window+1;
   if(dut.u_kwt_engine.compute.layer.busy)bank_active_window=bank_active_window+1;
   if(load_valid && load_ready)begin
    if(load_read)transport_host_reads=transport_host_reads+1;else transport_host_writes=transport_host_writes+1;
   end
   if(dut.sysmem_icb_cmd_valid && dut.sysmem_icb_cmd_ready)begin
    if(dut.sysmem_icb_cmd_read)transport_cpu_reads=transport_cpu_reads+1;else transport_cpu_writes=transport_cpu_writes+1;
   end
   for(integer b=0;b<16;b=b+1)begin
    g=dut.u_kwt_engine.compute.layer.owner_p?0:b<2?0:b<4?1:b<6?2:b<11?3:4;
    // Read operands retire after the 99th required input row, per word. No
    // arithmetic result retains a reference to these operand SRAM addresses.
    retire=dut.u_kwt_engine.compute.layer.matrix.bank_last_consume[b];
`ifdef KWT_V0
    // Whole-bank validity waits for column group 56. Each SRAM word has its
    // own last row98 consumer in its corresponding group and retires there.
    if(dut.u_kwt_engine.compute.layer.owner_p && dut.u_kwt_engine.compute.layer.projection==3)begin
     retire=0;
     for(integer p=0;p<8;p=p+1)
      if(dut.u_kwt_engine.compute.layer.matrix.physical_pending[p] && dut.u_kwt_engine.compute.layer.matrix.physical_accept[p] &&
         !dut.u_kwt_engine.compute.layer.matrix.pending_shadow[p] && dut.u_kwt_engine.compute.layer.matrix.pending_bank[p]==b &&
         dut.u_kwt_engine.compute.layer.matrix.tags[0][p][15:9]==98)retire=1;
    end
`endif
    if(dut.u_kwt_engine.compute.layer.reset_clients && retire)retire_bank_word(b,int'(pending_address[b]));
    // The prefetch SRAM copy survives through the stream carry acceptance.
    slot=int'(dut.u_kwt_engine.compute.layer.prefetch.banks.selected);
    if(dut.u_kwt_engine.compute.layer.reset_clients && dut.u_kwt_engine.compute.layer.cache_valid && dut.u_kwt_engine.compute.layer.cache_pop &&
       b==6+slot*2+int'(dut.u_kwt_engine.compute.layer.prefetch.banks.retired[6]))
     retire_bank_word(b,int'(dut.u_kwt_engine.compute.layer.prefetch.banks.retired[5:0]));
    rd=dut.u_kwt_engine.compute.layer.reset_clients && (dut.u_kwt_engine.compute.layer.matrix.bank_read[b] || (dut.u_kwt_engine.compute.layer.cache_rvalid && dut.u_kwt_engine.compute.layer.cache_rready && dut.u_kwt_engine.compute.layer.cache_rbank==b));
    wr=dut.u_kwt_engine.compute.layer.reset_clients && dut.u_kwt_engine.compute.layer.matrix.b_load_valid && dut.u_kwt_engine.compute.layer.matrix.b_load_ready && !dut.u_kwt_engine.compute.layer.matrix.b_load_shadow && dut.u_kwt_engine.compute.layer.matrix.b_load_bank==b;
    if(rd && wr)$fatal(1,"physical single-port B bank read/write conflict");
    if(rd)read_count[b]=read_count[b]+1;
    if(dut.u_kwt_engine.compute.layer.matrix.bank_read[b])pending_address[b]=dut.u_kwt_engine.compute.layer.matrix.bank_address[b];
    if(wr)begin
     a=int'(dut.u_kwt_engine.compute.layer.matrix.b_load_address);
     if(bank_live[b][a])$fatal(1,"matrix SRAM overwrite with live consumer b=%0d a=%0d",b,a);
     is_weight=!(dut.u_kwt_engine.compute.layer.owner_p && dut.u_kwt_engine.compute.layer.preparation.state==4 && dut.u_kwt_engine.compute.layer.projection>=2);
     bank_live[b][a]=1;bank_is_weight[b][a]=is_weight;born[b][a]=cycle;
     write_count[b]=write_count[b]+1;
    end
    if(!dut.u_kwt_engine.compute.layer.reset_clients)bank_live[b]=0;
    if(!rd && !wr)idle_count[b]=idle_count[b]+1;
    if(dut.u_kwt_engine.compute.layer.matrix.b_load_valid && !dut.u_kwt_engine.compute.layer.matrix.b_load_ready && !dut.u_kwt_engine.compute.layer.matrix.b_load_shadow && dut.u_kwt_engine.compute.layer.matrix.b_load_bank==b)
     conflict_count[b]=conflict_count[b]+1;
    d_bytes=$countones(bank_live[b] & ~bank_is_weight[b])*33;
    w_bytes=$countones(bank_live[b] & bank_is_weight[b])*33;total_bytes=d_bytes+w_bytes;
    d_integral[b]=d_integral[b]+d_bytes;w_integral[b]=w_integral[b]+w_bytes;
    if(dut.u_kwt_engine.compute.layer.busy)begin d_active_integral[b]=d_active_integral[b]+d_bytes;w_active_integral[b]=w_active_integral[b]+w_bytes;end
    if(total_bytes>peak_bytes[b])peak_bytes[b]=total_bytes;
    if(d_bytes>peak_d[b])peak_d[b]=d_bytes;
    if(w_bytes>peak_w[b])peak_w[b]=w_bytes;
   end
   if(rsp_fire && last_output[queue_head] && submissions==tasks*12)begin
    resources_closed=1;
    for(integer b=0;b<16;b=b+1)begin
     if(bank_live[b]!=0)$fatal(1,"final output retained matrix payload b=%0d",b);
     $display("BANK_RESOURCE bank=%0d depth=128 width=264 macro_geometry=see_inventory peak_bytes=%0d peak_d=%0d peak_w=%0d d_byte_cycles=%0d w_byte_cycles=%0d window=%0d active_d_byte_cycles=%0d active_w_byte_cycles=%0d active_window=%0d reads=%0d writes=%0d idle=%0d conflicts=%0d oldest_cycles=%0d",b,peak_bytes[b],peak_d[b],peak_w[b],d_integral[b],w_integral[b],bank_window,d_active_integral[b],w_active_integral[b],bank_active_window,read_count[b],write_count[b],idle_count[b],conflict_count[b],oldest[b]);
    end
    $display("TRANSPORT_PHYSICAL host_read_bytes=%0d host_write_bytes=%0d cpu_shared_read_bytes=%0d cpu_shared_write_bytes=%0d",transport_host_reads*4,transport_host_writes*4,transport_cpu_reads*4,transport_cpu_writes*4);
    $fflush();
   end
  end
 endtask
// Fixed shared platform array: source copies are separate from AI SRAM copies.
// Parameter source bytes retire on accepted internal DMA responses. X persists
// through its residual-reader transfer; XQ/Q persist through the final A copy.
 reg [14463:0] shared_w_live[0:1];reg [6335:0] shared_xy_live[0:1];
 reg [1781:0] shared_xq_live=0,shared_q_live=0;
 integer shared_w_birth[0:1][0:14463],shared_xy_birth[0:1][0:6335];
 integer shared_xq_birth[0:1781],shared_q_birth[0:1781];
 reg [31:0] accepted_read_address[0:15];reg [3:0] read_tail=0,read_head=0;
 longint unsigned shared_w_cycles=0,shared_d_cycles=0;integer shared_window=0,shared_w_peak=0,shared_d_peak=0,shared_oldest_w=0,shared_oldest_d=0;
 reg shared_closed=0;
 initial for(integer s=0;s<2;s=s+1)begin shared_w_live[s]=0;shared_xy_live[s]=0;end
 task shared_write_word(input [31:0] address);
  integer s,i;
  if(address>=32'ha0000000 && address<32'ha0020000 && address[15:0]<57856)begin
`ifndef KWT_BCR0
   s=int'(address[16]);i=int'(address[15:2]);
   if(shared_w_live[s][i])$fatal(1,"shared W source overwritten before transfer a=%h",address);
   shared_w_live[s][i]=1;shared_w_birth[s][i]=cycle;
`endif
  end else if((address>=32'ha0020000 && address<32'ha0026300) || (address>=32'ha0028000 && address<32'ha002e300))begin
   s=int'(address[15]);i=int'(address[14:2]);
   if(shared_xy_live[s][i])$fatal(1,"shared X/Y overwritten before residual consumer a=%h",address);
   shared_xy_live[s][i]=1;shared_xy_birth[s][i]=cycle;
  end else if(address>=32'ha0030000 && address<32'ha0030000+7128)begin
   i=int'((address-32'ha0030000)>>2);
   if(shared_xq_live[i])$fatal(1,"shared XQ overwritten before V source copy");
   shared_xq_live[i]=1;shared_xq_birth[i]=cycle;
  end else if(address>=32'ha0032000 && address<32'ha0032000+7128)begin
   i=int'((address-32'ha0032000)>>2);
   if(shared_q_live[i])$fatal(1,"shared Q overwritten before QK source copy");
   shared_q_live[i]=1;shared_q_birth[i]=cycle;
  end
 endtask
 task update_shared_resources;
  integer s,i,w_bytes,d_bytes,r;
  reg [31:0] a;
  if(first_load>=0 && !shared_closed)begin
   shared_window=shared_window+1;
   if(dut.u_kwt_engine.compute.layer.transport.rfire)begin
    accepted_read_address[read_tail]=dut.u_kwt_engine.compute.layer.transport.ra[dut.u_kwt_engine.compute.layer.transport.chosen];read_tail=read_tail+1'b1;
   end
   if(dut.u_kwt_engine.compute.layer.transport.rpop)begin
    a=accepted_read_address[read_head];read_head=read_head+1'b1;
    for(integer lane=0;lane<8;lane=lane+1)begin
     if(a>=32'ha0000000 && a<32'ha0020000 && a[15:0]<57856)begin
`ifndef KWT_BCR0
      s=int'(a[16]);i=int'(a[15:2])+lane;
      if(!shared_w_live[s][i])$fatal(1,"shared W source consumed without acknowledged copy");
      shared_w_live[s][i]=0;
      if(cycle-shared_w_birth[s][i]>shared_oldest_w)shared_oldest_w=cycle-shared_w_birth[s][i];
`endif
     end else if((a>=32'ha0020000 && a<32'ha0026300) || (a>=32'ha0028000 && a<32'ha002e300))begin
      s=int'(a[15]);i=int'(a[14:2])+lane;
      if(!shared_xy_live[s][i])$fatal(1,"shared X/Y source read after retirement a=%h",a);
      // Main client reads X for residual after the first quantization pass.
      if(dut.u_kwt_engine.compute.layer.crspv[3] && dut.u_kwt_engine.compute.layer.crspr[3])begin
       shared_xy_live[s][i]=0;
       if(cycle-shared_xy_birth[s][i]>shared_oldest_d)shared_oldest_d=cycle-shared_xy_birth[s][i];
      end
     end
    end
   end
   if(dut.u_kwt_engine.compute.layer.pa_valid && dut.u_kwt_engine.compute.layer.pa_ready && dut.u_kwt_engine.compute.layer.pa_block==1 && dut.u_kwt_engine.compute.layer.projection==3 && v_final_column_group)begin
    r=int'(dut.u_kwt_engine.compute.layer.preparation.source.load_row);
    for(integer word=0;word<18;word=word+1)begin
     i=r*18+word;
     if(!shared_xq_live[i])$fatal(1,"V consumed invalid shared XQ row");
     shared_xq_live[i]=0;if(cycle-shared_xq_birth[i]>shared_oldest_d)shared_oldest_d=cycle-shared_xq_birth[i];
    end
   end
   if(dut.u_kwt_engine.compute.layer.ma_valid && dut.u_kwt_engine.compute.layer.ma_ready && dut.u_kwt_engine.compute.layer.ma_group==0 && dut.u_kwt_engine.compute.layer.ma_block==1)begin
    r=int'(dut.u_kwt_engine.compute.layer.main.q_packet_row);
    for(integer word=0;word<18;word=word+1)begin
     i=r*18+word;
     if(!shared_q_live[i])$fatal(1,"QK consumed invalid shared Q row r=%0d",r);
     shared_q_live[i]=0;if(cycle-shared_q_birth[i]>shared_oldest_d)shared_oldest_d=cycle-shared_q_birth[i];
    end
   end
   if(dut.sysmem_icb_cmd_valid && dut.sysmem_icb_cmd_ready && !dut.sysmem_icb_cmd_read)
    shared_write_word(dut.sysmem_icb_cmd_addr);
   if(cmd_fire && !dut.dma_read)for(integer lane=0;lane<8;lane=lane+1)begin
    if(dut.dma_wmask[lane*4+:4]==15)shared_write_word(dut.dma_addr+32'(lane*4));
    else if(dut.dma_wmask[lane*4+:4]!=0)$fatal(1,"unexpected subword KWT payload");
   end
   // The harness accepts and checks every output beat. For intermediate
   // tasks this is the external terminal consumer; after the final response
   // the caller may reuse that output region for its next input. The final
   // task additionally retains Y for the firmware's end-of-batch readback.
   if(rsp_fire && last_output[queue_head] && submissions%12==0 && submissions<tasks*12)begin
    s=int'(output_base[15]);
    if($countones(shared_xy_live[s])!=6336)$fatal(1,"terminal task output missing before external consumption");
    for(integer word=0;word<6336;word=word+1)begin
     shared_xy_live[s][word]=0;
     if(cycle-shared_xy_birth[s][word]>shared_oldest_d)shared_oldest_d=cycle-shared_xy_birth[s][word];
    end
    $display("SHARED_TASK_OUTPUT_CONSUMED task=%0d cycle=%0d bytes=25344",submissions/12-1,cycle);$fflush();
   end
   w_bytes=($countones(shared_w_live[0])+$countones(shared_w_live[1]))*4;
   d_bytes=($countones(shared_xy_live[0])+$countones(shared_xy_live[1])+$countones(shared_xq_live)+$countones(shared_q_live))*4;
   shared_w_cycles=shared_w_cycles+w_bytes;shared_d_cycles=shared_d_cycles+d_bytes;
   if(w_bytes>shared_w_peak)shared_w_peak=w_bytes;if(d_bytes>shared_d_peak)shared_d_peak=d_bytes;
   if(rsp_fire && last_output[queue_head] && submissions==tasks*12)begin
    shared_closed=1;
    if(w_bytes!=0 || shared_xq_live!=0 || shared_q_live!=0 || d_bytes!=25344)$fatal(1,"shared source lifetime closure failed");
    $display("SHARED_RESOURCE physical_bytes=524288 physical_macros=16 macro_depth=4096 macro_width=64 peak_d=%0d peak_w=%0d d_byte_cycles=%0d w_byte_cycles=%0d window=%0d final_output_live_bytes=%0d oldest_d=%0d oldest_w=%0d",shared_d_peak,shared_w_peak,shared_d_cycles,shared_w_cycles,shared_window,d_bytes,shared_oldest_d,shared_oldest_w);$fflush();
   end
  end
 endtask
// Payload kept in shallow register slots is included alongside SRAM capacity.
 generate for(genvar ag=0;ag<5;ag=ag+1)begin: audit_a_slots
  localparam AB=ag==1?4:ag==4?8:2,WORDS=(ag==0?4:2)*AB;
  reg [WORDS-1:0] live=0;integer birth[0:WORDS-1],pending_word=0,peak=0,oldest=0,window=0,idx;
  longint unsigned integral=0;
  always @(posedge dut.kwt_clk)if(first_load>=0)begin
   window=window+1;
   if(dut.u_kwt_engine.compute.layer.reset_clients)begin
    if(dut.u_kwt_engine.compute.layer.matrix.accept_pending[ag] && dut.u_kwt_engine.compute.layer.matrix.groups[ag].final_dot)begin
     if(!live[pending_word])$fatal(1,"A slot last-consumer invalid group=%0d",ag);
     live[pending_word]=0;
     if(cycle-birth[pending_word]>oldest)oldest=cycle-birth[pending_word];
    end
    if(dut.u_kwt_engine.compute.layer.matrix.issue[ag])
     pending_word=(ag==0 && !dut.u_kwt_engine.compute.layer.matrix.phase_a?4:0)+int'(dut.u_kwt_engine.compute.layer.matrix.groups[ag].slot)*AB+int'(dut.u_kwt_engine.compute.layer.matrix.groups[ag].block_index);
    if(dut.u_kwt_engine.compute.layer.matrix.a_write[ag])begin
     idx=(ag==0 && !dut.u_kwt_engine.compute.layer.matrix.phase_a?4:0)+int'(dut.u_kwt_engine.compute.layer.matrix.a_load_slot)*AB+int'(dut.u_kwt_engine.compute.layer.matrix.a_load_block);
     if(live[idx])$fatal(1,"A operand overwritten before last consumer group=%0d",ag);
     live[idx]=1;birth[idx]=cycle;
    end
   end else live=0;
   integral=integral+$countones(live)*33;if($countones(live)*33>peak)peak=$countones(live)*33;
   if(rsp_fire && last_output[queue_head] && submissions==tasks*12)begin
    if(live!=0)$fatal(1,"final output retained A operands group=%0d",ag);
    $display("REGISTER_RESOURCE label=A%0d kind=D physical_bytes=%0d peak_bytes=%0d byte_cycles=%0d window=%0d oldest=%0d",ag,WORDS*33,peak,integral,window,oldest);
   end
  end
 end endgenerate
 generate for(genvar sw=0;sw<2;sw=sw+1)begin: audit_shadow
  reg [7:0] live=0;integer birth[0:7],pending_word=0,peak=0,oldest=0,window=0,idx;
  longint unsigned integral=0;
  always @(posedge dut.kwt_clk)if(first_load>=0)begin
   window=window+1;
   if(dut.u_kwt_engine.compute.layer.reset_clients)begin
    if(dut.u_kwt_engine.compute.layer.matrix.shadow_last_consume[sw])begin
     if(!live[pending_word])$fatal(1,"WV shadow last-consumer invalid");live[pending_word]=0;
     if(cycle-birth[pending_word]>oldest)oldest=cycle-birth[pending_word];
    end
    if(dut.u_kwt_engine.compute.layer.matrix.shadow_issue[sw])pending_word=int'(dut.u_kwt_engine.compute.layer.matrix.shadow_issue_address[sw])-120;
    if(dut.u_kwt_engine.compute.layer.matrix.b_load_valid && dut.u_kwt_engine.compute.layer.matrix.b_load_ready && dut.u_kwt_engine.compute.layer.matrix.b_load_shadow && dut.u_kwt_engine.compute.layer.matrix.b_load_bank==sw+2)begin
     idx=int'(dut.u_kwt_engine.compute.layer.matrix.b_load_address)-120;
     if(live[idx])$fatal(1,"WV shadow overwritten before consumer");live[idx]=1;birth[idx]=cycle;
    end
   end else live=0;
   integral=integral+$countones(live)*33;if($countones(live)*33>peak)peak=$countones(live)*33;
   if(rsp_fire && last_output[queue_head] && submissions==tasks*12)begin
    if(live!=0)$fatal(1,"final output retained WV shadow weights");
    $display("REGISTER_RESOURCE label=WV_shadow%0d kind=W physical_bytes=264 peak_bytes=%0d byte_cycles=%0d window=%0d oldest=%0d",sw,peak,integral,window,oldest);
   end
  end
 end endgenerate
integer consumed_x_ring[0:15];
 always @(posedge dut.kwt_clk)begin
  if(!dut.u_kwt_engine.compute.layer.main.x_ring.rst_n)for(integer s=0;s<16;s=s+1)consumed_x_ring[s]=0;
  else begin
   if(dut.u_kwt_engine.compute.layer.main.x_ring.alloc_valid && dut.u_kwt_engine.compute.layer.main.x_ring.alloc_ready)consumed_x_ring[dut.u_kwt_engine.compute.layer.main.x_ring.alloc_slot]=0;
   if(dut.u_kwt_engine.compute.layer.main.x_ring.pop)consumed_x_ring[dut.u_kwt_engine.compute.layer.main.x_ring.m_slot]<=consumed_x_ring[dut.u_kwt_engine.compute.layer.main.x_ring.m_slot]+1;
  end
 end
 payload_bank_audit #(.DEPTH(128),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("x_ring")) data_audit_0(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.x_ring.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.x_ring.storage.write_en),.rd(dut.u_kwt_engine.compute.layer.main.x_ring.storage.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.x_ring.storage.write_address)),
 .conflict(dut.u_kwt_engine.compute.layer.main.x_ring.collision),.retire({1'b0,dut.u_kwt_engine.compute.layer.main.x_ring.pop}),.retire_address0((int'(dut.u_kwt_engine.compute.layer.main.x_ring.m_slot) % 2)*64+consumed_x_ring[dut.u_kwt_engine.compute.layer.main.x_ring.m_slot]),.retire_address1(0));
integer consumed_h_ring[0:15];
 always @(posedge dut.kwt_clk)begin
  if(!dut.u_kwt_engine.compute.layer.main.h_ring.rst_n)for(integer s=0;s<16;s=s+1)consumed_h_ring[s]=0;
  else begin
   if(dut.u_kwt_engine.compute.layer.main.h_ring.alloc_valid && dut.u_kwt_engine.compute.layer.main.h_ring.alloc_ready)consumed_h_ring[dut.u_kwt_engine.compute.layer.main.h_ring.alloc_slot]=0;
   if(dut.u_kwt_engine.compute.layer.main.h_ring.pop)consumed_h_ring[dut.u_kwt_engine.compute.layer.main.h_ring.m_slot]<=consumed_h_ring[dut.u_kwt_engine.compute.layer.main.h_ring.m_slot]+1;
  end
 end
 payload_bank_audit #(.DEPTH(256),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("h_ring")) data_audit_1(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.h_ring.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.h_ring.storage.write_en),.rd(dut.u_kwt_engine.compute.layer.main.h_ring.storage.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.h_ring.storage.write_address)),
 .conflict(dut.u_kwt_engine.compute.layer.main.h_ring.collision),.retire({1'b0,dut.u_kwt_engine.compute.layer.main.h_ring.pop}),.retire_address0((int'(dut.u_kwt_engine.compute.layer.main.h_ring.m_slot) % 4)*64+consumed_h_ring[dut.u_kwt_engine.compute.layer.main.h_ring.m_slot]),.retire_address1(0));
integer consumed_y_ring[0:15];
 always @(posedge dut.kwt_clk)begin
  if(!dut.u_kwt_engine.compute.layer.main.y_ring.rst_n)for(integer s=0;s<16;s=s+1)consumed_y_ring[s]=0;
  else begin
   if(dut.u_kwt_engine.compute.layer.main.y_ring.alloc_valid && dut.u_kwt_engine.compute.layer.main.y_ring.alloc_ready)consumed_y_ring[dut.u_kwt_engine.compute.layer.main.y_ring.alloc_slot]=0;
   if(dut.u_kwt_engine.compute.layer.main.y_ring.pop)consumed_y_ring[dut.u_kwt_engine.compute.layer.main.y_ring.m_slot]<=consumed_y_ring[dut.u_kwt_engine.compute.layer.main.y_ring.m_slot]+1;
  end
 end
 payload_bank_audit #(.DEPTH(128),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("y_ring_owner_in_v_tile0_lane0")) data_audit_2(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.y_ring.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.y_ring.storage.write_en),.rd(dut.u_kwt_engine.compute.layer.main.y_ring.storage.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.y_ring.storage.write_address)),
 .conflict(dut.u_kwt_engine.compute.layer.main.y_ring.collision),.retire({1'b0,dut.u_kwt_engine.compute.layer.main.y_ring.pop}),.retire_address0((int'(dut.u_kwt_engine.compute.layer.main.y_ring.m_slot)%2)*64+consumed_y_ring[dut.u_kwt_engine.compute.layer.main.y_ring.m_slot]),.retire_address1(0));
`ifdef KWT_V1_SHARED_TILES
 `include "round5_v1_tile_observer.svh"
`else
`ifdef KWT_V1_I
`define R5_V_TILE_ARRAY dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.independent
`else
`define R5_V_TILE_ARRAY dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles
`endif
 payload_bank_audit #(.DEPTH(V_TILE_DEPTH),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("v_tile0_lane0")) data_audit_3(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.reset_clients),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(`R5_V_TILE_ARRAY.tiles[0].parity[0].storage.write_en),.rd(`R5_V_TILE_ARRAY.tiles[0].parity[0].storage.read_en),.write_address(int'(`R5_V_TILE_ARRAY.tiles[0].parity[0].storage.write_address)),
 .conflict(1'b0),.retire({1'b0,((dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.pop && dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.result_tile[dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.head]==0) || dut.u_kwt_engine.compute.layer.main.y_ring.pop)}),.retire_address0(dut.u_kwt_engine.compute.layer.v_done?((int'(dut.u_kwt_engine.compute.layer.main.y_ring.m_slot)%2)*64+consumed_y_ring[dut.u_kwt_engine.compute.layer.main.y_ring.m_slot]):(int'(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.m_token)*V_TILE_PAIRS+int'(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.m_pair))),.retire_address1(0));
 payload_bank_audit #(.DEPTH(V_TILE_DEPTH),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("v_tile0_lane1")) data_audit_4(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(`R5_V_TILE_ARRAY.tiles[0].parity[1].storage.write_en),.rd(`R5_V_TILE_ARRAY.tiles[0].parity[1].storage.read_en),.write_address(int'(`R5_V_TILE_ARRAY.tiles[0].parity[1].storage.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.pop && dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.result_tile[dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.head]==0)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.m_token)*V_TILE_PAIRS+int'(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.m_pair)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(V_TILE_DEPTH),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("v_tile1_lane0")) data_audit_5(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(`R5_V_TILE_ARRAY.tiles[1].parity[0].storage.write_en),.rd(`R5_V_TILE_ARRAY.tiles[1].parity[0].storage.read_en),.write_address(int'(`R5_V_TILE_ARRAY.tiles[1].parity[0].storage.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.pop && dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.result_tile[dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.head]==1)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.m_token)*V_TILE_PAIRS+int'(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.m_pair)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(V_TILE_DEPTH),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("v_tile1_lane1")) data_audit_6(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(`R5_V_TILE_ARRAY.tiles[1].parity[1].storage.write_en),.rd(`R5_V_TILE_ARRAY.tiles[1].parity[1].storage.read_en),.write_address(int'(`R5_V_TILE_ARRAY.tiles[1].parity[1].storage.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.pop && dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.result_tile[dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.head]==1)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.m_token)*V_TILE_PAIRS+int'(dut.u_kwt_engine.compute.layer.preparation.v_sink.tiles.m_pair)),.retire_address1(0));
`undef R5_V_TILE_ARRAY
`endif
 payload_bank_audit #(.DEPTH(100),.WIDTH(32),.KIND("D"),.DUAL_PORT(1),.LABEL("score.scores_bank0")) data_audit_7(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.score.scores.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.score.scores.banks[0].memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.score.scores.banks[0].memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.score.scores.banks[0].memory.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.score.scores.pop && (int'(dut.u_kwt_engine.compute.layer.main.score.scores.m_column)+0)%2==0 && int'(dut.u_kwt_engine.compute.layer.main.score.scores.m_column)+0<99)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.score.scores.m_row[0])*50+(int'(dut.u_kwt_engine.compute.layer.main.score.scores.m_column)+0)/2),.retire_address1(0));
 payload_bank_audit #(.DEPTH(100),.WIDTH(32),.KIND("D"),.DUAL_PORT(1),.LABEL("score.scores_bank1")) data_audit_8(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.score.scores.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.score.scores.banks[1].memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.score.scores.banks[1].memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.score.scores.banks[1].memory.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.score.scores.pop && (int'(dut.u_kwt_engine.compute.layer.main.score.scores.m_column)+0)%2==1 && int'(dut.u_kwt_engine.compute.layer.main.score.scores.m_column)+0<99)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.score.scores.m_row[0])*50+(int'(dut.u_kwt_engine.compute.layer.main.score.scores.m_column)+0)/2),.retire_address1(0));
 payload_bank_audit #(.DEPTH(104),.WIDTH(32),.KIND("D"),.DUAL_PORT(1),.LABEL("ffn.raw_bank0")) data_audit_9(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.ffn.raw.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.ffn.raw.banks[0].memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.ffn.raw.banks[0].memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.banks[0].memory.write_address)),
 .conflict(1'b0),.retire({(dut.u_kwt_engine.compute.layer.main.ffn.raw.pop && (int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+1)%5==0 && int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+1<256),(dut.u_kwt_engine.compute.layer.main.ffn.raw.pop && (int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+0)%5==0 && int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+0<256)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_row[0])*52+(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+0)/5),.retire_address1(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_row[0])*52+(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+1)/5));
 payload_bank_audit #(.DEPTH(104),.WIDTH(32),.KIND("D"),.DUAL_PORT(1),.LABEL("ffn.raw_bank1")) data_audit_10(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.ffn.raw.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.ffn.raw.banks[1].memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.ffn.raw.banks[1].memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.banks[1].memory.write_address)),
 .conflict(1'b0),.retire({(dut.u_kwt_engine.compute.layer.main.ffn.raw.pop && (int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+1)%5==1 && int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+1<256),(dut.u_kwt_engine.compute.layer.main.ffn.raw.pop && (int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+0)%5==1 && int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+0<256)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_row[0])*52+(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+0)/5),.retire_address1(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_row[0])*52+(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+1)/5));
 payload_bank_audit #(.DEPTH(104),.WIDTH(32),.KIND("D"),.DUAL_PORT(1),.LABEL("ffn.raw_bank2")) data_audit_11(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.ffn.raw.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.ffn.raw.banks[2].memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.ffn.raw.banks[2].memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.banks[2].memory.write_address)),
 .conflict(1'b0),.retire({(dut.u_kwt_engine.compute.layer.main.ffn.raw.pop && (int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+1)%5==2 && int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+1<256),(dut.u_kwt_engine.compute.layer.main.ffn.raw.pop && (int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+0)%5==2 && int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+0<256)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_row[0])*52+(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+0)/5),.retire_address1(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_row[0])*52+(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+1)/5));
 payload_bank_audit #(.DEPTH(104),.WIDTH(32),.KIND("D"),.DUAL_PORT(1),.LABEL("ffn.raw_bank3")) data_audit_12(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.ffn.raw.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.ffn.raw.banks[3].memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.ffn.raw.banks[3].memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.banks[3].memory.write_address)),
 .conflict(1'b0),.retire({(dut.u_kwt_engine.compute.layer.main.ffn.raw.pop && (int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+1)%5==3 && int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+1<256),(dut.u_kwt_engine.compute.layer.main.ffn.raw.pop && (int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+0)%5==3 && int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+0<256)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_row[0])*52+(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+0)/5),.retire_address1(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_row[0])*52+(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+1)/5));
 payload_bank_audit #(.DEPTH(104),.WIDTH(32),.KIND("D"),.DUAL_PORT(1),.LABEL("ffn.raw_bank4")) data_audit_13(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.ffn.raw.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.ffn.raw.banks[4].memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.ffn.raw.banks[4].memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.banks[4].memory.write_address)),
 .conflict(1'b0),.retire({(dut.u_kwt_engine.compute.layer.main.ffn.raw.pop && (int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+1)%5==4 && int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+1<256),(dut.u_kwt_engine.compute.layer.main.ffn.raw.pop && (int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+0)%5==4 && int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+0<256)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_row[0])*52+(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+0)/5),.retire_address1(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_row[0])*52+(int'(dut.u_kwt_engine.compute.layer.main.ffn.raw.m_column)+1)/5));
`ifndef KWT_Q0
integer retired_raw_qk_0=0;
 always @(posedge dut.kwt_clk)begin
  if(!dut.u_kwt_engine.compute.layer.preparation.raw_sink.child_reset)retired_raw_qk_0<=0;
  else if(dut.u_kwt_engine.compute.layer.preparation.raw_sink.shared_cmd_valid[0] && dut.u_kwt_engine.compute.layer.preparation.raw_sink.shared_cmd_ready[0])retired_raw_qk_0<=0;
  else if(dut.u_kwt_engine.compute.layer.preparation.raw_sink.last_pop[0] || (dut.u_kwt_engine.compute.layer.preparation.raw_sink.shared_s_valid[0] && dut.u_kwt_engine.compute.layer.preparation.raw_sink.shared_s_ready[0]))
   retired_raw_qk_0<=retired_raw_qk_0+1;
 end
integer retired_raw_qk_1=0;
 always @(posedge dut.kwt_clk)begin
  if(!dut.u_kwt_engine.compute.layer.preparation.raw_sink.child_reset)retired_raw_qk_1<=0;
  else if(dut.u_kwt_engine.compute.layer.preparation.raw_sink.shared_cmd_valid[1] && dut.u_kwt_engine.compute.layer.preparation.raw_sink.shared_cmd_ready[1])retired_raw_qk_1<=0;
  else if(dut.u_kwt_engine.compute.layer.preparation.raw_sink.last_pop[1] || (dut.u_kwt_engine.compute.layer.preparation.raw_sink.shared_s_valid[1] && dut.u_kwt_engine.compute.layer.preparation.raw_sink.shared_s_ready[1]))
   retired_raw_qk_1<=retired_raw_qk_1+1;
 end
 payload_bank_audit #(.DEPTH(64),.WIDTH(32),.KIND("D"),.DUAL_PORT(1),.LABEL("raw_qk_parity0")) data_audit_14(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.preparation.raw_sink.child_reset),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.preparation.raw_sink.parity_banks[0].storage.write_en),.rd(dut.u_kwt_engine.compute.layer.preparation.raw_sink.parity_banks[0].storage.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.preparation.raw_sink.parity_banks[0].storage.write_address)),
 .conflict((dut.u_kwt_engine.compute.layer.preparation.raw_sink.conflict && dut.u_kwt_engine.compute.layer.preparation.raw_sink.read_bank[0]==0)),.retire({(dut.u_kwt_engine.compute.layer.preparation.raw_sink.shared_s_valid[1] && dut.u_kwt_engine.compute.layer.preparation.raw_sink.shared_s_ready[1] && retired_raw_qk_1%2==0),(dut.u_kwt_engine.compute.layer.preparation.raw_sink.shared_s_valid[0] && dut.u_kwt_engine.compute.layer.preparation.raw_sink.shared_s_ready[0] && retired_raw_qk_0%2==0)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.preparation.raw_sink.active_row[0][0])*32+0*16+retired_raw_qk_0/2),.retire_address1(int'(dut.u_kwt_engine.compute.layer.preparation.raw_sink.active_row[1][0])*32+1*16+retired_raw_qk_1/2));
 payload_bank_audit #(.DEPTH(64),.WIDTH(32),.KIND("D"),.DUAL_PORT(1),.LABEL("raw_qk_parity1")) data_audit_15(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.preparation.raw_sink.child_reset),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.preparation.raw_sink.parity_banks[1].storage.write_en),.rd(dut.u_kwt_engine.compute.layer.preparation.raw_sink.parity_banks[1].storage.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.preparation.raw_sink.parity_banks[1].storage.write_address)),
 .conflict((dut.u_kwt_engine.compute.layer.preparation.raw_sink.conflict && dut.u_kwt_engine.compute.layer.preparation.raw_sink.read_bank[0]==1)),.retire({(dut.u_kwt_engine.compute.layer.preparation.raw_sink.shared_s_valid[1] && dut.u_kwt_engine.compute.layer.preparation.raw_sink.shared_s_ready[1] && retired_raw_qk_1%2==1),(dut.u_kwt_engine.compute.layer.preparation.raw_sink.shared_s_valid[0] && dut.u_kwt_engine.compute.layer.preparation.raw_sink.shared_s_ready[0] && retired_raw_qk_0%2==1)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.preparation.raw_sink.active_row[0][0])*32+0*16+retired_raw_qk_0/2),.retire_address1(int'(dut.u_kwt_engine.compute.layer.preparation.raw_sink.active_row[1][0])*32+1*16+retired_raw_qk_1/2));
`else
`include "round5_q0_observer.svh"
`endif
`ifndef KWT_G0
integer retired_gelu_0=0;
 always @(posedge dut.kwt_clk)begin
  if(!dut.u_kwt_engine.compute.layer.main.ffn.child_reset)retired_gelu_0<=0;
  else if(dut.u_kwt_engine.compute.layer.main.ffn.shared_cmd_valid[0] && dut.u_kwt_engine.compute.layer.main.ffn.shared_cmd_ready[0])retired_gelu_0<=0;
  else if(dut.u_kwt_engine.compute.layer.main.ffn.last_pop[0] || (dut.u_kwt_engine.compute.layer.main.ffn.shared_s_valid[0] && dut.u_kwt_engine.compute.layer.main.ffn.shared_s_ready[0]))
   retired_gelu_0<=retired_gelu_0+1;
 end
integer retired_gelu_1=0;
 always @(posedge dut.kwt_clk)begin
  if(!dut.u_kwt_engine.compute.layer.main.ffn.child_reset)retired_gelu_1<=0;
  else if(dut.u_kwt_engine.compute.layer.main.ffn.shared_cmd_valid[1] && dut.u_kwt_engine.compute.layer.main.ffn.shared_cmd_ready[1])retired_gelu_1<=0;
  else if(dut.u_kwt_engine.compute.layer.main.ffn.last_pop[1] || (dut.u_kwt_engine.compute.layer.main.ffn.shared_s_valid[1] && dut.u_kwt_engine.compute.layer.main.ffn.shared_s_ready[1]))
   retired_gelu_1<=retired_gelu_1+1;
 end
 payload_bank_audit #(.DEPTH(128),.WIDTH(32),.KIND("D"),.DUAL_PORT(1),.LABEL("gelu_bank0")) data_audit_16(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.ffn.child_reset),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.ffn.gelu_banks[0].storage.write_en),.rd(dut.u_kwt_engine.compute.layer.main.ffn.gelu_banks[0].storage.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.ffn.gelu_banks[0].storage.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.ffn.shared_s_valid[0] && dut.u_kwt_engine.compute.layer.main.ffn.shared_s_ready[0] && retired_gelu_0%2==0)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.ffn.active_row[0][0])*64+int'(dut.u_kwt_engine.compute.layer.main.ffn.active_block[0][2:1])*16+retired_gelu_0/2),.retire_address1(0));
 payload_bank_audit #(.DEPTH(128),.WIDTH(32),.KIND("D"),.DUAL_PORT(1),.LABEL("gelu_bank1")) data_audit_17(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.ffn.child_reset),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.ffn.gelu_banks[1].storage.write_en),.rd(dut.u_kwt_engine.compute.layer.main.ffn.gelu_banks[1].storage.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.ffn.gelu_banks[1].storage.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.ffn.shared_s_valid[0] && dut.u_kwt_engine.compute.layer.main.ffn.shared_s_ready[0] && retired_gelu_0%2==1)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.ffn.active_row[0][0])*64+int'(dut.u_kwt_engine.compute.layer.main.ffn.active_block[0][2:1])*16+retired_gelu_0/2),.retire_address1(0));
 payload_bank_audit #(.DEPTH(128),.WIDTH(32),.KIND("D"),.DUAL_PORT(1),.LABEL("gelu_bank2")) data_audit_18(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.ffn.child_reset),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.ffn.gelu_banks[2].storage.write_en),.rd(dut.u_kwt_engine.compute.layer.main.ffn.gelu_banks[2].storage.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.ffn.gelu_banks[2].storage.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.ffn.shared_s_valid[1] && dut.u_kwt_engine.compute.layer.main.ffn.shared_s_ready[1] && retired_gelu_1%2==0)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.ffn.active_row[1][0])*64+int'(dut.u_kwt_engine.compute.layer.main.ffn.active_block[1][2:1])*16+retired_gelu_1/2),.retire_address1(0));
 payload_bank_audit #(.DEPTH(128),.WIDTH(32),.KIND("D"),.DUAL_PORT(1),.LABEL("gelu_bank3")) data_audit_19(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.ffn.child_reset),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.ffn.gelu_banks[3].storage.write_en),.rd(dut.u_kwt_engine.compute.layer.main.ffn.gelu_banks[3].storage.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.ffn.gelu_banks[3].storage.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.ffn.shared_s_valid[1] && dut.u_kwt_engine.compute.layer.main.ffn.shared_s_ready[1] && retired_gelu_1%2==1)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.ffn.active_row[1][0])*64+int'(dut.u_kwt_engine.compute.layer.main.ffn.active_block[1][2:1])*16+retired_gelu_1/2),.retire_address1(0));
`else
`include "round5_g0_observer.svh"
`endif
`ifdef KWT_S0
 `include "round5_shared_quant_bank_observer.svh"
`else
 payload_bank_audit #(.DEPTH(V_QUANT_DEPTH),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("quant0")) data_audit_20(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.quantizers[0].scalar_mode.quant.quant.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.quantizers[0].scalar_mode.quant.quant.payload.write_en),.rd(dut.u_kwt_engine.compute.layer.quantizers[0].scalar_mode.quant.quant.payload.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.quantizers[0].scalar_mode.quant.quant.payload.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.quantizers[0].scalar_mode.quant.quant.m_valid && dut.u_kwt_engine.compute.layer.quantizers[0].scalar_mode.quant.quant.m_ready && dut.u_kwt_engine.compute.layer.quantizers[0].scalar_mode.quant.quant.output_index<dut.u_kwt_engine.compute.layer.quantizers[0].scalar_mode.quant.quant.length[dut.u_kwt_engine.compute.layer.quantizers[0].scalar_mode.quant.quant.retire])}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.quantizers[0].scalar_mode.quant.quant.retire)*32+int'(dut.u_kwt_engine.compute.layer.quantizers[0].scalar_mode.quant.quant.output_index)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(V_QUANT_DEPTH),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("quant1")) data_audit_21(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.quantizers[1].scalar_mode.quant.quant.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.quantizers[1].scalar_mode.quant.quant.payload.write_en),.rd(dut.u_kwt_engine.compute.layer.quantizers[1].scalar_mode.quant.quant.payload.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.quantizers[1].scalar_mode.quant.quant.payload.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.quantizers[1].scalar_mode.quant.quant.m_valid && dut.u_kwt_engine.compute.layer.quantizers[1].scalar_mode.quant.quant.m_ready && dut.u_kwt_engine.compute.layer.quantizers[1].scalar_mode.quant.quant.output_index<dut.u_kwt_engine.compute.layer.quantizers[1].scalar_mode.quant.quant.length[dut.u_kwt_engine.compute.layer.quantizers[1].scalar_mode.quant.quant.retire])}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.quantizers[1].scalar_mode.quant.quant.retire)*32+int'(dut.u_kwt_engine.compute.layer.quantizers[1].scalar_mode.quant.quant.output_index)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(32),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("quant2_lo_shared64")) data_audit_22(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.input_good && |dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.write_mask[31:0]),.rd(dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.ram_read),.write_address(int'(dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.payload.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.pop && (dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.paired[dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.retire] || !dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.index[0]))}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.retire)*16+int'(dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.index)/2),.retire_address1(0));
 payload_bank_audit #(.DEPTH(32),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("quant2_hi_shared64")) data_audit_22_hi(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.input_good && |dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.write_mask[63:32]),.rd(dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.ram_read),.write_address(int'(dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.payload.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.pop && (dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.second || (!dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.paired[dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.retire] && dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.index[0])))}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.retire)*16+int'(dut.u_kwt_engine.compute.layer.quantizers[2].wide_mode.quant.quant.index)/2),.retire_address1(0));
 payload_bank_audit #(.DEPTH(32),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("quant3_lo_shared64")) data_audit_23(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.input_good && |dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.write_mask[31:0]),.rd(dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.ram_read),.write_address(int'(dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.payload.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.pop && (dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.paired[dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.retire] || !dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.index[0]))}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.retire)*16+int'(dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.index)/2),.retire_address1(0));
 payload_bank_audit #(.DEPTH(32),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("quant3_hi_shared64")) data_audit_23_hi(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.input_good && |dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.write_mask[63:32]),.rd(dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.ram_read),.write_address(int'(dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.payload.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.pop && (dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.second || (!dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.paired[dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.retire] && dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.index[0])))}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.retire)*16+int'(dut.u_kwt_engine.compute.layer.quantizers[3].wide_mode.quant.quant.index)/2),.retire_address1(0));

`endif
 payload_bank_audit #(.DEPTH(99),.WIDTH(24),.KIND("D"),.DUAL_PORT(0),.LABEL("softmax_input_cache0")) data_audit_24(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.score.softmax.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.score.softmax.payload_banks[0].input_cache.write_en),.rd(dut.u_kwt_engine.compute.layer.main.score.softmax.payload_banks[0].input_cache.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.score.softmax.payload_banks[0].input_cache.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.score.softmax.exp_read_valid && dut.u_kwt_engine.compute.layer.main.score.softmax.exp_ibank==0)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.score.softmax.exp_read_index)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(99),.WIDTH(25),.KIND("D"),.DUAL_PORT(0),.LABEL("softmax_exponent_cache0")) data_audit_25(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.score.softmax.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.score.softmax.payload_banks[0].exponent_cache.write_en),.rd(dut.u_kwt_engine.compute.layer.main.score.softmax.payload_banks[0].exponent_cache.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.score.softmax.payload_banks[0].exponent_cache.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.score.softmax.norm_accept && dut.u_kwt_engine.compute.layer.main.score.softmax.norm_ebank==0)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.score.softmax.norm_read_index)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(32),.WIDTH(17),.KIND("D"),.DUAL_PORT(0),.LABEL("softmax_probability_cache0")) data_audit_26(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.score.softmax.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.score.softmax.payload_banks[0].probability_cache.write_en),.rd(dut.u_kwt_engine.compute.layer.main.score.softmax.payload_banks[0].probability_cache.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.score.softmax.payload_banks[0].probability_cache.write_address)),
 .conflict(1'b0),.retire({1'b0,((dut.u_kwt_engine.compute.layer.main.score.softmax.m_valid && dut.u_kwt_engine.compute.layer.main.score.softmax.m_ready && dut.u_kwt_engine.compute.layer.main.score.softmax.p_output_index<dut.u_kwt_engine.compute.layer.main.score.softmax.p_length[dut.u_kwt_engine.compute.layer.main.score.softmax.p_retire]) && dut.u_kwt_engine.compute.layer.main.score.softmax.p_retire==0)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.score.softmax.p_output_index)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(99),.WIDTH(24),.KIND("D"),.DUAL_PORT(0),.LABEL("softmax_input_cache1")) data_audit_27(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.score.softmax.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.score.softmax.payload_banks[1].input_cache.write_en),.rd(dut.u_kwt_engine.compute.layer.main.score.softmax.payload_banks[1].input_cache.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.score.softmax.payload_banks[1].input_cache.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.score.softmax.exp_read_valid && dut.u_kwt_engine.compute.layer.main.score.softmax.exp_ibank==1)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.score.softmax.exp_read_index)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(99),.WIDTH(25),.KIND("D"),.DUAL_PORT(0),.LABEL("softmax_exponent_cache1")) data_audit_28(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.score.softmax.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.score.softmax.payload_banks[1].exponent_cache.write_en),.rd(dut.u_kwt_engine.compute.layer.main.score.softmax.payload_banks[1].exponent_cache.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.score.softmax.payload_banks[1].exponent_cache.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.score.softmax.norm_accept && dut.u_kwt_engine.compute.layer.main.score.softmax.norm_ebank==1)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.score.softmax.norm_read_index)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(32),.WIDTH(17),.KIND("D"),.DUAL_PORT(0),.LABEL("softmax_probability_cache1")) data_audit_29(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.score.softmax.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.score.softmax.payload_banks[1].probability_cache.write_en),.rd(dut.u_kwt_engine.compute.layer.main.score.softmax.payload_banks[1].probability_cache.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.score.softmax.payload_banks[1].probability_cache.write_address)),
 .conflict(1'b0),.retire({1'b0,((dut.u_kwt_engine.compute.layer.main.score.softmax.m_valid && dut.u_kwt_engine.compute.layer.main.score.softmax.m_ready && dut.u_kwt_engine.compute.layer.main.score.softmax.p_output_index<dut.u_kwt_engine.compute.layer.main.score.softmax.p_length[dut.u_kwt_engine.compute.layer.main.score.softmax.p_retire]) && dut.u_kwt_engine.compute.layer.main.score.softmax.p_retire==1)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.score.softmax.p_output_index)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(64),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("ln0_input0")) data_audit_30(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.x_banks[0].memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.x_banks[0].memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.x_banks[0].memory.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nbusy && !dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nmode && dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nvalid && !dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.normal_error && dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nbank==0)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nindex)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(64),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("ln0_input1")) data_audit_31(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.x_banks[1].memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.x_banks[1].memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.x_banks[1].memory.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nbusy && !dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nmode && dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nvalid && !dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.normal_error && dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nbank==1)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nindex)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(64),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("ln0_input2")) data_audit_32(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.x_banks[2].memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.x_banks[2].memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.x_banks[2].memory.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nbusy && !dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nmode && dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nvalid && !dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.normal_error && dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nbank==2)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nindex)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(64),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("ln0_input3")) data_audit_33(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.x_banks[3].memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.x_banks[3].memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.x_banks[3].memory.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nbusy && !dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nmode && dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nvalid && !dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.normal_error && dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nbank==3)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nindex)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(64),.WIDTH(29),.KIND("D"),.DUAL_PORT(0),.LABEL("ln0_normalized")) data_audit_34(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.normalized_memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.normalized_memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.normalized_memory.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.m_valid && dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.m_ready)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.aindex)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(128),.WIDTH(32),.KIND("W"),.DUAL_PORT(1),.LABEL("ln0_gamma_memory")) data_audit_35(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.gamma_memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.gamma_memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.gamma_memory.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.m_valid && dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.m_ready && dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.m_tag[15:9]==98)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.sets[dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nbank])*64+int'(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.aindex)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(128),.WIDTH(32),.KIND("W"),.DUAL_PORT(1),.LABEL("ln0_beta_memory")) data_audit_36(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.beta_memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.beta_memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.beta_memory.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.m_valid && dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.m_ready && dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.m_tag[15:9]==98)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.sets[dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.nbank])*64+int'(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.norm.aindex)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(64),.WIDTH(32),.KIND("W"),.DUAL_PORT(0),.LABEL("residual0_bias")) data_audit_37(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.biases.write_en),.rd(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.biases.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.biases.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.first_accept && dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.input_tags[dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.input_head][15:9]==98)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.input_tags[dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.input_head][8:1])),.retire_address1(0));
 payload_bank_audit #(.DEPTH(64),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("ln1_input0")) data_audit_38(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.x_banks[0].memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.x_banks[0].memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.x_banks[0].memory.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nbusy && !dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nmode && dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nvalid && !dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.normal_error && dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nbank==0)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nindex)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(64),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("ln1_input1")) data_audit_39(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.x_banks[1].memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.x_banks[1].memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.x_banks[1].memory.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nbusy && !dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nmode && dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nvalid && !dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.normal_error && dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nbank==1)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nindex)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(64),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("ln1_input2")) data_audit_40(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.x_banks[2].memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.x_banks[2].memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.x_banks[2].memory.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nbusy && !dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nmode && dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nvalid && !dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.normal_error && dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nbank==2)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nindex)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(64),.WIDTH(32),.KIND("D"),.DUAL_PORT(0),.LABEL("ln1_input3")) data_audit_41(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.x_banks[3].memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.x_banks[3].memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.x_banks[3].memory.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nbusy && !dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nmode && dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nvalid && !dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.normal_error && dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nbank==3)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nindex)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(64),.WIDTH(29),.KIND("D"),.DUAL_PORT(0),.LABEL("ln1_normalized")) data_audit_42(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.normalized_memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.normalized_memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.normalized_memory.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.m_valid && dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.m_ready)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.aindex)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(128),.WIDTH(32),.KIND("W"),.DUAL_PORT(1),.LABEL("ln1_gamma_memory")) data_audit_43(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.gamma_memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.gamma_memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.gamma_memory.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.m_valid && dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.m_ready && dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.m_tag[15:9]==98)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.sets[dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nbank])*64+int'(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.aindex)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(128),.WIDTH(32),.KIND("W"),.DUAL_PORT(1),.LABEL("ln1_beta_memory")) data_audit_44(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.beta_memory.write_en),.rd(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.beta_memory.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.beta_memory.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.m_valid && dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.m_ready && dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.m_tag[15:9]==98)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.sets[dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.nbank])*64+int'(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.norm.aindex)),.retire_address1(0));
 payload_bank_audit #(.DEPTH(64),.WIDTH(32),.KIND("W"),.DUAL_PORT(0),.LABEL("residual1_bias")) data_audit_45(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.biases.write_en),.rd(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.biases.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.biases.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.first_accept && dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.input_tags[dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.input_head][15:9]==98)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.input_tags[dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.input_head][8:1])),.retire_address1(0));
 payload_bank_audit #(.DEPTH(128),.WIDTH(32),.KIND("W"),.DUAL_PORT(0),.LABEL("ffn1_bias0")) data_audit_46(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.ffn.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[0].biases.write_en),.rd(dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[0].biases.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[0].biases.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.ffn.input_valid && (&dut.u_kwt_engine.compute.layer.main.ffn.add_s_ready) && dut.u_kwt_engine.compute.layer.main.ffn.input_tag[15:9]==98)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.ffn.input_tag[8:2])),.retire_address1(0));
 payload_bank_audit #(.DEPTH(128),.WIDTH(32),.KIND("W"),.DUAL_PORT(0),.LABEL("ffn1_bias1")) data_audit_47(
 .clk(dut.kwt_clk),.valid_reset(dut.u_kwt_engine.compute.layer.main.ffn.rst_n),.observe(first_load>=0),
 .close_window(rsp_fire && last_output[queue_head] && submissions==tasks*12),.cycle(cycle),
 .wr(dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[1].biases.write_en),.rd(dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[1].biases.read_en),.write_address(int'(dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[1].biases.write_address)),
 .conflict(1'b0),.retire({1'b0,(dut.u_kwt_engine.compute.layer.main.ffn.input_valid && (&dut.u_kwt_engine.compute.layer.main.ffn.add_s_ready) && dut.u_kwt_engine.compute.layer.main.ffn.input_tag[15:9]==98)}),.retire_address0(int'(dut.u_kwt_engine.compute.layer.main.ffn.input_tag[8:2])),.retire_address1(0));
 always @* begin
  r3_memory_observation::observe=first_load>=0;
  r3_memory_observation::close_window=rsp_fire && last_output[queue_head] && submissions==tasks*12;
 end

 generate for(genvar rg=0;rg<5;rg=rg+1)begin: round4_waits
  longint unsigned counts[0:5];
  initial for(integer j=0;j<6;j=j+1)counts[j]=0;
  always @(posedge dut.kwt_clk)if(first_load>=0)begin
   if(dut.u_kwt_engine.compute.layer.matrix.issue[rg])counts[0]=counts[0]+1;
   else if(dut.u_kwt_engine.compute.layer.matrix.groups[rg].running)begin
    if(!dut.u_kwt_engine.compute.layer.matrix.groups[rg].advance)counts[1]=counts[1]+1;
    else if(!dut.u_kwt_engine.compute.layer.owner_p && !(&dut.u_kwt_engine.compute.layer.matrix.groups[rg].weight_available))counts[2]=counts[2]+1;
    else if(dut.u_kwt_engine.compute.layer.matrix.groups[rg].boundary_load)counts[3]=counts[3]+1;
    else if(dut.u_kwt_engine.compute.layer.matrix.groups[rg].block_index==0 && !(&dut.u_kwt_engine.compute.layer.matrix.groups[rg].first_credit))counts[4]=counts[4]+1;
    else counts[5]=counts[5]+1;
   end
   if(rsp_fire && last_output[queue_head] && submissions==tasks*12)
    $display("R4_MATRIX group=%0d issue=%0d operator_wait=%0d weight_wait=%0d load_wait=%0d credit_wait=%0d rate_or_other_wait=%0d",rg,counts[0],counts[1],counts[2],counts[3],counts[4],counts[5]);
  end
 end endgenerate
 `include "round5_observer.svh"
`ifdef KWT_S0
 `include "round5_shared_quant_observer.svh"
`endif
`ifdef KWT_V1
 `include "round5_v1_observer.svh"
`endif
`ifdef KWT_P0
`include "round5_p0_observer.svh"
`endif
 `include "round5_blocks.svh"
`ifdef KWT_BCR0
 `include "round5_bcr_observer.svh"
`ifdef KWT_BCR1
 `include "round5_bcr_source_observer.svh"
`endif
`endif
endmodule

// Verification-only scalar payload bank observer, emitted outside the DUT.
module payload_bank_audit #(parameter DEPTH=128,WIDTH=32,DUAL_PORT=0,parameter LABEL="bank",KIND="D")(
 input clk,valid_reset,observe,close_window,input integer cycle,
 input wr,rd,input integer write_address,input conflict,
 input [1:0] retire,input integer retire_address0,retire_address1
);
 reg [DEPTH-1:0] live=0;
 integer birth[0:DEPTH-1],peak=0,oldest=0,window=0,active_window=0;
 longint unsigned bit_cycles=0,active_bit_cycles=0,reads=0,writes=0,idle=0,conflicts=0;
 reg previous_valid=0;integer bytes_now,a;
 task remove_word(input integer address);
  if(address<0 || address>=DEPTH || !live[address])$fatal(1,"%s invalid final consumer a=%0d",LABEL,address);
  live[address]=0;
  if(cycle-birth[address]>oldest)oldest=cycle-birth[address];
 endtask
 always @(posedge clk)begin
  if(observe)begin
   window=window+1;
   if(valid_reset)begin
    active_window=active_window+1;
    if(retire[0])remove_word(retire_address0);
    if(retire[1])remove_word(retire_address1);
    if(wr)begin
     if(write_address<0 || write_address>=DEPTH || live[write_address])$fatal(1,"%s live overwrite a=%0d",LABEL,write_address);
     live[write_address]=1;birth[write_address]=cycle;writes=writes+1;
    end
    if(rd)reads=reads+1;
    if(!DUAL_PORT && wr && rd)$fatal(1,"%s SP port conflict",LABEL);
   end else begin
    if(previous_valid && live!=0)$fatal(1,"%s invalidated before final consumer",LABEL);
    live=0;
   end
   if(!rd && !wr)idle=idle+1;
   if(conflict)conflicts=conflicts+1;
   bytes_now=$countones(live)*WIDTH;
   if(bytes_now>peak)peak=bytes_now;
   bit_cycles=bit_cycles+bytes_now;
   if(valid_reset)active_bit_cycles=active_bit_cycles+bytes_now;
   if(close_window)begin
    if(live!=0)$fatal(1,"%s remained live after final output",LABEL);
    $display("DATA_BANK label=%s kind=%s depth=%0d width=%0d macro_depth=%0d macro_count=%0d physical_bytes=%0d peak_bits=%0d peak_bytes=%0d bit_cycles=%0d byte_cycles=%0d window=%0d active_bit_cycles=%0d active_byte_cycles=%0d active_window=%0d reads=%0d writes=%0d conflicts=%0d idle=%0d oldest_cycles=%0d",LABEL,KIND,DEPTH,WIDTH,DEPTH>256?1024:128,((WIDTH+15)/16)*((DEPTH+(DEPTH>256?1023:127))/(DEPTH>256?1024:128)),((WIDTH+15)/16)*2*((DEPTH+(DEPTH>256?1023:127))/(DEPTH>256?1024:128))*(DEPTH>256?1024:128),peak,(peak+7)/8,bit_cycles,bit_cycles/8,window,active_bit_cycles,active_bit_cycles/8,active_window,reads,writes,conflicts,idle,oldest);
   end
  end
  previous_valid=valid_reset;
 end
endmodule
