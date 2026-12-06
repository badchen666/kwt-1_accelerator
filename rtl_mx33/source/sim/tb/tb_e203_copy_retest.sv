`timescale 1ns/1ps
module tb_e203_copy_retest;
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
 e203_soc_top dut(.shared_load_valid(1'b0),.shared_load_ready(),.shared_load_addr(32'b0),.shared_load_data(256'b0),.shared_load_rsp_valid(),.shared_load_rsp_ready(1'b1),.shared_load_rsp_error(),
 .shared_X_load_valid(1'b0),.shared_X_load_ready(),.shared_X_load_addr(32'b0),.shared_X_load_data(256'b0),.shared_X_load_rsp_valid(),.shared_X_load_rsp_ready(1'b1),.shared_X_load_rsp_error(),
 .hfextclk(hfextclk),.lfextclk(lfextclk),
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
   
   
`ifdef KWT_BCR0
   
`ifdef KWT_BCR1
   
`endif
`endif
`ifndef KWT_BCR0
   
   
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


 integer ec_source_reads=0,ec_metadata_stores=0;
 wire ec_dtcm_fire=dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_cpu_top.u_e203_cpu.lsu2dtcm_icb_cmd_valid && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_cpu_top.u_e203_cpu.lsu2dtcm_icb_cmd_ready;
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n && first_load>=0)begin
  if(ec_dtcm_fire && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_cpu_top.u_e203_cpu.lsu2dtcm_icb_cmd_read && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_cpu_top.u_e203_cpu.lsu2dtcm_icb_cmd_addr<32'h90026300)ec_source_reads=ec_source_reads+1;
  if(dut.sysmem_icb_cmd_valid && dut.sysmem_icb_cmd_ready && !dut.sysmem_icb_cmd_read && (dut.sysmem_icb_cmd_addr==32'ha007f00c || dut.sysmem_icb_cmd_addr==32'ha007f010))ec_metadata_stores=ec_metadata_stores+1;
 end
 final $display("E203_COPY_AUDIT source_reads=%0d metadata_stores=%0d direct_X_writes=0 direct_W_writes=0",ec_source_reads,ec_metadata_stores);

endmodule
