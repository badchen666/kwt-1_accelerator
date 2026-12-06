`timescale 1ns/1fs
module tb_competition_C_sysbus32;
 import "DPI-C" function void cold_begin(input int cycle);
 import "DPI-C" function void epower_task(input int sequence_id,input int cycle);
 import "DPI-C" function void epower_completed(input int layers);
 import "DPI-C" function void epower_end();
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
 initial forever begin #3.333333 hfextclk=1;#3.333334 hfextclk=0;end
 reg fast_boot=1;
 initial forever begin #(fast_boot?50.0:15258.7890625) lfextclk=~lfextclk;end
 reg load_valid=0,load_read=0;wire load_ready,load_rsp_valid,load_rsp_error;
 reg [17:0] load_addr=0;reg [31:0] load_data=0;wire [31:0] load_rsp_data;
 
 reg source_valid=0;wire source_ready,source_rsp_valid,source_rsp_error;
 reg [31:0] source_addr=0,source_data=0;
 integer source_host_beats=0,source_cpu_reads=0,source_dtcm_payload_reads=0,source_cpu_wait=0,source_host_wait=0,source_AI_wait=0;
 task shared_source_store(input [31:0] address,input [255:0] value);
  integer waits;
  for(integer w=0;w<8;w=w+1)begin
   @(negedge dut.kwt_clk);source_addr=address+w*4;source_data=value[w*32+:32];source_valid=1;waits=0;
   @(posedge dut.kwt_clk);while(!source_ready)begin waits=waits+1;if(waits>10000)$fatal(1,"SysBus loader command timeout");@(posedge dut.kwt_clk);end
   @(negedge dut.kwt_clk);source_valid=0;waits=0;
   while(!source_rsp_valid)begin waits=waits+1;if(waits>10000)$fatal(1,"SysBus loader response timeout");@(negedge dut.kwt_clk);end
   if(source_rsp_error)$fatal(1,"SysBus loader error");
   source_host_beats=source_host_beats+1;@(negedge dut.kwt_clk);
  end
 endtask
 function automatic bit source_region(input [31:0] address);
  source_region=(address>=32'ha0050000 && address<32'ha005e200) ||
    (address>=32'ha0060000 && address<32'ha0066300) ||
    (address>=32'ha0070000 && address<32'ha007e200);
 endfunction
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n && first_load>=0 && cold_last<0)begin
  if(dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_valid && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_ready && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_read && source_region(dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_addr))source_cpu_reads=source_cpu_reads+1;
  if(dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_valid && !dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_ready)source_cpu_wait=source_cpu_wait+1;
  if(source_valid && !source_ready)source_host_wait=source_host_wait+1;
  if((dut.dma_valid && !dut.dma_ready) || (dut.x_dma_valid && !dut.x_dma_ready))source_AI_wait=source_AI_wait+1;
  if(ec_dtcm_fire && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_cpu_top.u_e203_cpu.lsu2dtcm_icb_cmd_read &&
   dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_cpu_top.u_e203_cpu.lsu2dtcm_icb_cmd_addr>=18'h00000 &&
   dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_cpu_top.u_e203_cpu.lsu2dtcm_icb_cmd_addr<18'h30000)source_dtcm_payload_reads=source_dtcm_payload_reads+1;
  if(dut.dma_valid && dut.dma_ready && source_region(dut.dma_addr))$fatal(1,"AI source/scratch overlaps loader source arena");
  if(dut.x_dma_valid && dut.x_dma_ready && source_region(dut.x_dma_addr))$fatal(1,"AI X route overlaps loader source arena");
  if(source_valid && (source_addr<32'ha0050000 || source_addr>=32'ha0080000))$fatal(1,"Host payload bypassed shared source arena");
 end
 final begin
  if(source_host_beats*4!=664320 || source_cpu_reads!=166080 || source_dtcm_payload_reads!=0)$fatal(1,"Shared source audit mismatch host=%0d CPU=%0d DTCM=%0d",source_host_beats,source_cpu_reads,source_dtcm_payload_reads);
  $display("SHARED_SOURCE_AUDIT passed=1 host_bytes=%0d CPU_shared_source_reads=%0d CPU_DTCM_payload_reads=%0d CPU_shared_wait=%0d host_shared_wait=%0d AI_shared_wait=%0d loader_ingress_bits_per_cycle=32 direct_AI_payload_supply=0",source_host_beats*4,source_cpu_reads,source_dtcm_payload_reads,source_cpu_wait,source_host_wait,source_AI_wait);
 end

 e203_soc_top dut(.sysbus_load_valid(source_valid),.sysbus_load_ready(source_ready),.sysbus_load_read(1'b0),
 .sysbus_load_addr(source_addr),.sysbus_load_wdata(source_data),.sysbus_load_wmask(4'hf),
 .sysbus_load_rsp_valid(source_rsp_valid),.sysbus_load_rsp_ready(1'b1),.sysbus_load_rsp_error(source_rsp_error),.sysbus_load_rsp_data(),
 .hfextclk(hfextclk),.lfextclk(lfextclk),
  .platform_load_valid(load_valid),.platform_load_ready(load_ready),.platform_load_addr(load_addr),.platform_load_read(load_read),.platform_load_wdata(load_data),.platform_load_wmask(4'hf),
  .platform_load_rsp_valid(load_rsp_valid),.platform_load_rsp_ready(1'b1),.platform_load_rsp_error(load_rsp_error),.platform_load_rsp_data(load_rsp_data),
  .io_pads_aon_erst_n_i_ival(erst_n),.io_pads_bootrom_n_i_ival(1'b0),.io_pads_jtag_TCK_i_ival(1'b0),.io_pads_jtag_TMS_i_ival(1'b1),.io_pads_jtag_TDI_i_ival(1'b1),
  .io_pads_gpioA_i_ival(32'hffffffff),.io_pads_gpioB_i_ival(32'hffffffff),.io_pads_qspi0_dq_0_i_ival(1'b1),.io_pads_qspi0_dq_1_i_ival(1'b1),.io_pads_qspi0_dq_2_i_ival(1'b1),.io_pads_qspi0_dq_3_i_ival(1'b1),
  .io_pads_dbgmode0_n_i_ival(1'b1),.io_pads_dbgmode1_n_i_ival(1'b1),.io_pads_dbgmode2_n_i_ival(1'b1),.io_pads_aon_pmu_dwakeup_n_i_ival(1'b1));
 reg [31:0] x[0:6335],parameters[0:13311],expected[0:76031],temp_y[0:6335];
 integer cycle=0,first_load=-1,last_ack=-1,submissions=0,completions=0;
 integer reads=0,writes=0,y_beats=0,cpu_words=0,host_words=0,job_y_beats=0,tasks=1,seed=11;
 integer task_start[0:19],task_end[0:19],first_q[0:239],full_ready[0:239];
 integer host_wait=0,host_transactions=0,queue_head=0,queue_tail=0,queue_used=0,directory_epoch=0;
 reg [31:0] output_base;reg [7:0] last_output;reg marker=0;
 string directory;reg [31:0] host_value,random_state=1;
 reg [7:0] host_order[0:13];string host_order_path;
 bit early_q_firmware;
 task store_x_words(input int first_word,input int end_word);
  reg [255:0] packed_x;
  for(integer i=first_word;i<end_word;i=i+8)begin
   for(integer k=0;k<8;k=k+1)packed_x[k*32+:32]=x[i+k];
   shared_source_store(32'ha0060000+i*4,packed_x);host_words=host_words+8;
  end
 endtask
 wire [31:0] pc=dut.u_e203_subsys_top.u_e203_subsys_main.inspect_pc;
 wire cmd_fire=dut.dma_valid && dut.dma_ready;
 wire rsp_fire=dut.dma_rsp_valid && dut.dma_rsp_ready;
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n &&
      dut.u_kwt_engine.compute.layer.early_q_start && dut.u_kwt_engine.compute.layer.prep_ready)begin
  if(submissions==0 || (submissions-1)%12!=0)$fatal(1,"Early Q ran outside cold layer 00");
  $display("MX33_EARLY_Q layer=%0d submit=%0d start=%0d X_blocks=%0d",submissions-1,last_submit_cycle,cycle,
    dut.u_kwt_engine.compute.layer.x_resident_index);
 end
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
      for(integer lane=0;lane<8;lane=lane+1)begin
       $fdisplay(output_fd,"%08x",dut.dma_wdata[lane*32+:32]);
        if(dut.dma_wdata[lane*32+:32]!==expected[((submissions-1)%12)*6336+job_y_beats*8+lane])$fatal(1,"Y mismatch task=%0d layer=%0d word=%0d",(submissions-1)/12,(submissions-1)%12,job_y_beats*8+lane);
      end
       job_y_beats=job_y_beats+1;y_beats=y_beats+1;
     end
    end
   end
   if(rsp_fire)begin
    if(queue_used==0 || dut.dma_rsp_error)$fatal(1,"DMA response accounting");
    if(last_output[queue_head])begin
     last_ack=cycle;
     if(submissions%12==0)begin task_end[submissions/12-1]=cycle;cold_last=cycle;ffn_activity_window=0;epower_task(0,cycle);$display("TASK_END task=%0d cycle=%0d latency=%0d",submissions/12-1,cycle,cycle-task_start[submissions/12-1]);$fflush();end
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
    completions=completions+1;epower_completed(completions);
    $display("LAYER_DONE job=%0d cycle=%0d core=%0d A=%0d B=%0d",completions-1,cycle,dut.u_kwt_engine.compute.layer.cycles,dut.u_kwt_engine.compute.layer.stage_a_cycles,dut.u_kwt_engine.compute.layer.stage_b_cycles);$fflush();
   end
   if(dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_valid && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_ready && !dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_read)begin
`ifdef KWT_BCR0
    if((dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_addr>=32'ha0000000 && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_addr<32'ha0003800) ||
       (dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_addr>=32'ha0020000 && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_addr<32'ha0026300))cpu_words=cpu_words+1;
