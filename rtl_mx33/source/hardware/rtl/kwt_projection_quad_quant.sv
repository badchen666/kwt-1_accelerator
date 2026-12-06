// Two existing paired quantizers consume the two halves of one 64-value row.
// The 128-bit elastic hold is supplied by the existing Q64 + K64 payload bits.
module kwt_projection_quad_quant(
 output [31:0] pair_data_hi[0:1],
 input [127:0] reused_pair_data,output reused_pair_write,output [127:0] reused_pair_wdata,
`include "kwt_shared_quant_ports.svh"
 input clk,rst_n,start_valid,output start_ready,input [15:0] start_tag,input [3:0] start_op,input cancel,
 input p_valid,output p_ready,input [6:0] p_row,input [31:0] p_data[0:3],
 output [1:0] m_valid,input [1:0] m_ready,output [263:0] m_data[0:1],output [31:0] m_tag[0:1],
 output reg busy,output reg done,output reg [7:0] error
);
 reg [15:0] tag;reg [3:0] op;
 reg [6:0] write_row;reg [3:0] write_quad;
 reg pair_full,pair_last;reg [1:0] taken,command_active;
 reg [6:0] command_row[0:1],active_row[0:1],packet_row[0:1],status_row[0:1];
 reg [8:0] outputs,statuses;
 wire child_reset=rst_n && busy && !cancel;
 wire [1:0] command_valid,command_ready,scalar_valid,scalar_ready,scalar_last;
 wire [31:0] command_tag[0:1],packet_tag[0:1],status_tag[0:1];
 wire [1:0] packet_valid,status_valid,status_code[0:1];
 wire [263:0] packet_data[0:1];
 wire [1:0] scalar_fire=scalar_valid & scalar_ready;
 wire all_taken=&(taken | scalar_fire);
 wire pop=pair_full && all_taken;
 wire write_fire=p_valid && p_ready;
 assign reused_pair_write=write_fire;
 assign reused_pair_wdata={p_data[3],p_data[2],p_data[1],p_data[0]};
 assign start_ready=!busy;
 assign p_ready=child_reset && write_row<99 && p_row==write_row && (!pair_full || pop) &&
                (&command_active) && active_row[0]==write_row && active_row[1]==write_row;
 assign shared_reset_n=child_reset;
 assign shared_status_ready=2'b11;
 generate for(genvar l=0;l<2;l=l+1)begin: lanes
  assign command_valid[l]=child_reset && !command_active[l] && command_row[l]<99;
  assign command_tag[l]={tag,4'h2,op,command_row[l],1'(l)};
  assign scalar_valid[l]=child_reset && pair_full && !taken[l];
  assign scalar_last[l]=pair_last;
  assign pair_data_hi[l]=reused_pair_data[l*64+32+:32];
  assign shared_cmd_valid[l]=command_valid[l];assign command_ready[l]=shared_cmd_ready[l];
  assign shared_cmd_length[l]=32;assign shared_cmd_tag[l]=command_tag[l];
  assign shared_s_valid[l]=scalar_valid[l];assign scalar_ready[l]=shared_s_ready[l];
  assign shared_s_data[l]=reused_pair_data[l*64+:32];
  assign shared_s_data_hi[l]=pair_data_hi[l];assign shared_s_last[l]=scalar_last[l];
  assign packet_valid[l]=shared_m_valid[l];assign packet_data[l]=shared_m_data[l];assign packet_tag[l]=shared_m_tag[l];
  assign shared_m_ready[l]=m_ready[l] && child_reset;
  assign status_valid[l]=shared_status_valid[l];assign status_code[l]=shared_status_code[l];assign status_tag[l]=shared_status_tag[l];
  assign m_valid[l]=child_reset && packet_valid[l];assign m_data[l]=packet_data[l];assign m_tag[l]=packet_tag[l];
  always @(posedge clk)begin
   if(!child_reset)begin command_active[l]<=0;command_row[l]<=0;active_row[l]<=0;packet_row[l]<=0;status_row[l]<=0;end
   else begin
    if(command_valid[l] && command_ready[l])begin command_active[l]<=1;active_row[l]<=command_row[l];command_row[l]<=command_row[l]+1'b1;end
    if(scalar_fire[l] && pair_last)command_active[l]<=0;
    if(m_valid[l] && m_ready[l])packet_row[l]<=packet_row[l]+1'b1;
    if(status_valid[l])status_row[l]<=status_row[l]+1'b1;
   end
  end
 end endgenerate
 wire bad_status=(status_valid[0] && (status_code[0]!=0 || status_tag[0]!={tag,4'h2,op,status_row[0],1'b0})) ||
                 (status_valid[1] && (status_code[1]!=0 || status_tag[1]!={tag,4'h2,op,status_row[1],1'b1}));
 wire bad_packet=(m_valid[0] && m_ready[0] && m_tag[0]!={tag,4'h2,op,packet_row[0],1'b0}) ||
                 (m_valid[1] && m_ready[1] && m_tag[1]!={tag,4'h2,op,packet_row[1],1'b1});
 always @(posedge clk)begin
  if(!rst_n)begin busy<=0;done<=0;error<=0;tag<=0;op<=0;write_row<=0;write_quad<=0;
   pair_full<=0;pair_last<=0;taken<=0;outputs<=0;statuses<=0;end
  else begin
   done<=0;
   if(start_valid && start_ready)begin busy<=1;error<=0;tag<=start_tag;op<=start_op;write_row<=0;write_quad<=0;
    pair_full<=0;pair_last<=0;taken<=0;outputs<=0;statuses<=0;end
   else if(busy)begin
    if(pair_full)taken<=taken | scalar_fire;
    if(pop)begin pair_full<=0;taken<=0;end
    if(write_fire)begin pair_full<=1;taken<=0;pair_last<=write_quad==15;
     if(write_quad==15)begin write_quad<=0;write_row<=write_row+1'b1;end else write_quad<=write_quad+1'b1;end
    outputs<=outputs+(m_valid[0] && m_ready[0])+(m_valid[1] && m_ready[1]);
    statuses<=statuses+status_valid[0]+status_valid[1];
    if(write_row==99 && !pair_full && command_active==0 && outputs==198 && statuses==198)begin busy<=0;done<=1;end
    if(cancel || (p_valid && p_row!=write_row) || bad_status || bad_packet)begin busy<=0;done<=1;pair_full<=0;taken<=0;error<=cancel?8:7;end
   end
  end
 end
`ifndef SYNTHESIS
 always @(posedge clk)if(child_reset)begin
  if(outputs>198 || statuses>198)$fatal(1,"quad quant packet/status overflow");
  if(pair_full && ((scalar_valid & ~command_active)!=0))$fatal(1,"quad quant payload without command");
 end
`endif
endmodule
