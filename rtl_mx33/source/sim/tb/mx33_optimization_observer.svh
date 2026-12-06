 // Observe the original 32-bit DMA master. An address count is a completed
 // contiguous transfer only when all addresses in the tile occur in order.
 integer opt_w1_words[0:11][0:3];
 integer opt_w2_words[0:11];
 bit opt_first_q[0:11],opt_first_ff2[0:11],opt_first_y[0:11];
 integer opt_bus_fd=0;
 initial if($test$plusargs("mx33_bus_trace"))opt_bus_fd=$fopen("bus_handshakes.tsv","w");
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n && submissions>completions)begin
  if(dut.u_kwt_engine.compute.layer.matrix.phase_a &&
     dut.u_kwt_engine.compute.layer.matrix.group_op[0]==1 &&
     dut.u_kwt_engine.compute.layer.matrix.issue[0] && !opt_first_q[submissions-1])begin
   opt_first_q[submissions-1]=1;
   $display("MX33_FIRST_Q_ISSUE layer=%0d cycle=%0d",submissions-1,cycle);
  end
  if(dut.u_kwt_engine.compute.layer.matrix.group_op[4]==8 &&
     dut.u_kwt_engine.compute.layer.matrix.issue[4] && !opt_first_ff2[submissions-1])begin
   opt_first_ff2[submissions-1]=1;
   $display("MX33_FIRST_FF2_ISSUE layer=%0d cycle=%0d",submissions-1,cycle);
  end
  if(sb_command_fires[1])begin
   if(sb_reads[1])begin
    automatic int offset=int'(sb_addresses[63:32]-dut.u_kwt_engine.compute.layer.parameter_base);
    if(offset>=16896 && offset<33792)begin
     automatic int word_index=(offset-16896)/4;
     automatic int tile=word_index/1056;
     if(offset%4 || word_index%1056!=opt_w1_words[submissions-1][tile]%1056)
      $fatal(1,"MX33 non-contiguous W1 DMA at offset %0d",offset);
     opt_w1_words[submissions-1][tile]++;
    end
    if(offset>=33792 && offset<50688)begin
     if(offset!=33792+4*opt_w2_words[submissions-1])$fatal(1,"MX33 non-contiguous W2 DMA at offset %0d",offset);
     opt_w2_words[submissions-1]++;
    end
   end else if(sb_addresses[63:32]==output_base && !opt_first_y[submissions-1])begin
    opt_first_y[submissions-1]=1;
    $display("MX33_FIRST_Y_WRITE layer=%0d cycle=%0d",submissions-1,cycle);
   end
  end
 end
 always @(posedge dut.kwt_clk)if(opt_bus_fd && dut.kwt_rst_n)begin
  for(integer m=0;m<4;m=m+1)begin
   if(sb_command_fires[m])
    $fdisplay(opt_bus_fd,"%0t C %0d %b %h %h %h",$time,m,sb_reads[m],sb_addresses[m*32+:32],
      sb_reads[m]?32'b0:sb_write_data[m*32+:32],sb_reads[m]?4'b0:sb_write_masks[m*4+:4]);
   if(sb_response_fires[m])$fdisplay(opt_bus_fd,"%0t R %0d %b %h",$time,m,sb_errors[m],sb_response_data[m*32+:32]);
  end
 end
 final begin
  for(integer l=0;l<12;l=l+1)
   $display("MX33_WEIGHT_WORDS layer=%0d w1_0=%0d w1_1=%0d w1_2=%0d w1_3=%0d w2=%0d",l,
     opt_w1_words[l][0],opt_w1_words[l][1],opt_w1_words[l][2],opt_w1_words[l][3],opt_w2_words[l]);
  if(opt_bus_fd)$fclose(opt_bus_fd);
 end
