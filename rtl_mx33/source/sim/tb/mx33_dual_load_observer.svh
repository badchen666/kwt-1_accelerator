 // Use the same SysBus commands and final wide Y response as the frozen report.
 wire [31:0] dual_cpu_address=sb_addresses[31:0];
 wire [31:0] dual_dma_address=sb_addresses[63:32];
 wire dual_cpu_write=sb_command_fires[0] && !sb_reads[0];
 wire dual_payload=dual_cpu_write && dual_cpu_address>=32'ha0000000 && dual_cpu_address<32'ha0020000;
 wire dual_publication=dual_cpu_write && dual_cpu_address==32'ha007f004;
 wire dual_w1=sb_command_fires[1] && sb_reads[1] &&
  (dual_dma_address & 32'hfffe0000)==32'ha0000000 &&
  dual_dma_address[15:0]>=16896 && dual_dma_address[15:0]<33792;
 wire dual_y_response=rsp_fire && queue_used!=0 && last_output[queue_head];
 wire dual_accept=dut.u_kwt_engine.compute.layer.busy &&
  (|(dut.u_kwt_engine.compute.layer.matrix.physical_pending & dut.u_kwt_engine.compute.layer.matrix.physical_accept));
 integer dual_fd=0, dual_last_payload=-1, dual_last_publication=-1, dual_last_host_rsp=-1, dual_last_y=-1;
 integer dual_payload_writes=0, dual_payload_bytes=0, dual_overlapping_writes=0, dual_overlapping_bytes=0;
 integer dual_post_publication_commands=0, dual_post_publication_w1_words=0;
 initial if($test$plusargs("mx33_load_audit")) begin
  dual_fd=$fopen("mx33_payload_writes.tsv","w");
  if(!dual_fd)$fatal(1,"Cannot open MX33 effective payload ledger");
 end
 always @(posedge dut.kwt_clk) if(dual_fd && dut.kwt_rst_n && first_load>=0 && dual_last_y<0) begin
  if(dual_payload && (|sb_write_masks[3:0])) begin
   dual_last_payload=cycle;
   dual_payload_writes++;
   dual_payload_bytes+=$countones(sb_write_masks[3:0]);
   if(dual_accept) begin
    dual_overlapping_writes++;
    dual_overlapping_bytes+=$countones(sb_write_masks[3:0]);
   end
   $fdisplay(dual_fd,"%0d %08h %h %08h",cycle,dual_cpu_address,sb_write_masks[3:0],sb_write_data[31:0]);
  end
  if(sb_response_fires[3])dual_last_host_rsp=cycle;
  if(dual_publication)begin
   dual_last_publication=cycle;
   dual_post_publication_commands=0;
   dual_post_publication_w1_words=0;
  end else if(dual_last_publication>=0)begin
   if(|sb_command_fires)dual_post_publication_commands++;
   if(dual_w1)dual_post_publication_w1_words++;
  end
  if(dual_y_response && submissions==12)dual_last_y=cycle;
 end
 final if(dual_fd)begin
  $fclose(dual_fd);
  $display("MX33_DUAL_COLD last_payload=%0d last_y=%0d last_directory=%0d last_host_rsp=%0d payload_writes=%0d payload_bytes=%0d overlap_writes=%0d overlap_bytes=%0d post_directory_commands=%0d post_directory_w1=%0d",
           dual_last_payload,dual_last_y,dual_last_publication,dual_last_host_rsp,dual_payload_writes,dual_payload_bytes,
           dual_overlapping_writes,dual_overlapping_bytes,dual_post_publication_commands,dual_post_publication_w1_words);
 end
