// Simulation-only transaction/work/timestamp witnesses for the eight-bank top.
`define APE dut.u_kwt_engine.compute.layer
integer ape_dots[1:8],ape_blocks[1:8],ape_results[1:8];
integer ape_first_xq,ape_first_tile,ape_first_q,ape_first_k,ape_first_qk,ape_first_score,ape_first_p,ape_first_p_row,ape_first_v,ape_first_c,ape_last_c,ape_final_y_ack;
integer ape_xq,ape_q,ape_k,ape_v,ape_weight,ape_a_reads,ape_commits,ape_ff_tiles;
// One compact, complete per-core timeline per12-layer sequence. Computation
// occupancy counts accepted dots through result production, independently of
// input bubbles and completed results waiting for their consumer.
generate for(genvar trace_core=0;trace_core<4;trace_core=trace_core+1)begin: ape_core_timeline
 integer inflight=0,begin_cycle=0,last_cycle=-1;
 integer roi_observed=0,roi_input=0,roi_computing=0,roi_bank_wait=0,roi_result_wait=0;
 integer observed_cycles=0,input_cycles=0,computing_cycles=0,empty_cycles=0,bank_wait_cycles=0,result_wait_cycles=0;
 integer sample_state,previous_state=-1;
 wire accepted=`APE.matrix.cores[trace_core].active_core.dot.accept;
 wire first_block=`APE.matrix.cores[trace_core].active_core.dot.start;
 wire produced=`APE.matrix.cores[trace_core].active_core.dot.result_valid;
 always @(posedge dut.kwt_clk)if(dut.kwt_rst_n)begin
  if(`APE.start_valid && `APE.start_ready)begin
   inflight=0;begin_cycle=0;last_cycle=-1;previous_state=-1;
   observed_cycles=0;input_cycles=0;computing_cycles=0;empty_cycles=0;bank_wait_cycles=0;result_wait_cycles=0;
  end
  if(`APE.busy)begin
   sample_state=(accepted?1:0) | ((inflight!=0 || first_block)?2:0) |
    (`APE.matrix.physical_valid[trace_core]?4:0) |
    ((`APE.matrix.physical_pending[trace_core] && !`APE.matrix.physical_accept[trace_core])?8:0) |
    ((`APE.matrix.physical_valid[trace_core] && !`APE.matrix.physical_ready[trace_core])?16:0);
   observed_cycles=observed_cycles+1;
   if(sample_state&1)input_cycles=input_cycles+1;
   if(sample_state&2)computing_cycles=computing_cycles+1;else empty_cycles=empty_cycles+1;
   if(sample_state&8)bank_wait_cycles=bank_wait_cycles+1;
   if(sample_state&16)result_wait_cycles=result_wait_cycles+1;
   if(submissions<=2 && sample_state!=previous_state)begin
    if(previous_state>=0)$display("AP_CORE_INTERVAL job=%0d core=%0d begin=%0d end=%0d state=%0d",submissions-1,trace_core,begin_cycle,`APE.cycles,previous_state);
    begin_cycle=int'(`APE.cycles);previous_state=sample_state;
   end
   last_cycle=int'(`APE.cycles);
  end

  if(first_load>=0 && cycle>first_load && (cold_last<0 || cycle<=cold_last))begin
   roi_observed=roi_observed+1;
   if(`APE.busy && (sample_state&1))roi_input=roi_input+1;
   if(`APE.busy && (sample_state&2))roi_computing=roi_computing+1;
   if(`APE.busy && (sample_state&8))roi_bank_wait=roi_bank_wait+1;
   if(`APE.busy && (sample_state&16))roi_result_wait=roi_result_wait+1;
  end
  case({first_block,produced})
   2'b10:inflight=inflight+1;
   2'b01:inflight=inflight-1;
   default:;
  endcase
  if(inflight<0)$fatal(1,"timeline LLMT production before dot acceptance");
  if(`APE.done && `APE.error==0)begin
   if(previous_state>=0)$display("AP_CORE_INTERVAL job=%0d core=%0d begin=%0d end=%0d state=%0d",submissions-1,trace_core,begin_cycle,last_cycle+1,previous_state);
   if(inflight!=0)$fatal(1,"timeline LLMT not drained");
   $display("AP_CORE_TOTAL job=%0d core=%0d observed=%0d input_accept=%0d computing=%0d no_computation=%0d bank_wait=%0d result_wait=%0d",submissions-1,trace_core,observed_cycles,input_cycles,computing_cycles,empty_cycles,bank_wait_cycles,result_wait_cycles);
   previous_state=-1;
  end
 end
 final $display("RCC_ROI_CORE core=%0d observed=%0d input_accept=%0d computing=%0d no_computation=%0d bank_wait=%0d result_wait=%0d",trace_core,roi_observed,roi_input,roi_computing,roi_observed-roi_computing,roi_bank_wait,roi_result_wait);