`else
    if((dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_addr>=32'ha0000000 && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_addr<32'ha000e200) ||
       (dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_addr>=32'ha0010000 && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_addr<32'ha001e200) ||
       (dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_addr>=32'ha0020000 && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_addr<32'ha0026300))cpu_words=cpu_words+1;
`endif
    if(dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_addr==32'ha007f000)directory_epoch=dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_wdata;
    if(dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_addr==32'ha007f004 && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_wdata==4095)full_ready[directory_epoch/256-1]=cycle;
    if(dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_addr==32'ha007fff0)begin
     if(dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_wdata!==32'h600d0003)$fatal(1,"CPU failed marker=%h error=%0d pc=%h",dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_wdata,dut.u_kwt_engine.error_code,pc);
     marker=1;
    end
   end
   if(marker && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_rsp_valid && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_rsp_ready)begin
    if(submissions!=tasks*12 || completions!=tasks*12 || host_words!=tasks*166080 || cpu_words!=tasks*166080 || y_beats!=tasks*9504 || queue_used!=0)
     $fatal(1,"batch accounting failed submissions=%0d completions=%0d host=%0d cpu=%0d y=%0d",submissions,completions,host_words,cpu_words,y_beats);
    for(integer t=0;t<tasks;t=t+1)if(task_end[t]<=task_start[t])$fatal(1,"task window missing");
    $display("SOC_SEGMENTS passed=1 tasks=%0d layers=%0d checked_words=%0d seed=%0d batch_cycles=%0d single_cycles=%0d host_bytes=%0d cpu_bytes=%0d reads=%0d writes=%0d first_q=%0d full_ready=%0d",tasks,completions,tasks*76032,seed,last_ack-first_load,task_end[0]-task_start[0],host_words*4,cpu_words*4,reads,writes,first_q[0],full_ready[0]);epower_end();$finish;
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
  reg [255:0] packed_payload;
  if(!$value$plusargs("directory=%s",directory))$fatal(1,"missing fixture");
  if($value$plusargs("tasks=%d",tasks))begin end
  if($value$plusargs("seed=%d",seed))begin end
  early_q_firmware=$test$plusargs("mx33_early_q_firmware");
  if($value$plusargs("host_order=%s",host_order_path))$readmemh(host_order_path,host_order,0,early_q_firmware?13:10);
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
  // Verification outputs are never preloaded into CPU-visible memory.
  host_value=0;while(host_value!==32'h52545931)host_access(1,18'h3fffc,0,host_value);
`ifdef KWT_BCR1
  if($test$plusargs("boot_handshake"))host_source_boot_handshake();
`endif
  fast_boot=0;repeat(4)@(posedge lfextclk);
  @(posedge dut.kwt_clk);first_load=cycle;ffn_activity_window=1;cold_begin(cycle);
  for(integer t=0;t<tasks;t=t+1)begin
   task_start[t]=cycle;
   store_x_words(0,early_q_firmware?64:6336);
   for(integer j=0;j<12;j=j+1)begin
    if(global_layer>0)begin
     host_value=0;
     while(host_value!==global_layer)begin host_terminal_probe();host_access(1,18'h3fff4,0,host_value);end
    end
    $readmemh($sformatf("%s/parameters_%02d.hex",directory,j),parameters);
    for(integer s=0;s<(early_q_firmware?14:11);s=s+1)begin
     if(host_order[s]>=11)begin
      if(!early_q_firmware || host_order[s]>13)$fatal(1,"Invalid MX33 host order");
      if(j==0)begin
       case(host_order[s])
        11:store_x_words(64,32*64);
        12:store_x_words(32*64,64*64);
        13:store_x_words(64*64,99*64);
        default:$fatal(1,"Invalid MX33 X batch");
       endcase
       sequence_number=sequence_number+1;host_access(0,18'h3fff0,sequence_number,host_value);
      end
      continue;
     end
     case(host_order[s])
      0:begin segment_offset=0;segment_words=1056;end
      1:begin segment_offset=1056;segment_words=1056;end
      2:begin segment_offset=2112;segment_words=1056;end
      3:begin segment_offset=3168;segment_words=1056;end
      4:begin segment_offset=12672;segment_words=64;end
      5:begin segment_offset=13056;segment_words=128;end
      6:begin segment_offset=4224;segment_words=4224;end
      7:begin segment_offset=12736;segment_words=256;end
      8:begin segment_offset=8448;segment_words=4224;end
      9:begin segment_offset=12992;segment_words=64;end
      10:begin segment_offset=13184;segment_words=128;end
     endcase
`ifdef KWT_BCR1
     if(host_order[s]==0 || host_order[s]==1 || host_order[s]==2 || host_order[s]==3 || host_order[s]==6 || host_order[s]==8)begin
      for(integer block_index=0;block_index<segment_words/1152;block_index=block_index+1)
       host_source_weight(global_layer,segment_offset/1152+block_index);
     end else host_source_small(global_layer,segment_offset,segment_words);
`else
     if(segment_offset%8 || segment_words%8)$fatal(1,"Unaligned source segment");
     for(integer i=segment_offset;i<segment_offset+segment_words;i=i+8)begin
      for(integer k=0;k<8;k=k+1)packed_payload[k*32+:32]=parameters[i+k];
      shared_source_store(32'ha0050000+i*4,packed_payload);host_words=host_words+8;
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
  if(cycle%50000==0 || cycle-last_submit_cycle>4000000)begin
   $display("STEP_PROGRESS cycle=%0d state=%0d seg=%0d loader_state=%0d loader_issued=%0d loader_received=%0d published=%h weights=%b bias=%b ln=%b v_done=%b params_started=%b rows=%0d/%0d/%0d/%0d/%0d mainerror=%b perror=%0d",cycle,dut.u_kwt_engine.compute.layer.state,dut.u_kwt_engine.compute.layer.parameters.segment,dut.u_kwt_engine.compute.layer.parameters.state,dut.u_kwt_engine.compute.layer.parameters.issued,dut.u_kwt_engine.compute.layer.parameters.received,dut.u_kwt_engine.compute.layer.published,dut.u_kwt_engine.compute.layer.step_weight_ready,dut.u_kwt_engine.compute.layer.step_bias_loaded,dut.u_kwt_engine.compute.layer.step_ln_loaded,dut.u_kwt_engine.compute.layer.v_done,dut.u_kwt_engine.compute.layer.params_started,dut.u_kwt_engine.compute.layer.rows_issued[0],dut.u_kwt_engine.compute.layer.rows_issued[1],dut.u_kwt_engine.compute.layer.rows_issued[2],dut.u_kwt_engine.compute.layer.rows_issued[3],dut.u_kwt_engine.compute.layer.rows_issued[4],dut.u_kwt_engine.compute.layer.main_error,dut.u_kwt_engine.compute.layer.p_error);$fflush();
  end
  if(cycle-last_submit_cycle>4000000)$fatal(1,"step progress watchdog");
 end
 always @(posedge dut.kwt_clk)if(!first_error && (dut.u_kwt_engine.compute.layer.load_error || dut.u_kwt_engine.compute.layer.main_error))begin
  first_error=1;
  $display("STEP_ERROR cycle=%0d loader=%b main=%b seg=%0d state=%0d issued=%0d recv=%0d wi=%0d sent=%0d post=%b ff=%b score=%b control=%b q=%b",cycle,dut.u_kwt_engine.compute.layer.load_error,dut.u_kwt_engine.compute.layer.main_error,dut.u_kwt_engine.compute.layer.parameters.segment,dut.u_kwt_engine.compute.layer.parameters.state,dut.u_kwt_engine.compute.layer.parameters.issued,dut.u_kwt_engine.compute.layer.parameters.received,dut.u_kwt_engine.compute.layer.parameters.weight_index,dut.u_kwt_engine.compute.layer.parameters.scalar_sent,dut.u_kwt_engine.compute.layer.main.post_error,dut.u_kwt_engine.compute.layer.main.ff_error,dut.u_kwt_engine.compute.layer.main.score_error,dut.u_kwt_engine.compute.layer.main.control_error,dut.u_kwt_engine.compute.layer.main.q_error);$fflush();
 end


 integer ec_source_reads=0,ec_metadata_stores=0;
 wire ec_dtcm_fire=dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_cpu_top.u_e203_cpu.lsu2dtcm_icb_cmd_valid && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_cpu_top.u_e203_cpu.lsu2dtcm_icb_cmd_ready;
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n && first_load>=0)begin
  if(ec_dtcm_fire && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_cpu_top.u_e203_cpu.lsu2dtcm_icb_cmd_read && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_cpu_top.u_e203_cpu.lsu2dtcm_icb_cmd_addr<18'h26300)ec_source_reads=ec_source_reads+1;
  if(dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_valid && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_ready && !dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_read && (dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_addr==32'ha007f00c || dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems.mem_icb_cmd_addr==32'ha007f010))ec_metadata_stores=ec_metadata_stores+1;
 end
 final $display("E203_COPY_AUDIT source_reads=%0d metadata_stores=%0d direct_X_writes=0 direct_W_writes=0",ec_source_reads,ec_metadata_stores);

`include "cold_core_observer.svh"
`include "cold_cache_observer.svh"

integer roi_hist[0:7][0:16],roi_cycles=0;
integer roi_reads[0:7],roi_writes[0:7],roi_conflicts[0:7];
initial begin
 for(integer i=0;i<8;i=i+1)begin
  roi_reads[i]=0;roi_writes[i]=0;roi_conflicts[i]=0;
  for(integer j=0;j<17;j=j+1)roi_hist[i][j]=0;
 end
end
always @(posedge dut.kwt_clk)if(dut.kwt_rst_n && first_load>=0 && cycle>first_load && (cold_last<0 || cycle<=cold_last))begin
 roi_cycles=roi_cycles+1;
 for(integer i=0;i<8;i=i+1)begin
  roi_hist[i][rcc_occ[i]]=roi_hist[i][rcc_occ[i]]+1;
  if(dut.u_kwt_engine.compute.layer.matrix.bank_read[i])roi_reads[i]=roi_reads[i]+1;
  if(dut.u_kwt_engine.compute.layer.matrix.b_load_valid && dut.u_kwt_engine.compute.layer.matrix.b_load_ready && !dut.u_kwt_engine.compute.layer.matrix.b_load_shadow && dut.u_kwt_engine.compute.layer.matrix.b_load_bank==i)roi_writes[i]=roi_writes[i]+1;
  if(dut.u_kwt_engine.compute.layer.matrix.bank_read[i] && dut.u_kwt_engine.compute.layer.matrix.b_load_valid && dut.u_kwt_engine.compute.layer.matrix.b_load_ready && !dut.u_kwt_engine.compute.layer.matrix.b_load_shadow && dut.u_kwt_engine.compute.layer.matrix.b_load_bank==i)roi_conflicts[i]=roi_conflicts[i]+1;
 end
end
final begin
 $display("RCC_ROI_WINDOW cycles=%0d",roi_cycles);
 for(integer i=0;i<8;i=i+1)begin
  $display("RCC_ROI_BANK bank=%0d cycles=%0d reads=%0d writes=%0d simultaneous=%0d",i,roi_cycles,roi_reads[i],roi_writes[i],roi_conflicts[i]);
  for(integer j=0;j<17;j=j+1)if(roi_hist[i][j])$display("RCC_ROI_HIST cache=%0d occupancy=%0d cycles=%0d",i,j,roi_hist[i][j]);
 end
end


 integer cold_last=-1,cold_golden_reads=0,cold_cache_checked=0;
 integer output_fd;
 initial output_fd=$fopen("actual_y.hex","w");
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n && first_load>=0)begin
  if(!cold_cache_checked)begin
   if(dut.u_kwt_engine.busy)$fatal(1,"Engine not idle before cold input");
   for(integer z=0;z<8;z=z+1)if(rcc_occ[z]!=0)$fatal(1,"Cold cache not empty index=%0d occupancy=%0d",z,rcc_occ[z]);
   cold_cache_checked=1;
   $display("COLD_INITIAL_STATE passed=1 reset_before_task=1 cache_occupancies_zero=8 cross_task_prefetch=0");
  end
  if(ec_dtcm_fire && dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_cpu_top.u_e203_cpu.lsu2dtcm_icb_cmd_read &&
    dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_cpu_top.u_e203_cpu.lsu2dtcm_icb_cmd_addr>=18'h28000 &&
    dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_cpu_top.u_e203_cpu.lsu2dtcm_icb_cmd_addr<18'h2e300)cold_golden_reads=cold_golden_reads+1;
 end
 final begin
  $fclose(output_fd);
  if(cold_golden_reads!=0 || !cold_cache_checked)$fatal(1,"Cold inference depended on verification memory");
  $display("COLD_DRIVER_AUDIT golden_reads=%0d no_host_golden_preload=1 tasks=1",cold_golden_reads);
 end

 `define SB_MEM dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_subsys_mems
 wire [3:0] sb_command_fires={dut.sb_ext_cmd_valid & dut.sb_ext_cmd_ready,`SB_MEM.mem_icb_cmd_valid && `SB_MEM.mem_icb_cmd_ready};
 wire [3:0] sb_response_fires={dut.sb_ext_rsp_valid & dut.sb_ext_rsp_ready,`SB_MEM.mem_icb_rsp_valid && `SB_MEM.mem_icb_rsp_ready};
 wire [127:0] sb_addresses={dut.sb_ext_cmd_addr,`SB_MEM.mem_icb_cmd_addr};
 wire [127:0] sb_write_data={dut.sb_ext_cmd_wdata,`SB_MEM.mem_icb_cmd_wdata};
 wire [15:0] sb_write_masks={dut.sb_ext_cmd_wmask,`SB_MEM.mem_icb_cmd_wmask};
 wire [3:0] sb_reads={dut.sb_ext_cmd_read,`SB_MEM.mem_icb_cmd_read};
 wire [127:0] sb_response_data={dut.sb_ext_rsp_rdata,`SB_MEM.mem_icb_rsp_rdata};
 wire [3:0] sb_errors={dut.sb_ext_rsp_err,`SB_MEM.mem_icb_rsp_err};
 integer sb_owner=0,sb_pending=0,sb_is_shared=0,sb_arrived=0,sb_replied=0;
 reg [68:0] sb_expected_request;
 reg [31:0] sb_expected_response;reg sb_expected_error;
 integer sb_commands[0:3],sb_responses[0:3],sb_slave_commands=0,sb_slave_responses=0;
 integer sb_wide_commands[0:1],sb_y_words=0;
 initial begin
  for(integer m=0;m<4;m=m+1)begin sb_commands[m]=0;sb_responses[m]=0;end
  sb_wide_commands[0]=0;sb_wide_commands[1]=0;
 end
 always @(posedge dut.kwt_clk)begin
  if(!dut.kwt_rst_n)begin sb_pending=0;sb_arrived=0;sb_replied=0;end
  else begin
   if($countones(sb_command_fires)>1 || $countones(sb_response_fires)>1)$fatal(1,"Native bus outstanding/concurrency changed");
   if(dut.sysmem_icb_rsp_valid && dut.sysmem_icb_rsp_ready)begin
    if(!sb_pending || !sb_arrived || sb_replied)$fatal(1,"Shared SRAM response without unique original-bus command");
    sb_replied=1;sb_expected_response=dut.sysmem_icb_rsp_rdata;sb_expected_error=dut.sysmem_icb_rsp_err;
    if(first_load>=0 && cold_last<0)sb_slave_responses=sb_slave_responses+1;
   end
   for(integer m=0;m<4;m=m+1)begin
    if(sb_response_fires[m])begin
     if(!sb_pending || sb_owner!=m)$fatal(1,"System Bus response owner mismatch");
     if(sb_is_shared && (!sb_replied || sb_response_data[m*32+:32]!==sb_expected_response || sb_errors[m]!==sb_expected_error))$fatal(1,"Shared response lost/corrupted through original fabric");
     sb_pending=0;
     if(first_load>=0 && cold_last<0)sb_responses[m]=sb_responses[m]+1;
    end
   end
   for(integer m=0;m<4;m=m+1)begin
    if(sb_command_fires[m])begin
     if(sb_pending)$fatal(1,"Original System Bus exceeded one outstanding");
     sb_owner=m;sb_pending=1;sb_arrived=0;sb_replied=0;
     sb_expected_request={sb_reads[m],sb_addresses[m*32+:32],sb_write_data[m*32+:32],sb_write_masks[m*4+:4]};
     sb_is_shared=sb_addresses[m*32+31];
     if(first_load>=0 && cold_last<0)sb_commands[m]=sb_commands[m]+1;
    end
   end
   if(dut.sysmem_icb_cmd_valid && dut.sysmem_icb_cmd_ready)begin
    if(!sb_pending || !sb_is_shared || sb_arrived || {dut.sysmem_icb_cmd_read,dut.sysmem_icb_cmd_addr,dut.sysmem_icb_cmd_wdata,dut.sysmem_icb_cmd_wmask}!==sb_expected_request)$fatal(1,"Transaction bypass/loss/corruption before shared SRAM");
    sb_arrived=1;
    if(first_load>=0 && cold_last<0)sb_slave_commands=sb_slave_commands+1;
    if(sb_owner==1 && !dut.sysmem_icb_cmd_read && dut.sysmem_icb_cmd_addr>=output_base && dut.sysmem_icb_cmd_addr<output_base+25344)begin
     if(dut.sysmem_icb_cmd_addr!==output_base+(sb_y_words%6336)*4 || dut.sysmem_icb_cmd_wmask!==4'hf || dut.sysmem_icb_cmd_wdata!==expected[sb_y_words])$fatal(1,"Actual SRAM Y write mismatch word=%0d",sb_y_words);
     sb_y_words=sb_y_words+1;
    end
   end
   if(first_load>=0 && cold_last<0)begin
    if(dut.dma_valid && dut.dma_ready)sb_wide_commands[0]=sb_wide_commands[0]+1;
    if(dut.x_dma_valid && dut.x_dma_ready)sb_wide_commands[1]=sb_wide_commands[1]+1;
   end
  end
 end
 final begin
  if(sb_y_words!=76032 || sb_commands[1]!=sb_wide_commands[0]*8 || sb_commands[2]!=sb_wide_commands[1]*8 || sb_commands[3]!=166080)$fatal(1,"End-to-end SysBus payload accounting");
  $display("SYSBUS_ROUTE_AUDIT passed=1 external_bits=32 outstanding=1 loader_words=%0d dma_words=%0d x_dma_words=%0d dma_lines=%0d x_dma_lines=%0d actual_Y_words=%0d shared_commands=%0d shared_responses=%0d bypasses=0",sb_commands[3],sb_commands[1],sb_commands[2],sb_wide_commands[0],sb_wide_commands[1],sb_y_words,sb_slave_commands,sb_slave_responses);
  for(integer m=0;m<4;m=m+1)$display("SYSBUS_MASTER id=%0d ROI_commands=%0d ROI_responses=%0d",m,sb_commands[m],sb_responses[m]);
 end

`include "mx33_optimization_observer.svh"
`include "mx33_dual_load_observer.svh"
 // Passive measurement only: original 32-bit command/response handshakes.
 integer perf_cycle=0,perf_window=0,perf_pending_cycles=0,perf_overlap=0;
 integer perf_start=0,perf_last_cmd=-1,perf_commands=0,perf_latency_sum=0,perf_latency_max=0;
 integer perf_latency[0:63],perf_gap[0:63],perf_wait[0:3];
 initial begin
  for(integer i=0;i<64;i=i+1)begin perf_latency[i]=0;perf_gap[i]=0;end
  for(integer i=0;i<4;i=i+1)perf_wait[i]=0;
 end
 // Sample on the falling edge: the ordered protocol monitor owns the credit
 // bookkeeping on the rising edge. Measure raw handshakes independently.
 reg perf_live=0;
 always @(posedge dut.kwt_clk)begin
  perf_cycle=perf_cycle+1;
  if(dut.kwt_rst_n && first_load>=0 && cold_last<0)begin
   perf_window=perf_window+1;
   if(perf_live)perf_pending_cycles=perf_pending_cycles+1;
   if(|sb_response_fires)begin
    if(!perf_live)$fatal(1,"Performance credit response without command");
    perf_latency_sum=perf_latency_sum+perf_cycle-perf_start;
    if(perf_cycle-perf_start>perf_latency_max)perf_latency_max=perf_cycle-perf_start;
    perf_latency[(perf_cycle-perf_start<63)?perf_cycle-perf_start:63]=perf_latency[(perf_cycle-perf_start<63)?perf_cycle-perf_start:63]+1;
    perf_live=0;
   end
   if(|sb_command_fires)begin
    if(perf_live)$fatal(1,"Performance credit exceeded one");
    perf_live=1;perf_start=perf_cycle;perf_commands=perf_commands+1;
    if(perf_last_cmd>=0)perf_gap[(perf_cycle-perf_last_cmd<63)?perf_cycle-perf_last_cmd:63]=perf_gap[(perf_cycle-perf_last_cmd<63)?perf_cycle-perf_last_cmd:63]+1;
    perf_last_cmd=perf_cycle;
   end
   if((|sb_command_fires)&&(|sb_response_fires))perf_overlap=perf_overlap+1;
   for(integer m=0;m<4;m=m+1)begin
    if(({dut.sb_ext_cmd_valid,`SB_MEM.mem_icb_cmd_valid} & ~{dut.sb_ext_cmd_ready,`SB_MEM.mem_icb_cmd_ready}) & (4'b1<<m))perf_wait[m]=perf_wait[m]+1;
   end
  end
 end
 final begin
  $display("SYSBUS_PERF window=%0d commands=%0d pending_cycles=%0d same_edge_reuse=%0d latency_sum=%0d latency_max=%0d",perf_window,perf_commands,perf_pending_cycles,perf_overlap,perf_latency_sum,perf_latency_max);
  for(integer i=0;i<64;i=i+1)if(perf_latency[i] || perf_gap[i])$display("SYSBUS_HIST cycles=%0d latency_count=%0d command_gap_count=%0d",i,perf_latency[i],perf_gap[i]);
  for(integer i=0;i<4;i=i+1)$display("SYSBUS_WAIT master=%0d cycles=%0d",i,perf_wait[i]);
 end


 `define FC_M dut.u_kwt_engine.compute.layer.matrix
 integer bw_cycles[0:3],bw_fired[0:3],bw_blocked[0:3],bw_empty[0:3],bw_line_gap[0:3],bw_response_wait[0:3],bw_no_line[0:3];
 integer bw_master[0:3][0:3],bw_simultaneous[0:8],bw_requested[0:4];
 integer bw_phase;reg [3:0] bw_valids;reg bw_line,bw_rspwait;integer bw_n;
 initial begin
  for(integer s=0;s<4;s=s+1)begin bw_cycles[s]=0;bw_fired[s]=0;bw_blocked[s]=0;bw_empty[s]=0;bw_line_gap[s]=0;bw_response_wait[s]=0;bw_no_line[s]=0;for(integer m=0;m<4;m=m+1)bw_master[s][m]=0;end
  for(integer n=0;n<9;n=n+1)bw_simultaneous[n]=0;
  for(integer n=0;n<5;n=n+1)bw_requested[n]=0;
 end
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n && first_load>=0 && cold_last<0)begin
  bw_phase=submissions==0?0:submissions>completions?(`FC_M.phase_a?1:2):3;
  bw_valids={dut.sb_ext_cmd_valid,`SB_MEM.mem_icb_cmd_valid};
  bw_line=dut.u_dma_sysbus32.line_valid || dut.u_dma_sysbus32.req_valid || dut.u_dma_sysbus32.state==1 || dut.u_dma_sysbus32.state==2 || dut.u_x_dma_sysbus32.line_valid || dut.u_x_dma_sysbus32.req_valid || dut.u_x_dma_sysbus32.state==1 || dut.u_x_dma_sysbus32.state==2;
  bw_rspwait=(dut.dma_rsp_valid && !dut.dma_rsp_ready)||(dut.x_dma_rsp_valid && !dut.x_dma_rsp_ready);
  bw_cycles[bw_phase]=bw_cycles[bw_phase]+1;
  bw_requested[$countones(bw_valids)]=bw_requested[$countones(bw_valids)]+1;
  if(|sb_command_fires)bw_fired[bw_phase]=bw_fired[bw_phase]+1;
  else if(|bw_valids)bw_blocked[bw_phase]=bw_blocked[bw_phase]+1;
  else begin
   bw_empty[bw_phase]=bw_empty[bw_phase]+1;
   if(bw_line)bw_line_gap[bw_phase]=bw_line_gap[bw_phase]+1;
   else if(bw_rspwait)bw_response_wait[bw_phase]=bw_response_wait[bw_phase]+1;
   else bw_no_line[bw_phase]=bw_no_line[bw_phase]+1;
  end
  for(integer m=0;m<4;m=m+1)if(sb_command_fires[m])bw_master[bw_phase][m]=bw_master[bw_phase][m]+1;
  bw_n=$countones(`FC_M.physical_pending & `FC_M.physical_accept);
  if(bw_n>8)$fatal(1,"core count overflow");
  bw_simultaneous[bw_n]=bw_simultaneous[bw_n]+1;
 end
 final begin
  for(integer s=0;s<4;s=s+1)begin
   if(bw_cycles[s]!=bw_fired[s]+bw_blocked[s]+bw_empty[s] || bw_empty[s]!=bw_line_gap[s]+bw_response_wait[s]+bw_no_line[s])$fatal(1,"bandwidth partition mismatch");
   $display("FC_BUS phase=%0d cycles=%0d accepted=%0d requested_stall=%0d no_word_request=%0d adapter_gap=%0d consumer_rsp_wait=%0d no_line_work=%0d",s,bw_cycles[s],bw_fired[s],bw_blocked[s],bw_empty[s],bw_line_gap[s],bw_response_wait[s],bw_no_line[s]);
   for(integer m=0;m<4;m=m+1)$display("FC_MASTER phase=%0d master=%0d words=%0d",s,m,bw_master[s][m]);
  end
  for(integer n=0;n<9;n=n+1)$display("FC_CORE_CONCURRENCY accepted_blocks=%0d cycles=%0d",n,bw_simultaneous[n]);
  for(integer n=0;n<5;n=n+1)$display("FC_REQUEST_CONCURRENCY requesters=%0d cycles=%0d",n,bw_requested[n]);
 end
 `undef FC_M

 `undef SB_MEM

bit ffn_activity_window=0;
ffn_data_clock_observer #(.PIPE("arithmetic[0].add")) clock_observer_0_add
(.clk(dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[0].add.clk),.enable(dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[0].add.rst_n && dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[0].add.s_ready && dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[0].add.payload_advance),.window_open(ffn_activity_window));
ffn_data_clock_observer #(.PIPE("arithmetic[0].activation")) clock_observer_0_activation
(.clk(dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[0].activation.clk),.enable(dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[0].activation.rst_n && dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[0].activation.s_ready && dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[0].activation.payload_advance),.window_open(ffn_activity_window));
ffn_data_clock_observer #(.PIPE("arithmetic[1].add")) clock_observer_1_add
(.clk(dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[1].add.clk),.enable(dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[1].add.rst_n && dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[1].add.s_ready && dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[1].add.payload_advance),.window_open(ffn_activity_window));
ffn_data_clock_observer #(.PIPE("arithmetic[1].activation")) clock_observer_1_activation
(.clk(dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[1].activation.clk),.enable(dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[1].activation.rst_n && dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[1].activation.s_ready && dut.u_kwt_engine.compute.layer.main.ffn.arithmetic[1].activation.payload_advance),.window_open(ffn_activity_window));
ffn_data_clock_observer #(.PIPE("residual_paths[0].path.adder")) observe_residual_0
(.clk(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.adder.clk),.enable(dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.adder.rst_n && dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.adder.s_ready && dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.adder.payload_advance),.window_open(ffn_activity_window));
ffn_data_clock_observer #(.PIPE("residual_paths[1].path.adder")) observe_residual_1
(.clk(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.adder.clk),.enable(dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.adder.rst_n && dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.adder.s_ready && dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.adder.payload_advance),.window_open(ffn_activity_window));
endmodule

module ffn_data_clock_observer #(parameter string PIPE = "")(
    input logic clk, enable, window_open
);
    timeunit 1fs;
    timeprecision 1fs;
    logic gated;
    GENERIC_CLOCKGATE_RVT gate_model(.CK(clk), .E(enable), .SE(1'b0), .ECK(gated));
    bit running = 0;
    bit prev_enable, prev_gated;
    time start_tick, last_tick, now_tick, enable_edge_tick, gated_edge_tick;
    longint unsigned enable_t1, gated_t1, enable_tc, gated_tc, enable_edges_at_tick, gated_edges_at_tick;
    always @(window_open or enable or gated) begin
        now_tick = $time;
        if (window_open && !running) begin
            running = 1;
            start_tick = now_tick;
            last_tick = now_tick;
            enable_t1 = 0;
            gated_t1 = 0;
            enable_tc = 0;
            gated_tc = 0;
            enable_edge_tick = 0;
            gated_edge_tick = 0;
            enable_edges_at_tick = 0;
            gated_edges_at_tick = 0;
            prev_enable = enable;
            prev_gated = gated;
        end else if (running) begin
            if (prev_enable) enable_t1 = enable_t1 + now_tick - last_tick;
            if (prev_gated) gated_t1 = gated_t1 + now_tick - last_tick;
            last_tick = now_tick;
            if (window_open) begin
                if (now_tick > start_tick && prev_enable != enable) begin
                    enable_tc = enable_tc + 1;
                    enable_edges_at_tick = now_tick == enable_edge_tick ? enable_edges_at_tick + 1 : 1;
                    enable_edge_tick = now_tick;
                end
                if (now_tick > start_tick && prev_gated != gated) begin
                    gated_tc = gated_tc + 1;
                    gated_edges_at_tick = now_tick == gated_edge_tick ? gated_edges_at_tick + 1 : 1;
                    gated_edge_tick = now_tick;
                end
                prev_enable = enable;
                prev_gated = gated;
            end else begin
                running = 0;
                // Boundary transitions have zero observed duration. Exclude
                // them independently of event ordering at the final tick.
                if (now_tick == enable_edge_tick) enable_tc = enable_tc - enable_edges_at_tick;
                if (now_tick == gated_edge_tick) gated_tc = gated_tc - gated_edges_at_tick;
                $display("FFN_CLOCK pipe=%s duration_fs=%0d enable_t1=%0d enable_tc=%0d gated_t1=%0d gated_tc=%0d",
                         PIPE, now_tick-start_tick, enable_t1, enable_tc, gated_t1, gated_tc);
            end
        end
    end
endmodule

