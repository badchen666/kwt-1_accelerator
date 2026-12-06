`timescale 1ns/1ps
module tb_module_trace;
tb_soc_steps t();
integer event_file;
initial begin event_file=$fopen("module_events.csv","w");$fwrite(event_file,"cycle,layer,event,row,column\n");end
final $fclose(event_file);
task ev(input string name,input integer row,input integer col);
 $fwrite(event_file,"%0d,%0d,%s,%0d,%0d\n",t.cycle,t.submissions-1,name,row,col);
endtask
always @(posedge t.dut.kwt_clk) if(t.dut.u_kwt_engine.compute.layer.reset_clients)begin
 if(t.dut.u_kwt_engine.compute.layer.owner_p && t.dut.u_kwt_engine.compute.layer.pc_valid && t.dut.u_kwt_engine.compute.layer.pc_ready)ev($sformatf("projection_cmd_%0d",t.dut.u_kwt_engine.compute.layer.pc_op),t.dut.u_kwt_engine.compute.layer.pc_row,0);
 if(t.dut.u_kwt_engine.compute.layer.phase_b_active && !t.dut.u_kwt_engine.compute.layer.owner_p)for(integer q=0;q<4;q++)begin
  if(t.dut.u_kwt_engine.compute.layer.pool_cmd_valid[q] && t.dut.u_kwt_engine.compute.layer.pool_cmd_ready[q])ev($sformatf("quant%0d_cmd",q),t.dut.u_kwt_engine.compute.layer.pool_cmd_tag[q][15:9],t.dut.u_kwt_engine.compute.layer.pool_cmd_tag[q][3:1]);
  if(t.dut.u_kwt_engine.compute.layer.pool_m_valid[q] && t.dut.u_kwt_engine.compute.layer.pool_m_ready[q])ev($sformatf("quant%0d_out",q),t.dut.u_kwt_engine.compute.layer.pool_m_tag[q][15:9],t.dut.u_kwt_engine.compute.layer.pool_m_tag[q][3:1]);
 end
 if(t.dut.u_kwt_engine.compute.layer.main.ffn.raw_valid && t.dut.u_kwt_engine.compute.layer.main.ffn.raw_ready && (t.dut.u_kwt_engine.compute.layer.main.ffn.raw_column==0 || t.dut.u_kwt_engine.compute.layer.main.ffn.raw_column==254))ev("FFN_bias_input",t.dut.u_kwt_engine.compute.layer.main.ffn.raw_row,t.dut.u_kwt_engine.compute.layer.main.ffn.raw_column);
 if(t.dut.u_kwt_engine.compute.layer.main.ffn.add_valid[0] && t.dut.u_kwt_engine.compute.layer.main.ffn.add_m_ready[0] && (t.dut.u_kwt_engine.compute.layer.main.ffn.add_tag[0][8:1]==0 || t.dut.u_kwt_engine.compute.layer.main.ffn.add_tag[0][8:1]==254))ev("FFN_bias_output",t.dut.u_kwt_engine.compute.layer.main.ffn.add_tag[0][15:9],t.dut.u_kwt_engine.compute.layer.main.ffn.add_tag[0][8:1]);
 for(integer g=0;g<5;g++)if(t.dut.u_kwt_engine.compute.layer.main.matrix_cmd_valid[g] && t.dut.u_kwt_engine.compute.layer.main.matrix_cmd_ready[g])
  ev($sformatf("cmd_%0d",g),t.dut.u_kwt_engine.compute.layer.main.matrix_cmd_row[g],0);
 for(integer c=0;c<16;c++)if(t.dut.u_kwt_engine.compute.layer.matrix_valid[c] && t.dut.u_kwt_engine.compute.layer.matrix.m_ready[c])begin
  if(t.dut.u_kwt_engine.compute.layer.matrix_tag[c][8:1]==0 || t.dut.u_kwt_engine.compute.layer.matrix_tag[c][8:1]==(t.dut.u_kwt_engine.compute.layer.matrix_tag[c][19:16]==4?98:t.dut.u_kwt_engine.compute.layer.matrix_tag[c][19:16]==7?255:63))
   ev($sformatf("matrix_out_%0d",t.dut.u_kwt_engine.compute.layer.matrix_tag[c][19:16]),t.dut.u_kwt_engine.compute.layer.matrix_tag[c][15:9],t.dut.u_kwt_engine.compute.layer.matrix_tag[c][8:1]);
 end
 if(t.dut.u_kwt_engine.compute.layer.main.score.command && t.dut.u_kwt_engine.compute.layer.main.score.sm_cmd_ready) ev("softmax_cmd",t.dut.u_kwt_engine.compute.layer.main.score.command_row,0);
 if(t.dut.u_kwt_engine.compute.layer.main.p_packet_valid && t.dut.u_kwt_engine.compute.layer.main.p_packet_ready) ev("P_packet",t.dut.u_kwt_engine.compute.layer.main.p_packet_row,t.dut.u_kwt_engine.compute.layer.main.p_packet_block);
 if(t.dut.u_kwt_engine.compute.layer.main.ffn.g_fire && (t.dut.u_kwt_engine.compute.layer.main.ffn.g_column==0 || t.dut.u_kwt_engine.compute.layer.main.ffn.g_column==254))ev("gelu_out",t.dut.u_kwt_engine.compute.layer.main.ffn.g_row,t.dut.u_kwt_engine.compute.layer.main.ffn.g_column);
 if(t.dut.u_kwt_engine.compute.layer.main.w_valid && t.dut.u_kwt_engine.compute.layer.main.w_ready)ev("Y_write",t.dut.u_kwt_engine.compute.layer.main.w_tag>>3,t.dut.u_kwt_engine.compute.layer.main.w_tag[2:0]);
 if(t.dut.u_kwt_engine.compute.layer.main.w_rsp_valid)ev("Y_ack",t.dut.u_kwt_engine.compute.layer.main.w_rsp_tag>>3,t.dut.u_kwt_engine.compute.layer.main.w_rsp_tag[2:0]);
end
always @(posedge t.dut.kwt_clk)if(t.dut.u_kwt_engine.compute.layer.reset_clients && t.dut.u_kwt_engine.compute.layer.phase_b_active)begin
 if(t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.ln_command && t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.ln_cmd_ready)ev("LN1_cmd",t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.ln_command_row,0);
 if(t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.adder_input_valid && t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.adder_ready && (t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.adder_input_tag[8:1]==0 || t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.adder_input_tag[8:1]==63))ev(t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.choose_residual?"RES1_in":"BIAS1_in",t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.adder_input_tag[15:9],t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.adder_input_tag[8:1]);
 if(t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.adder_valid && t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.adder_output_ready && (t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.adder_tag[8:1]==0 || t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.adder_tag[8:1]==63))ev(t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.adder_tag[0]?"RES1_out":"BIAS1_out",t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.adder_tag[15:9],t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.adder_tag[8:1]);
 if(t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.m_valid && t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.m_ready && (t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.m_column==0 || t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.m_last))ev("LN1_out",t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.m_tag[15:9],t.dut.u_kwt_engine.compute.layer.main.residual_paths[0].path.m_column);
end
always @(posedge t.dut.kwt_clk)if(t.dut.u_kwt_engine.compute.layer.reset_clients && t.dut.u_kwt_engine.compute.layer.phase_b_active)begin
 if(t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.ln_command && t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.ln_cmd_ready)ev("LN2_cmd",t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.ln_command_row,0);
 if(t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.adder_input_valid && t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.adder_ready && (t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.adder_input_tag[8:1]==0 || t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.adder_input_tag[8:1]==63))ev(t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.choose_residual?"RES2_in":"BIAS2_in",t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.adder_input_tag[15:9],t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.adder_input_tag[8:1]);
 if(t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.adder_valid && t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.adder_output_ready && (t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.adder_tag[8:1]==0 || t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.adder_tag[8:1]==63))ev(t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.adder_tag[0]?"RES2_out":"BIAS2_out",t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.adder_tag[15:9],t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.adder_tag[8:1]);
 if(t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.m_valid && t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.m_ready && (t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.m_column==0 || t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.m_last))ev("LN2_out",t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.m_tag[15:9],t.dut.u_kwt_engine.compute.layer.main.residual_paths[1].path.m_column);
end

always @(posedge t.dut.kwt_clk) if(t.dut.u_kwt_engine.compute.layer.reset_clients) begin
 for(integer q=0;q<4;q++)begin
  if((t.dut.u_kwt_engine.compute.layer.owner_x || t.dut.u_kwt_engine.compute.layer.owner_p) && t.dut.u_kwt_engine.compute.layer.pool_cmd_valid[q] && t.dut.u_kwt_engine.compute.layer.pool_cmd_ready[q])
   ev(t.dut.u_kwt_engine.compute.layer.owner_x?"X_quant_cmd":$sformatf("projection_quant_%0d_cmd",t.dut.u_kwt_engine.compute.layer.projection),t.dut.u_kwt_engine.compute.layer.pool_cmd_tag[q][15:9],t.dut.u_kwt_engine.compute.layer.pool_cmd_tag[q][3:1]);
  if((t.dut.u_kwt_engine.compute.layer.owner_x || t.dut.u_kwt_engine.compute.layer.owner_p) && t.dut.u_kwt_engine.compute.layer.pool_m_valid[q] && t.dut.u_kwt_engine.compute.layer.pool_m_ready[q])
   ev(t.dut.u_kwt_engine.compute.layer.owner_x?"X_quant_out":$sformatf("projection_quant_%0d_out",t.dut.u_kwt_engine.compute.layer.projection),t.dut.u_kwt_engine.compute.layer.pool_m_tag[q][15:9],t.dut.u_kwt_engine.compute.layer.pool_m_tag[q][3:1]);
 end
end
endmodule