end endgenerate
reg [3:0] ape_v_blocks[0:63];
always @(posedge dut.kwt_clk)if(dut.kwt_rst_n)begin
 if(`APE.start_valid && `APE.start_ready)begin
  for(integer op=1;op<=8;op=op+1)begin ape_dots[op]=0;ape_blocks[op]=0;ape_results[op]=0;end
  for(integer col=0;col<64;col=col+1)ape_v_blocks[col]=0;
  ape_first_xq=-1;ape_first_tile=-1;ape_first_q=-1;ape_first_k=-1;ape_first_qk=-1;ape_first_score=-1;ape_first_p=-1;ape_first_p_row=-1;ape_first_v=-1;ape_first_c=-1;ape_last_c=-1;ape_final_y_ack=-1;
  ape_xq=0;ape_q=0;ape_k=0;ape_v=0;ape_weight=0;ape_a_reads=0;ape_commits=0;ape_ff_tiles=0;
 end
 if(`APE.x_resident_valid && `APE.x_resident_ready)begin ape_xq=ape_xq+1;if(ape_first_xq<0)ape_first_xq=int'(`APE.cycles);end
 if(ape_first_tile<0 && `APE.projection_tiles_valid[0])ape_first_tile=int'(`APE.cycles);
 if(`APE.owner_p && `APE.pb_valid && `APE.pb_ready)begin
  if(`APE.preparation.op==1)ape_q=ape_q+1;
  if(`APE.preparation.op==2)ape_k=ape_k+1;
  if(`APE.preparation.op==3)begin
   integer col,block_number;
   col=int'(`APE.preparation.v_packet_tag[`APE.preparation.v_select][13:8]);
   block_number=int'(`APE.preparation.v_packet_tag[`APE.preparation.v_select][15:14]);
   ape_v_blocks[col][block_number]=1;ape_v=ape_v+1;
   if(ape_first_v<0 && ape_v_blocks[col]==15)ape_first_v=int'(`APE.cycles);
  end
 end
 if(`APE.k_b_valid && `APE.k_b_ready)ape_k=ape_k+1;
 if(`APE.backend_weight_block)ape_weight=ape_weight+1;
 if(`APE.main.read_backend_fire)ape_a_reads=ape_a_reads+1;
 if(`APE.main.ff_run && (`APE.main.ff_raw_rows_retired==(`APE.main.ff_group_end-`APE.main.ff_group_base)) && `APE.main.ff_inputs_done && `APE.main.ff_tile_last)ape_commits=ape_commits+1;
 if(`APE.main.ff_restart)ape_ff_tiles=ape_ff_tiles+1;
 for(integer g=0;g<5;g=g+1)if(`APE.matrix.accept_pending[g])begin
  integer op;op=int'(`APE.matrix.group_op[g]);
  if(op>=1 && op<=8)begin
   ape_blocks[op]=ape_blocks[op]+$countones(`APE.matrix.pending_mask[g]);
   if(`APE.matrix.group_last_block[g])ape_dots[op]=ape_dots[op]+$countones(`APE.matrix.pending_mask[g]);
   if(op==1 && ape_first_q<0)ape_first_q=int'(`APE.cycles);
   if(op==2 && ape_first_k<0)ape_first_k=int'(`APE.cycles);
   if(op==4 && ape_first_qk<0)ape_first_qk=int'(`APE.cycles);
  end
 end
 for(integer core=0;core<8;core=core+1)if(`APE.matrix.physical_valid[core] && `APE.matrix.physical_ready[core])begin
  integer op;op=int'(`APE.matrix.physical_tag[core][19:16]);
  if(op>=1 && op<=8)ape_results[op]=ape_results[op]+1;
  if(op==5)begin if(ape_first_c<0)ape_first_c=int'(`APE.cycles);ape_last_c=int'(`APE.cycles);end
 end
 if(ape_first_score<0 && `APE.main.score.score_valid)ape_first_score=int'(`APE.cycles);
 if(ape_first_p<0 && `APE.main.p_packet_valid)ape_first_p=int'(`APE.cycles);
 if(ape_first_p_row<0 && `APE.main.p_packet_valid && `APE.main.p_packet_block==3)ape_first_p_row=int'(`APE.cycles);
 if(`APE.cwrspv[3] && `APE.main.write_acked==791)ape_final_y_ack=int'(`APE.cycles);
 if(`APE.done && `APE.error==0)begin
  for(integer op=1;op<=8;op=op+1)begin
   integer expected_dots,expected_blocks;
   expected_dots=op==4?9801:op==7?25344:6336;
   expected_blocks=expected_dots*(op==5?4:op==8?8:2);
   if(ape_dots[op]!=expected_dots || ape_blocks[op]!=expected_blocks || ape_results[op]!=expected_dots)$fatal(1,"eight-bank work closure op=%0d dots=%0d blocks=%0d results=%0d",op,ape_dots[op],ape_blocks[op],ape_results[op]);
  end
  if(ape_xq!=198 || ape_q!=198 || ape_k!=198 || ape_v!=256 || ape_weight!=4992 || ape_a_reads!=(1782+int'(`APE.main.pc_read)) || ape_commits!=11 || ape_ff_tiles!=44)$fatal(1,"eight-bank transport/group closure");
  $display("AP_EIGHT_METRICS first_XQ=%0d first_weight_tile=%0d first_Q_input=%0d first_K_input=%0d first_QK_input=%0d first_complete_score=%0d first_P_block=%0d first_P_row=%0d first_complete_V_column=%0d first_C=%0d last_C=%0d final_Y_ack=%0d total=%0d backend_weight_blocks=%0d A_reads=%0d group_commits=%0d FF1_tiles=%0d",ape_first_xq,ape_first_tile,ape_first_q,ape_first_k,ape_first_qk,ape_first_score,ape_first_p,ape_first_p_row,ape_first_v,ape_first_c,ape_last_c,ape_final_y_ack,`APE.cycles,ape_weight,ape_a_reads,ape_commits,ape_ff_tiles);
 end
end
`undef APE
