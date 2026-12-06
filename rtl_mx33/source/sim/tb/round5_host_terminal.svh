// Completion words 1..240 retain their original meaning. DEAD is terminal
// failure, published by the CPU only after its source reads and compute DMA
// have stopped/drained. The following READY word then carries the reason.
task automatic host_terminal_probe;
 reg [31:0] status,reason;
 begin
  if($test$plusargs("source_terminal"))begin
   host_access(1,18'h3fff8,0,status);
   if(status==32'hdead0000)begin
    host_access(1,18'h3fffc,0,reason);
    $fatal(1,"BCR1 source task terminated code=%h",reason);
   end
  end
 end
endtask
