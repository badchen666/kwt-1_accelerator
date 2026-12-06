// B0/T0 fixed-layout transport ledger. Weight blocks are 4,608 bytes.
// DTCM ownership ends after target copy ACK, fence and publication ACK.
integer r5_hfirst[0:239][0:11],r5_hack[0:239][0:11],r5_hwords[0:239][0:11];
integer r5_cfirst[0:239][0:11],r5_cack[0:239][0:11],r5_cwords[0:239][0:11];
integer r5_publish[0:239][0:11],r5_dfirst[0:239][0:11],r5_dack[0:239][0:11];
integer r5_dbeats[0:239][0:11],r5_drsp[0:239][0:11],r5_dblock[0:7];
integer r5_hjob=-1,r5_hblock=-1,r5_cjob=-1,r5_cblock=-1,r5_pubjob=-1;
reg [31:0] r5_pubmask=0;integer r5_pubkind=-1;
reg [11:0] r5_dtcm_live[0:1];integer r5_dtcm_owner[0:1][0:11];
integer r5_dtcm_bytes=0,r5_dtcm_peak=0;
longint unsigned r5_dtcm_byte_cycles=0;
initial begin
 for(integer s=0;s<2;s=s+1)r5_dtcm_live[s]=0;
 for(integer j=0;j<240;j=j+1)for(integer b=0;b<12;b=b+1)begin
  r5_hfirst[j][b]=-1;r5_hack[j][b]=-1;r5_hwords[j][b]=0;
  r5_cfirst[j][b]=-1;r5_cack[j][b]=-1;r5_cwords[j][b]=0;
  r5_publish[j][b]=-1;r5_dfirst[j][b]=-1;r5_dack[j][b]=-1;r5_dbeats[j][b]=0;r5_drsp[j][b]=0;
 end
