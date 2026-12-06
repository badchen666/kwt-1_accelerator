// Test source: two independent writers, one finite aggregate token bucket.
// Data arrays are the original fixture arrays. Directory writes consume the
// same source budget and are acknowledged before a usable prefix is announced.
reg shared_X_load_valid=0;wire shared_X_load_ready,shared_X_load_rsp_valid,shared_X_load_rsp_error;
reg [31:0] shared_X_load_addr=0;reg [255:0] shared_X_load_data=0;
wire X_host_fire=shared_X_load_valid && shared_X_load_ready;
integer host_payload_issue=0,publication_issue=0,W_host_ack=0,X_host_ack=0;
integer source_both_accepts=0,source_same_bank=0;
integer source_dual_burst=0,source_peak_bytes=0,source_accept_bytes;reg source_favor_X=0;
initial begin
 if(!$value$plusargs("source_dual_burst=%d",source_dual_burst))source_dual_burst=0;
 if(source_dual_burst<0 || source_dual_burst>1)$fatal(1,"invalid source burst mode");
end
reg source_last_W_fire=0,source_last_X_fire=0;
wire source_raw_W_ready,source_raw_X_ready;
// PRIMARY_IRREVOCABLE_SOURCE_V2: admit one physical offer only after a32B
// token is available; keep that offer stable until the destination accepts.
wire source_allow_W=1'b1;
wire source_allow_X=1'b1;
assign shared_load_ready=source_raw_W_ready && source_allow_W;
assign shared_X_load_ready=source_raw_X_ready && source_allow_X;
reg sp_active=0,sp_done=0,sp_ready=0,sp_activation=0,sp_extra=0;
integer sp_layer=0,sp_slot=0,sp_job=0,sp_state=0,sp_piece=0,sp_sent=0,sp_X_sent=0;
integer sp_ack_base=0,sp_X_ack_base=0,sp_pub_ack_base=0,sp_publications=0;
reg [11:0] sp_flags=0;reg [4:0] sp_tiles[0:2];reg [255:0] sp_publication=0;
reg [1807:0] sp_written=0;reg [791:0] sp_X_written=0;
function automatic integer sp_offset(input integer p);
 if(p<32)sp_offset=(p%2)*4608+(p/2)*288;
 else if(p<48)sp_offset=9216+(p-32)*288;
 else case(p)48:sp_offset=13824;49:sp_offset=18432;50:sp_offset=36864;51:sp_offset=55296;52:sp_offset=55552;53:sp_offset=56576;54:sp_offset=56832;default:sp_offset=57344;endcase
endfunction
function automatic integer sp_length(input integer p);
 if(p<48)sp_length=9;
 else case(p)48:sp_length=144;49,50:sp_length=576;51,53:sp_length=8;52:sp_length=32;default:sp_length=16;endcase
endfunction
function automatic integer sp_dependency(input integer p);
 case(p)48:sp_dependency=4;49:sp_dependency=7;50:sp_dependency=9;51:sp_dependency=5;52:sp_dependency=8;53:sp_dependency=10;54:sp_dependency=6;default:sp_dependency=11;endcase
endfunction
function automatic integer sp_X_rows();
 sp_X_rows=sp_activation?(X_host_ack-sp_X_ack_base)/8:(completions>=sp_job?99:0);
endfunction
function automatic [255:0] sp_directory(input [11:0] flags,input [4:0] wq,wk,wv);
 reg [255:0] value;
 begin
  value=0;value[31:0]=32'((sp_job+1)<<8);value[43:32]=flags;
  value[32]=(sp_X_rows()>0);value[102:96]=7'(sp_X_rows());
  value[132:128]=wq;value[137:133]=wk;value[142:138]=wv;sp_directory=value;
 end
