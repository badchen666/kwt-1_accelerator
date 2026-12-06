// BCR1 source-slot ledger observes only accepted external/LSU transactions.
`define R5_SOURCE_CPU dut.u_e203_subsys_top.u_e203_subsys_main.u_e203_cpu_top.u_e203_cpu
reg [31:0] src_desc[0:1][0:7],src_ack[0:1][0:7],src_words[0:1][0:1151];
reg [1151:0] src_live[0:1];
integer src_fill[0:1],src_reads[0:1],src_responses[0:1],src_job[0:1],src_block[0:1];
integer src_first[0:1],src_host_ack[0:1],src_read_first[0:1],src_read_last[0:1];
integer src_last_generation[0:1],src_blocks=0,src_peak=0;
integer src_host_pending=-1,src_host_word=0,src_cpu_pending=-1,src_cpu_slot=0,src_cpu_word=0;
reg [31:0] src_pending_data;
longint unsigned src_byte_cycles=0;
integer src_combined_peak=0;longint unsigned src_combined_byte_cycles=0;
initial begin
 for(integer s=0;s<2;s=s+1)begin
  src_live[s]=0;src_fill[s]=0;src_reads[s]=0;src_responses[s]=0;
  src_job[s]=-1;src_block[s]=-1;src_last_generation[s]=0;
  src_first[s]=-1;src_host_ack[s]=-1;src_read_first[s]=-1;src_read_last[s]=-1;
  for(integer w=0;w<8;w=w+1)begin src_desc[s][w]=0;src_ack[s][w]=0;end
 end
end
task update_bcr_source;
 integer s,w,j,b,live_bytes;reg [17:0] a;
 if(first_load>=0)begin
  if(load_rsp_valid && src_host_pending>=0)begin
   s=src_host_pending;
   if(src_live[s][src_host_word])$fatal(1,"BCR1 source host response overwrote live word");
   src_live[s][src_host_word]=1;src_host_ack[s]=cycle;src_host_pending=-1;
  end
  if(`R5_SOURCE_CPU.lsu2dtcm_icb_rsp_valid && `R5_SOURCE_CPU.lsu2dtcm_icb_rsp_ready && src_cpu_pending>=0)begin
   s=src_cpu_slot;
   if(`R5_SOURCE_CPU.lsu2dtcm_icb_rsp_err)$fatal(1,"BCR1 LSU source response error");
   if(src_cpu_pending==0)begin
    if(`R5_SOURCE_CPU.lsu2dtcm_icb_rsp_rdata!==src_words[s][src_cpu_word])$fatal(1,"BCR1 source word corrupted");
    src_responses[s]=src_responses[s]+1;src_read_last[s]=cycle;
   end else begin
    j=src_job[s];b=src_block[s];
    if(src_ack[s][0]!=src_desc[s][0] || src_ack[s][1]!=src_desc[s][1] || src_ack[s][2]!=src_desc[s][2] ||
       src_ack[s][7]!=src_desc[s][1] || src_ack[s][3]!=4608 || src_ack[s][4]!=128 ||
       src_ack[s][5]!=32'h42435230 || src_ack[s][6]!=0)$fatal(1,"BCR1 source ACK tuple/shape mismatch");
    if(src_reads[s]!=1152 || src_responses[s]!=1152 || $countones(src_live[s])!=1152 ||
       bcr_commit[j][b]<0 || bcr_commit[j][b]>cycle || bcr_cpu_end[j][b]<src_read_last[s])
     $fatal(1,"BCR1 source credit before complete source reads and acknowledged shared publication");
    $display("BCR_SOURCE_BLOCK job=%0d block=%0d slot=%0d generation=%0d bytes=4608 host_first=%0d host_ack=%0d cpu_read_first=%0d cpu_read_ack=%0d target_copy_ack=%0d target_commit_ack=%0d source_ack=%0d",j,b,s,src_desc[s][1],src_first[s],src_host_ack[s],src_read_first[s],src_read_last[s],bcr_cpu_end[j][b],bcr_commit[j][b],cycle);
    src_last_generation[s]=int'(src_desc[s][1]);src_live[s]=0;src_fill[s]=0;src_reads[s]=0;src_responses[s]=0;src_blocks=src_blocks+1;
   end
   src_cpu_pending=-1;
  end
  if(load_valid && load_ready && !load_read)begin
   a=load_addr;
   if(a>=18'h4000 && a<18'h20000)$fatal(1,"BCR1 host used hidden whole-layer DTCM image");
   if(a>=18'h3840 && a<18'h3880)$fatal(1,"BCR1 host forged CPU-owned source ACK");
   if(a<18'h2400)begin
    s=int'(a)/4608;w=(int'(a)%4608)/4;
    if(w!=src_fill[s] || src_fill[s]>=1152 || src_live[s][w])$fatal(1,"BCR1 source fill geometry/live overwrite");
    if(w==0)begin
     if(src_live[s]!=0 || (src_desc[s][1]!=0 && src_last_generation[s]!=int'(src_desc[s][1])))$fatal(1,"BCR1 source reused without matching credit");
     src_job[s]=source_host_current_job;src_block[s]=source_host_current_block;src_first[s]=cycle;
    end
    src_words[s][w]=load_data;src_fill[s]=src_fill[s]+1;src_host_pending=s;src_host_word=w;
   end
   if(a>=18'h3800 && a<18'h3840)begin
    s=int'(a[5]);w=int'(a[4:2]);src_desc[s][w]=load_data;
    if(w==7 && load_data!=0)begin
     if(src_fill[s]!=1152 || $countones(src_live[s])!=1152 || src_desc[s][1]!=load_data ||
        src_desc[s][1]!=(src_last_generation[s]==-1?32'd1:32'(src_last_generation[s]+1)) || src_desc[s][0]!=32'((src_job[s]+1)*256) ||
        src_desc[s][2][7:0]!=src_block[s] || src_desc[s][2][15:8]!=s || src_desc[s][3]!=4608 ||
        src_desc[s][4]!=128 || src_desc[s][5]!=32'h42435230 || src_desc[s][6]!=0)
      $fatal(1,"BCR1 source descriptor did not follow complete host fill");
    end
   end
  end
  if(`R5_SOURCE_CPU.lsu2dtcm_icb_cmd_valid && `R5_SOURCE_CPU.lsu2dtcm_icb_cmd_ready)begin
   a=`R5_SOURCE_CPU.lsu2dtcm_icb_cmd_addr;
   if(src_cpu_pending>=0)$fatal(1,"BCR1 source LSU observer lost ordered response context");
   if(a>=18'h4000 && a<18'h20000)$fatal(1,"BCR1 CPU accessed hidden whole-layer DTCM image");
   if(`R5_SOURCE_CPU.lsu2dtcm_icb_cmd_read && a<18'h2400)begin
    s=int'(a)/4608;w=(int'(a)%4608)/4;
    if(!src_live[s][w] || w!=src_reads[s] || src_desc[s][7]!=src_desc[s][1] || src_desc[s][1]==0)
     $fatal(1,"BCR1 source read before committed fill or repeated read");
    if(src_reads[s]==0)src_read_first[s]=cycle;
    src_reads[s]=src_reads[s]+1;src_cpu_pending=0;src_cpu_slot=s;src_cpu_word=w;
   end
   if(!`R5_SOURCE_CPU.lsu2dtcm_icb_cmd_read && a>=18'h3840 && a<18'h3880)begin
    s=int'(a[5]);w=int'(a[4:2]);src_ack[s][w]=`R5_SOURCE_CPU.lsu2dtcm_icb_cmd_wdata;
    if(w==7 && src_ack[s][w]!=0)begin src_cpu_pending=1;src_cpu_slot=s;end
   end
  end
  live_bytes=($countones(src_live[0])+$countones(src_live[1]))*4;
  if(live_bytes>9216)$fatal(1,"BCR1 source capacity conservation");
  if(live_bytes>src_peak)src_peak=live_bytes;src_byte_cycles=src_byte_cycles+live_bytes;
  live_bytes=live_bytes+($countones(bcr_source_live[0])+$countones(bcr_source_live[1]))*4;
  if(live_bytes>18432)$fatal(1,"BCR source plus target weight capacity conservation");
  if(live_bytes>src_combined_peak)src_combined_peak=live_bytes;
  src_combined_byte_cycles=src_combined_byte_cycles+live_bytes;
  if(marker && dut.sysmem_icb_rsp_valid && dut.sysmem_icb_rsp_ready)begin
   if(src_live[0]!=0 || src_live[1]!=0 || src_blocks!=tasks*144)$fatal(1,"BCR1 source slots not fully acknowledged");
   $display("BCR_DTCM_WEIGHT blocks=%0d peak_bytes=%0d byte_cycles=%0d final_live_bytes=0",src_blocks,src_peak,src_byte_cycles);
   $display("BCR_WEIGHT_TRANSPORT peak_bytes=%0d byte_cycles=%0d logical_capacity=18432 excludes_small_parameters=1",src_combined_peak,src_combined_byte_cycles);
  end
 end
endtask
`undef R5_SOURCE_CPU