end
task update_round5_blocks;
 integer j,b,s,dependency,tile_bit;
 if(first_load>=0)begin
  // Responses retire the preceding context before a new request is captured.
  if(load_rsp_valid && r5_hjob>=0)begin
   r5_hack[r5_hjob][r5_hblock]=cycle;r5_dtcm_bytes=r5_dtcm_bytes+4;r5_hjob=-1;
  end
  if(dut.sysmem_icb_rsp_valid && dut.sysmem_icb_rsp_ready)begin
   if(r5_cjob>=0)begin r5_cack[r5_cjob][r5_cblock]=cycle;r5_cjob=-1;end
   if(r5_pubjob>=0)begin
    j=r5_pubjob;s=0;
    for(integer block_id=0;block_id<12;block_id=block_id+1)begin
     dependency=block_id<3?block_id+1:block_id==3?4:block_id<8?7:9;
     tile_bit=block_id==3?0:block_id<8?block_id+4:block_id+8;
     if(r5_publish[j][block_id]<0 && ((r5_pubkind==0 && r5_pubmask[dependency]) ||
        (r5_pubkind==1 && block_id>=3 && r5_pubmask[tile_bit])))begin
      if(r5_hwords[j][block_id]!=1152 || r5_cwords[j][block_id]!=1152 || r5_cack[j][block_id]<0)
       $fatal(1,"R5 source released before complete acknowledged copy job=%0d block=%0d",j,block_id);
      if(!r5_dtcm_live[s][block_id] || r5_dtcm_owner[s][block_id]!=j)$fatal(1,"R5 source owner mismatch");
      r5_dtcm_live[s][block_id]=0;r5_dtcm_bytes=r5_dtcm_bytes-4608;r5_publish[j][block_id]=cycle;
     end
    end
    r5_pubjob=-1;
   end
  end
  if(load_valid && load_ready && !load_read && load_addr<18'h20000 && load_addr[15:0]<55296)begin
   j=host_cursor;b=int'(load_addr[15:0])/4608;s=int'(load_addr[16]);
   if(j<0 || j>=tasks*12 || s!=0)$fatal(1,"R5 host weight epoch/address mismatch");
   if(r5_hwords[j][b]==0)begin
    if(r5_dtcm_live[s][b])$fatal(1,"R5 DTCM source overwritten before copy/publication ACK");
    r5_dtcm_live[s][b]=1;r5_dtcm_owner[s][b]=j;r5_hfirst[j][b]=cycle;
   end
   r5_hwords[j][b]=r5_hwords[j][b]+1;r5_hjob=j;r5_hblock=b;
   if(r5_hwords[j][b]>1152)$fatal(1,"R5 repeated host weight block");
  end
  if(dut.sysmem_icb_cmd_valid && dut.sysmem_icb_cmd_ready && !dut.sysmem_icb_cmd_read)begin
   j=profile_epoch-1;
   if(dut.sysmem_icb_cmd_addr>=32'ha0000000 && dut.sysmem_icb_cmd_addr<32'ha0020000 && dut.sysmem_icb_cmd_addr[15:0]<55296)begin
    if(submissions>0 && j==submissions-1 && dut.sysmem_icb_cmd_addr[16]!=dut.u_kwt_engine.compute.layer.parameter_base[16])j=j+1;
    b=int'(dut.sysmem_icb_cmd_addr[15:0])/4608;
    if(j<0 || j>=tasks*12)$fatal(1,"R5 CPU copy job out of bounds");
    if(r5_cwords[j][b]==0)r5_cfirst[j][b]=cycle;
    r5_cwords[j][b]=r5_cwords[j][b]+1;r5_cjob=j;r5_cblock=b;
    if(r5_cwords[j][b]>1152)$fatal(1,"R5 repeated CPU weight block");
   end
   if(dut.sysmem_icb_cmd_addr==32'ha007f004 || dut.sysmem_icb_cmd_addr==32'ha007f008)begin
    // Zeroing a directory for the new epoch does not release any source.
    if(dut.sysmem_icb_cmd_wdata!=0)begin
     r5_pubjob=j;r5_pubkind=dut.sysmem_icb_cmd_addr==32'ha007f004 ? 0:1;r5_pubmask=dut.sysmem_icb_cmd_wdata;
    end
   end
  end
  if(cmd_fire)begin
   r5_dblock[queue_tail]=-1;
   if(dut.dma_read && dut.dma_addr>=32'ha0000000 && dut.dma_addr<32'ha0020000 && dut.dma_addr[15:0]<55296)begin
    j=submissions-1;b=int'(dut.dma_addr[15:0])/4608;
    if(r5_dbeats[j][b]==0)r5_dfirst[j][b]=cycle;
    r5_dbeats[j][b]=r5_dbeats[j][b]+1;r5_dblock[queue_tail]=b;
   end
  end
  if(rsp_fire && r5_dblock[queue_head]>=0)begin
   j=dma_job_queue[queue_head];b=r5_dblock[queue_head];r5_dack[j][b]=cycle;r5_drsp[j][b]=r5_drsp[j][b]+1;
  end
  if(r5_dtcm_bytes<0)$fatal(1,"R5 negative source byte balance");
  if(r5_dtcm_bytes>r5_dtcm_peak)r5_dtcm_peak=r5_dtcm_bytes;
  r5_dtcm_byte_cycles=r5_dtcm_byte_cycles+r5_dtcm_bytes;
  if(dut.u_kwt_engine.compute.layer.done)begin
   j=submissions-1;
   for(integer block_id=0;block_id<12;block_id=block_id+1)begin
    if(r5_hwords[j][block_id]!=1152 || r5_cwords[j][block_id]!=1152 || r5_dbeats[j][block_id]!=144 || r5_drsp[j][block_id]!=144 || r5_publish[j][block_id]<0)
     $fatal(1,"R5 weight block transfer conservation failed job=%0d block=%0d",j,block_id);
    $display("R5_BLOCK job=%0d block=%0d bytes=4608 host_first=%0d host_ack=%0d cpu_first=%0d cpu_ack=%0d source_release=%0d dma_first=%0d dma_ack=%0d",j,block_id,r5_hfirst[j][block_id],r5_hack[j][block_id],r5_cfirst[j][block_id],r5_cack[j][block_id],r5_publish[j][block_id],r5_dfirst[j][block_id],r5_dack[j][block_id]);
   end
  end
  if(rsp_fire && last_output[queue_head] && submissions==tasks*12)begin
   if(r5_dtcm_bytes!=0 || r5_dtcm_live[0]!=0 || r5_dtcm_live[1]!=0)$fatal(1,"R5 source ownership did not drain");
   $display("R5_DTCM_WEIGHT peak_bytes=%0d byte_cycles=%0d final_live_bytes=%0d",r5_dtcm_peak,r5_dtcm_byte_cycles,r5_dtcm_bytes);
  end
 end
endtask