endfunction
wire sp_W_want=sp_active && ((sp_state==0 && sp_sent<sp_length(sp_piece)) || (sp_state==2 && sp_sent==0));
// Publish all Q/K weight tiles before strict-source X admission. This removes
// a circular wait where a held X write fills the X response queue while Q
// waits for a weight tile which cannot pass the held source command.
wire sp_X_want=sp_active && sp_activation && sp_X_sent<792 && (source_dual_burst || sp_piece>=32);
integer sp_available,sp_reserved;reg sp_W_hold,sp_X_hold;
always @(negedge dut.kwt_clk)begin
 sp_W_hold=shared_load_valid && !source_last_W_fire;sp_X_hold=shared_X_load_valid && !source_last_X_fire;
 sp_reserved=(sp_W_hold?32:0)+(sp_X_hold?32:0);sp_available=tokens-sp_reserved;
 shared_load_valid=sp_W_hold;shared_X_load_valid=sp_X_hold;
 if(!sp_active)begin shared_load_valid=0;shared_X_load_valid=0;end
 else begin
  if(!source_dual_burst)begin
   if(!sp_W_hold && !sp_X_hold && tokens>=32)begin
    if(sp_W_want && (!sp_X_want || !source_favor_X))shared_load_valid=1;
    else if(sp_X_want)shared_X_load_valid=1;
   end
  end else if(!sp_W_hold && !sp_X_hold && sp_W_want && sp_X_want)begin
   if(sp_available>=64)begin shared_load_valid=1;shared_X_load_valid=1;end
  end else begin
   if(!sp_W_hold && sp_W_want && sp_available>=32)begin shared_load_valid=1;sp_available=sp_available-32;end
   if(!sp_X_hold && sp_X_want && sp_available>=32)shared_X_load_valid=1;
  end
  if(!sp_W_hold)begin
   shared_load_addr=sp_state==2?32'ha007f000:32'ha0000000+32'(sp_slot*65536+sp_offset(sp_piece)+sp_sent*32);
   if(sp_state==2)shared_load_data=sp_publication;
   else for(integer lane=0;lane<8;lane=lane+1)shared_load_data[lane*32+:32]=parameters[sp_layer*14464+sp_offset(sp_piece)/4+sp_sent*8+lane];
  end
  if(!sp_X_hold)begin
   shared_X_load_addr=32'ha0020000+32'(sp_X_sent*32);
   for(integer lane=0;lane<8;lane=lane+1)shared_X_load_data[lane*32+:32]=x[sp_X_sent*8+lane];
  end
 end
