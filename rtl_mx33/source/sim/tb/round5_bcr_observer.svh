// Fixed-platform BCR0 observer. All addresses below are physical transport
// roles, while epoch/block identities come from committed descriptors.
reg [31:0] bcr_desc[0:1][0:7];reg [1151:0] bcr_source_live[0:1];
integer bcr_fill_words[0:1],bcr_cpu_first[0:1],bcr_cpu_ack[0:1];
integer bcr_reads[0:1],bcr_responses[0:1];
integer bcr_hcursor=0,bcr_hjob=-1,bcr_hblock=-1;
integer bcr_host_first[0:239][0:11],bcr_host_ack[0:239][0:11],bcr_host_words[0:239][0:11];
integer bcr_cpu_start[0:239][0:11],bcr_cpu_end[0:239][0:11],bcr_commit[0:239][0:11];
integer bcr_commit_accepted[0:239][0:11];reg bcr_block_logged[0:239][0:11],bcr_layer_finished[0:239];
integer bcr_dma_start[0:239][0:11],bcr_dma_end[0:239][0:11],bcr_ack_cmd[0:239][0:11],bcr_ack_rsp[0:239][0:11];
integer bcr_slot_of[0:239][0:11],bcr_generation_of[0:239][0:11];
integer bcr_pending_write=-1,bcr_pending_slot=0,bcr_pending_word=0,bcr_pending_job=0,bcr_pending_block=0;
integer bcr_qkind[0:7],bcr_qslot[0:7],bcr_qjob[0:7],bcr_qblock[0:7],bcr_qgeneration[0:7];
integer bcr_last_ack_generation[0:1],bcr_last_ack_epoch[0:1],bcr_last_ack_identity[0:1];
longint unsigned bcr_pc_cycles[0:239][0:4],bcr_source_byte_cycles=0;
`ifdef KWT_BCR2_S
localparam BCR_PLATFORM_SHARED_BYTES=409600;
`else
localparam BCR_PLATFORM_SHARED_BYTES=524288;
`endif
integer bcr_source_peak=0;
wire [31:0] bcr_live_bits=($countones(bcr_source_live[0])+$countones(bcr_source_live[1]))*32;
initial begin
 for(integer s=0;s<2;s=s+1)begin
  bcr_source_live[s]=0;bcr_fill_words[s]=0;bcr_cpu_first[s]=-1;bcr_cpu_ack[s]=-1;bcr_reads[s]=0;bcr_responses[s]=0;
  bcr_last_ack_generation[s]=0;bcr_last_ack_epoch[s]=0;bcr_last_ack_identity[s]=0;
  for(integer w=0;w<8;w=w+1)bcr_desc[s][w]=0;
 end
 for(integer j=0;j<240;j=j+1)begin
  bcr_layer_finished[j]=0;
  for(integer c=0;c<5;c=c+1)bcr_pc_cycles[j][c]=0;
  for(integer b=0;b<12;b=b+1)begin
   bcr_host_first[j][b]=-1;bcr_host_ack[j][b]=-1;bcr_host_words[j][b]=0;
   bcr_cpu_start[j][b]=-1;bcr_cpu_end[j][b]=-1;bcr_commit[j][b]=-1;bcr_commit_accepted[j][b]=-1;bcr_block_logged[j][b]=0;
   bcr_dma_start[j][b]=-1;bcr_dma_end[j][b]=-1;bcr_ack_cmd[j][b]=-1;bcr_ack_rsp[j][b]=-1;
   bcr_slot_of[j][b]=-1;bcr_generation_of[j][b]=0;
  end
 end
end
task log_bcr_block(input integer j,input integer b);
 if(bcr_layer_finished[j] && !bcr_block_logged[j][b] && bcr_commit[j][b]>=0 && bcr_ack_rsp[j][b]>=0)begin
  bcr_block_logged[j][b]=1;
  $display("BCR_BLOCK job=%0d block=%0d slot=%0d generation=%0d bytes=4608 host_first=%0d host_ack=%0d cpu_first=%0d cpu_ack=%0d source_release=%0d dma_first=%0d dma_ack=%0d credit_publish=%0d credit_ack=%0d",j,b,bcr_slot_of[j][b],bcr_generation_of[j][b],bcr_host_first[j][b],bcr_host_ack[j][b],bcr_cpu_start[j][b],bcr_cpu_end[j][b],bcr_commit[j][b],bcr_dma_start[j][b],bcr_dma_end[j][b],bcr_ack_cmd[j][b],bcr_ack_rsp[j][b]);
 end
endtask
task update_bcr_profile;
 integer s,w,j,b,offset,kind,pc_class,source_bytes;
 reg [31:0] a;
 if(first_load>=0)begin
  if(load_rsp_valid && bcr_hjob>=0)begin bcr_host_ack[bcr_hjob][bcr_hblock]=cycle;bcr_hjob=-1;end
  if(load_valid && load_ready && !load_read)begin
`ifdef KWT_BCR1
   if(load_addr<18'h2400 && source_host_current_block>=0)begin
    j=source_host_current_job;b=source_host_current_block;
    if(j>=tasks*12 || b<0 || b>=12)$fatal(1,"BCR1 host source identity mismatch");
`else
   if(load_addr<18'h20000 && load_addr[15:0]<55296)begin
    j=bcr_hcursor;b=int'(load_addr[15:0])/4608;
    if(j>=tasks*12 || int'(load_addr[16])!=j%2)$fatal(1,"BCR host epoch/address mismatch");
`endif
    if(bcr_host_first[j][b]<0)bcr_host_first[j][b]=cycle;
    bcr_host_words[j][b]=bcr_host_words[j][b]+1;bcr_hjob=j;bcr_hblock=b;
    if(bcr_host_words[j][b]>1152)$fatal(1,"BCR repeated host weight word");
   end
`ifdef KWT_BCR1
   if(load_addr==18'h3fff0)bcr_hcursor=int'(load_data)/17;
`else
   if(load_addr==18'h3fff0)bcr_hcursor=int'(load_data)/11;
`endif
  end
  if(dut.sysmem_icb_rsp_valid && dut.sysmem_icb_rsp_ready && bcr_pending_write>=0)begin
   s=bcr_pending_slot;
   if(bcr_pending_write==0)begin
    if(bcr_source_live[s][bcr_pending_word])$fatal(1,"BCR acknowledged live overwrite");
    bcr_source_live[s][bcr_pending_word]=1;bcr_cpu_ack[s]=cycle;
   end else begin
    j=bcr_pending_job;b=bcr_pending_block;
    if(bcr_commit[j][b]>=0)$fatal(1,"BCR logical block published twice");
    bcr_commit[j][b]=cycle;bcr_fill_words[s]=0;log_bcr_block(j,b);
   end
   bcr_pending_write=-1;
  end
  if(cmd_fire)begin
   a=dut.dma_addr;bcr_qkind[queue_tail]=-1;
   if(a>=32'ha0004000 && a<32'ha0020000)$fatal(1,"BCR DMA escaped 16-KiB parameter window");
   if(dut.dma_read && a>=32'ha0000000 && a<32'ha0002400)begin
    offset=int'(a[15:0]);s=offset/4608;w=(offset%4608)/4;
    j=int'(bcr_desc[s][0])/256-1;b=int'(bcr_desc[s][2][7:0]);
    if(j<0 || j>=tasks*12 || b>=12 || bcr_commit_accepted[j][b]<0)$fatal(1,"BCR read without committed identity");
    if(w!=bcr_reads[s]*8 || bcr_reads[s]>=144 || bcr_source_live[s][w+:8]!=8'hff)$fatal(1,"BCR source read geometry/ownership");
    if(bcr_dma_start[j][b]<0)bcr_dma_start[j][b]=cycle;
    bcr_reads[s]=bcr_reads[s]+1;bcr_qkind[queue_tail]=0;bcr_qslot[queue_tail]=s;
    bcr_qjob[queue_tail]=j;bcr_qblock[queue_tail]=b;bcr_qgeneration[queue_tail]=int'(bcr_desc[s][1]);
   end
   if(!dut.dma_read && (a==32'ha0003840 || a==32'ha0003860))begin
    s=int'(a[5]);j=int'(dut.dma_wdata[31:0])/256-1;b=int'(dut.dma_wdata[71:64]);
    if(j<0 || j>=tasks*12 || b>=12 || dut.dma_wmask!=32'hffffffff)$fatal(1,"BCR ACK shape");
    if(dut.dma_wdata[63:32]!=bcr_desc[s][1] || dut.dma_wdata[95:64]!=bcr_desc[s][2] || dut.dma_wdata[31:0]!=bcr_desc[s][0] ||
       dut.dma_wdata[255:224]!=dut.dma_wdata[63:32] || dut.dma_wdata[223:192]!=0)$fatal(1,"BCR ACK identity/status");
    if(bcr_reads[s]!=144 || bcr_responses[s]!=144 || $countones(bcr_source_live[s])!=1152 ||
       (s==0?dut.u_kwt_engine.compute.layer.bcr_slot0:dut.u_kwt_engine.compute.layer.bcr_slot1)!=3)$fatal(1,"BCR credit returned before complete internal loading and DMA drainage");
    bcr_source_live[s]=0;bcr_ack_cmd[j][b]=cycle;
    bcr_last_ack_generation[s]=int'(dut.dma_wdata[63:32]);bcr_last_ack_epoch[s]=int'(dut.dma_wdata[31:0]);bcr_last_ack_identity[s]=int'(dut.dma_wdata[95:64]);
    bcr_qkind[queue_tail]=1;bcr_qslot[queue_tail]=s;bcr_qjob[queue_tail]=j;bcr_qblock[queue_tail]=b;bcr_qgeneration[queue_tail]=int'(dut.dma_wdata[63:32]);
   end
  end
  if(rsp_fire && bcr_qkind[queue_head]>=0)begin
   s=bcr_qslot[queue_head];j=bcr_qjob[queue_head];b=bcr_qblock[queue_head];
   if(bcr_qkind[queue_head]==0)begin
    if(int'(bcr_desc[s][1])!=bcr_qgeneration[queue_head])$fatal(1,"BCR late payload response crossed slot generation");
    bcr_responses[s]=bcr_responses[s]+1;bcr_dma_end[j][b]=cycle;
   end else begin
    if(bcr_ack_rsp[j][b]>=0)$fatal(1,"BCR duplicate ACK response");bcr_ack_rsp[j][b]=cycle;log_bcr_block(j,b);
   end
  end
  if(dut.sysmem_icb_cmd_valid && dut.sysmem_icb_cmd_ready && !dut.sysmem_icb_cmd_read)begin
   a=dut.sysmem_icb_cmd_addr;
   if(a>=32'ha0004000 && a<32'ha0020000)$fatal(1,"BCR CPU escaped parameter window");
   if(a>=32'ha0003840 && a<32'ha0003880)$fatal(1,"BCR CPU forged consumer-owned ACK");
   if(a>=32'ha0000000 && a<32'ha0002400)begin
    offset=int'(a[15:0]);s=offset/4608;w=(offset%4608)/4;
    if(w!=bcr_fill_words[s] || bcr_fill_words[s]>=1152)$fatal(1,"BCR repeated/out-of-order source fill");
    if(bcr_fill_words[s]==0)begin
     if((s==0?dut.u_kwt_engine.compute.layer.bcr_slot0:dut.u_kwt_engine.compute.layer.bcr_slot1)==1 ||
        (s==0?dut.u_kwt_engine.compute.layer.bcr_slot0:dut.u_kwt_engine.compute.layer.bcr_slot1)==2 || bcr_source_live[s]!=0)$fatal(1,"BCR source overwrite before old consumer drained");
     if(bcr_desc[s][1]!=0 && (bcr_last_ack_generation[s]!=int'(bcr_desc[s][1]) || bcr_last_ack_epoch[s]!=int'(bcr_desc[s][0]) ||
        bcr_last_ack_identity[s]!=int'(bcr_desc[s][2])))$fatal(1,"BCR source reuse without matching published credit");
     bcr_cpu_first[s]=cycle;
    end
    bcr_fill_words[s]=bcr_fill_words[s]+1;bcr_pending_write=0;bcr_pending_slot=s;bcr_pending_word=w;
   end
   if(a>=32'ha0003800 && a<32'ha0003840)begin
    s=int'(a[5]);w=int'(a[4:2]);bcr_desc[s][w]=dut.sysmem_icb_cmd_wdata;
    if(w==7 && dut.sysmem_icb_cmd_wdata!=0)begin
     j=int'(bcr_desc[s][0])/256-1;b=int'(bcr_desc[s][2][7:0]);
     if(j<0 || j>=tasks*12 || b>=12 || bcr_desc[s][2][15:8]!=s || bcr_desc[s][1]!=dut.sysmem_icb_cmd_wdata ||
        bcr_desc[s][3]!=4608 || bcr_desc[s][4]!=128 || bcr_desc[s][5]!=32'h42435230 || bcr_fill_words[s]!=1152 ||
        $countones(bcr_source_live[s])!=1152)$fatal(1,"BCR torn/incomplete source publication");
     bcr_pending_write=1;bcr_pending_slot=s;bcr_pending_job=j;bcr_pending_block=b;
     if(bcr_commit_accepted[j][b]>=0)$fatal(1,"BCR repeated logical descriptor commit");
     bcr_commit_accepted[j][b]=cycle;bcr_cpu_start[j][b]=bcr_cpu_first[s];bcr_cpu_end[j][b]=bcr_cpu_ack[s];
     bcr_slot_of[j][b]=s;bcr_generation_of[j][b]=int'(bcr_desc[s][1]);bcr_reads[s]=0;bcr_responses[s]=0;
    end
   end
  end
  j=directory_epoch/256-1;
  if(j>=0 && j<tasks*12 && pc>=32'h80000000 && pc<32'h80001000)begin
   pc_class=int'(firmware_pc_class[pc[11:2]]);
   if(pc_class>4)$fatal(1,"BCR unknown firmware PC class");
   bcr_pc_cycles[j][pc_class]=bcr_pc_cycles[j][pc_class]+1;
  end
  source_bytes=int'(bcr_live_bits)/8;bcr_source_byte_cycles=bcr_source_byte_cycles+source_bytes;
  if(source_bytes>bcr_source_peak)bcr_source_peak=source_bytes;
  if(dut.u_kwt_engine.compute.layer.done)begin
   j=submissions-1;
   bcr_layer_finished[j]=1;
   for(integer block_id=0;block_id<12;block_id=block_id+1)begin
    if(bcr_host_words[j][block_id]!=1152 || bcr_commit_accepted[j][block_id]<0 || bcr_ack_rsp[j][block_id]<0)$fatal(1,"BCR block/ACK conservation at layer completion");
    log_bcr_block(j,block_id);
   end
   $display("BCR_CPU job=%0d protocol_other=%0d copy=%0d host_wait=%0d slot_credit_wait=%0d layer_poll=%0d",j,bcr_pc_cycles[j][0],bcr_pc_cycles[j][1],bcr_pc_cycles[j][2],bcr_pc_cycles[j][3],bcr_pc_cycles[j][4]);
  end
  if(rsp_fire && last_output[queue_head] && submissions==tasks*12)
   $display("BCR_SHARED_WEIGHT peak_bytes=%0d byte_cycles=%0d logical_capacity=9216 physical_platform_bytes=%0d",bcr_source_peak,bcr_source_byte_cycles,BCR_PLATFORM_SHARED_BYTES);
  if(marker && dut.sysmem_icb_rsp_valid && dut.sysmem_icb_rsp_ready)
   for(integer job=0;job<tasks*12;job=job+1)for(integer block_id=0;block_id<12;block_id=block_id+1)
    if(!bcr_block_logged[job][block_id])$fatal(1,"BCR final publication/source ownership report did not close");
 end
endtask
