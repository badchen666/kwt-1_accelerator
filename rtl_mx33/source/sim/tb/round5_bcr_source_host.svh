// BCR1 external producer. Only the declared 16-KiB DTCM parameter window is
// written; parameters[] is the host's input image, not an accelerator cache.
integer source_host_slot=0,source_host_sequence=0;
integer source_host_current_job=-1,source_host_current_block=-1;
reg [31:0] source_host_generation[0:1],source_host_epoch[0:1],source_host_identity[0:1];
initial begin
 for(integer s=0;s<2;s=s+1)begin
  source_host_generation[s]=0;source_host_epoch[s]=0;source_host_identity[s]=0;
 end
end
task automatic host_source_boot_handshake;
 reg [31:0] value,nonce;integer attempts;
 begin
  host_access(1,18'h3f04,0,value);nonce=value+1;if(nonce==0)nonce=1;
  host_access(0,18'h3f00,nonce,value);attempts=0;
  value=0;
  while(value!=nonce)begin
   host_access(1,18'h3f04,0,value);attempts=attempts+1;
   if(attempts>20000)$fatal(1,"BCR source boot nonce was not acknowledged");
  end
  $display("BCR_SOURCE_BOOT nonce=%0d acknowledged=1",nonce);$fflush();
 end
endtask
task host_source_weight(input integer job,input integer block_id);
 integer s,segment,tile;reg available;reg [31:0] value,generation,identity,descriptor[0:7];
 begin
  host_terminal_probe();
  s=source_host_slot;source_host_current_job=job;source_host_current_block=block_id;
  available=source_host_generation[s]==0;
  while(!available)begin
   host_terminal_probe();
   host_access(1,18'(16'h3840+s*32+4),0,value);
   if(value==source_host_generation[s])begin
    host_access(1,18'(16'h3840+s*32+28),0,value);
    if(value==source_host_generation[s])begin
     host_access(1,18'(16'h3840+s*32),0,value);
     if(value==source_host_epoch[s])begin
      host_access(1,18'(16'h3840+s*32+8),0,value);
      if(value==source_host_identity[s])begin
       host_access(1,18'(16'h3840+s*32+24),0,value);
       if(value!=0)$fatal(1,"BCR1 source aborted ACK in numeric run");
       available=1;
      end
     end
    end
   end
  end
  for(integer word=0;word<1152;word=word+1)begin
   host_access(0,18'(s*4608+word*4),parameters[block_id*1152+word],value);host_words=host_words+1;
  end
  generation=source_host_generation[s]+1;if(generation==0)generation=1;
  host_terminal_probe();
  segment=block_id<4?block_id:block_id<8?6:8;
  tile=block_id<4?0:block_id<8?block_id-4:block_id-8;
  identity=(tile<<24)|(segment<<16)|(s<<8)|block_id;
  descriptor[0]=32'((job+1)*256);descriptor[1]=generation;descriptor[2]=identity;
  descriptor[3]=4608;descriptor[4]=128;descriptor[5]=32'h42435230;descriptor[6]=0;descriptor[7]=generation;
  for(integer word=0;word<8;word=word+1)host_access(0,18'(16'h3800+s*32+word*4),descriptor[word],value);
  source_host_generation[s]=generation;source_host_epoch[s]=descriptor[0];source_host_identity[s]=identity;
  source_host_sequence=source_host_sequence+1;host_access(0,18'h3fff0,32'(source_host_sequence),value);
  source_host_slot=1-source_host_slot;source_host_current_block=-1;
 end
endtask
task host_source_small(input integer job,input integer first_word,input integer words);
 reg [31:0] value;
 begin
  host_terminal_probe();
  source_host_current_job=job;source_host_current_block=-1;
  for(integer word=first_word;word<first_word+words;word=word+1)begin
   host_access(0,18'(16'h2400+(job%2)*2560+word*4-55296),parameters[word],value);host_words=host_words+1;
  end
  host_terminal_probe();
  source_host_sequence=source_host_sequence+1;host_access(0,18'h3fff0,32'(source_host_sequence),value);
 end
endtask