end
reg [11:0] sp_next_flags;reg [4:0] sp_next_q,sp_next_k,sp_next_v;
integer sp_linear,sp_row;
always @(posedge dut.kwt_clk)begin
 source_last_W_fire<=host_fire;source_last_X_fire<=X_host_fire;
 if(host_fire)source_favor_X<=1;if(X_host_fire)source_favor_X<=0;
 if(dut.kwt_rst_n && sp_active)begin
  if(host_fire)begin
   if(shared_load_addr==32'ha007f000)begin
    if(sp_state!=2 || sp_sent!=0)$fatal(1,"publication command ownership");
    sp_sent<=1;
   end else begin
    sp_linear=int'((shared_load_addr-(32'ha0000000+32'(sp_slot*65536)))>>5);
    if(sp_state!=0 || sp_linear<0 || sp_linear>=1808 || sp_written[sp_linear])$fatal(1,"source rewrote parameter beat");
    sp_written[sp_linear]<=1;sp_sent<=sp_sent+1;
   end
  end
  if(X_host_fire)begin
   if(!sp_activation || sp_X_sent>=792 || sp_X_written[sp_X_sent])$fatal(1,"source rewrote X beat");
   sp_X_written[sp_X_sent]<=1;sp_X_sent<=sp_X_sent+1;
  end
  case(sp_state)
   0:if(sp_sent==sp_length(sp_piece))sp_state<=1;
   1:if(W_host_ack-sp_ack_base==sp_length(sp_piece))begin
    sp_next_flags=sp_flags;sp_next_q=sp_tiles[0];sp_next_k=sp_tiles[1];sp_next_v=sp_tiles[2];
    if(sp_piece<32)begin
     if(sp_piece%2==0)begin sp_next_q=sp_next_q+1;sp_next_flags[1]=1;end
     else begin sp_next_k=sp_next_k+1;sp_next_flags[2]=1;end
    end else if(sp_piece<48)begin sp_next_v=sp_next_v+1;sp_next_flags[3]=1;end
    else sp_next_flags[sp_dependency(sp_piece)]=1;
    sp_flags<=sp_next_flags;sp_tiles[0]<=sp_next_q;sp_tiles[1]<=sp_next_k;sp_tiles[2]<=sp_next_v;
    sp_publication<=sp_directory(sp_next_flags,sp_next_q,sp_next_k,sp_next_v);
    sp_sent<=0;sp_pub_ack_base<=W_host_ack;sp_state<=2;
   end
   2:if(sp_sent==1)sp_state<=3;
   3:if(W_host_ack==sp_pub_ack_base+1)begin
    sp_publications<=sp_publications+1;
    if(sp_publication[102:96]>0 && sp_publication[33] && sp_publication[34])sp_ready<=1;
    if(sp_piece==55)begin
     if(sp_publication[102:96]==99)begin sp_done<=1;sp_state<=5;end
     else sp_state<=4;
    end else begin sp_piece<=sp_piece+1;sp_sent<=0;sp_ack_base<=W_host_ack;sp_state<=0;end
   end
   4:if(sp_X_rows()==99)begin
    sp_extra<=1;sp_publication<=sp_directory(sp_flags,sp_tiles[0],sp_tiles[1],sp_tiles[2]);
    sp_sent<=0;sp_pub_ack_base<=W_host_ack;sp_state<=2;
   end
   default:;
  endcase
 end
end
task load_parallel_sources(input integer layer_number,slot,job,input bit activation);
 begin
  // The single directory may change epochs only after its previous consumer
  // has cached every dependency and finished all projection-source polling.
  if(job>0 && completions<job)wait(dut.u_kwt_engine.compute.layer.prefetch.state==6 || completions>=job);
  @(negedge dut.kwt_clk);sp_active=1;sp_done=0;sp_ready=0;sp_activation=activation;sp_extra=0;
  sp_layer=layer_number;sp_slot=slot;sp_job=job;sp_state=0;sp_piece=0;sp_sent=0;sp_X_sent=0;
  sp_ack_base=W_host_ack;sp_X_ack_base=X_host_ack;sp_publications=0;sp_flags=0;sp_publication=0;sp_written=0;sp_X_written=0;
  for(integer p=0;p<3;p=p+1)sp_tiles[p]=0;
  fork
   begin wait(sp_ready);repeat(seed%5)@(negedge dut.kwt_clk);host_control(0,18'h3fff0,job+1,host_value);end
   begin wait(sp_done);end
  join
  if(!(&sp_written) || (activation && (!(&sp_X_written) || X_host_ack-sp_X_ack_base!=792)) || sp_publications!=(sp_extra?57:56))$fatal(1,"source publication work closure");
  $display("AP_SOURCE_PUBLICATION job=%0d publications=%0d extra_X_commit=%0d final_X_rows=%0d WQ_tiles=%0d WK_tiles=%0d WV_tiles=%0d",job,sp_publications,sp_extra,sp_publication[102:96],sp_tiles[0],sp_tiles[1],sp_tiles[2]);$fflush();
  @(negedge dut.kwt_clk);sp_active=0;
 end
endtask
// Independent source and AI requests must stay inside acknowledged prefixes.
always @(posedge dut.kwt_clk)if(dut.kwt_rst_n)begin
 source_accept_bytes=(host_fire?32:0)+(X_host_fire?32:0);
 if(source_accept_bytes>source_peak_bytes)source_peak_bytes=source_accept_bytes;
 if(!source_dual_burst && source_accept_bytes>32)$fatal(1,"primary source exceeded strict32B per clock");
 if(submissions==1 && dut.u_kwt_engine.compute.layer.busy && dut.u_kwt_engine.compute.layer.cycles%10000==9999)begin
  $display("AP_SOURCE_PROGRESS cycle=%0d source_state=%0d piece=%0d X_host=%0d X_rows=%0d X_reads=%0d XQ=%0d layer_state=%0d prefetch_state=%0d next_op=%0d published=%h",dut.u_kwt_engine.compute.layer.cycles,sp_state,sp_piece,sp_X_sent,dut.u_kwt_engine.compute.layer.published_X_rows,dut.u_kwt_engine.compute.layer.x_quant.read_index,dut.u_kwt_engine.compute.layer.x_resident_index,dut.u_kwt_engine.compute.layer.state,dut.u_kwt_engine.compute.layer.prefetch.state,dut.u_kwt_engine.compute.layer.prefetch.next_op,dut.u_kwt_engine.compute.layer.published);$fflush();
 end
 if(host_fire && X_host_fire)source_both_accepts=source_both_accepts+1;
 if(shared_load_valid && shared_X_load_valid && dut.u_kwt_shared.bank[0]==dut.u_kwt_shared.bank[1])source_same_bank=source_same_bank+1;
 if(dut.u_kwt_engine.compute.layer.x_quant.ext_r_valid && dut.u_kwt_engine.compute.layer.x_quant.ext_r_ready &&
    dut.u_kwt_engine.compute.layer.x_quant.read_index[9:3]>=dut.u_kwt_engine.compute.layer.published_X_rows)$fatal(1,"AI read unpublished X row");
end
reg sp_W_stalled=0,sp_X_stalled=0;
reg [287:0] sp_previous_W,sp_previous_X;
always @(posedge dut.kwt_clk)if(dut.kwt_rst_n)begin
 if(sp_W_stalled && (!shared_load_valid || {shared_load_addr,shared_load_data}!==sp_previous_W))$fatal(1,"physical W source withdrew or changed an unaccepted offer");
 if(sp_X_stalled && (!shared_X_load_valid || {shared_X_load_addr,shared_X_load_data}!==sp_previous_X))$fatal(1,"physical X source withdrew or changed an unaccepted offer");
 sp_W_stalled<=shared_load_valid && !shared_load_ready;sp_X_stalled<=shared_X_load_valid && !shared_X_load_ready;
 sp_previous_W<={shared_load_addr,shared_load_data};sp_previous_X<={shared_X_load_addr,shared_X_load_data};
end
final $display("AP_SOURCE_PORTS same_cycle_X_weight_writes=%0d same_bank_demands=%0d payload_bytes=%0d publication_bytes=%0d aggregate_source_B_per_cycle=%0d source_peak_B_per_cycle=%0d capability_dual_burst=%0d response_payload_slots=8",source_both_accepts,source_same_bank,host_payload_issue*32,publication_issue*32,bw,source_peak_bytes,source_dual_burst);
