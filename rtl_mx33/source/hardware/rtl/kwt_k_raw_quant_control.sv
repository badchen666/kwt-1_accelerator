// Two FP32 rows, parity-banked 1R1W storage, two exact block quantizers.
// Quantizer 1 starts one cycle after 0; read arbitration resolves later stalls.
// The row is released after both halves' last FP32 input has been consumed.
module kwt_k_raw_quant_control(output [31:0] pair_data_hi[0:1],
 input [63:0] reused_pair_data,output reused_pair_write,output [63:0] reused_pair_wdata,
`ifdef KWT_SHARED_QUANT_POOL
`include "kwt_shared_quant_ports.svh"
`endif

 input clk,rst_n,start_valid,output start_ready,input [15:0] start_tag,input [3:0] start_op,input cancel,
 input p_valid,output p_ready,input [6:0] p_row,input [31:0] p_data[0:1],
 output [1:0] m_valid,input [1:0] m_ready,output [263:0] m_data[0:1],output [31:0] m_tag[0:1],
 output reg busy,output reg done,output reg [7:0] error
);
// Q0: one explicit 64-bit pair register; no raw Q/K SRAM or row FIFO.
// Consecutive column pairs 0..15 go to quant0, 16..31 to quant1.
// Input credit depends only on registered state; no downstream-ready bypass.
 reg [15:0] tag;reg [3:0] op;
 reg [6:0] write_row;reg [4:0] write_pair;
 reg pair_full,pair_half,pair_lane,pair_last;
 wire [31:0] pair_data[0:1];
 assign pair_data[0]=reused_pair_data[31:0];assign pair_data[1]=reused_pair_data[63:32];
 assign reused_pair_write=write_fire && child_reset;
 assign reused_pair_wdata={p_data[1],p_data[0]};
 reg [1:0] command_active;
 reg [6:0] command_row[0:1],active_row[0:1],packet_row[0:1],status_row[0:1];
 reg [8:0] outputs,statuses;
 wire child_reset=rst_n && busy && !cancel;
 wire [1:0] command_valid,command_ready,scalar_valid,scalar_ready,scalar_last;
 wire [31:0] command_tag[0:1],scalar_data[0:1],packet_tag[0:1],status_tag[0:1];
 wire [1:0] packet_valid,status_valid,status_code[0:1];
 wire [263:0] packet_data[0:1];
 wire write_fire=p_valid && p_ready;
 wire scalar_fire=|(scalar_valid & scalar_ready);
 wire [1:0] last_pop=scalar_valid & scalar_ready & scalar_last;
 assign start_ready=!busy;
 assign p_ready=child_reset && write_row<99 && p_row==write_row && !pair_full &&
                command_active[write_pair[4]] && active_row[write_pair[4]]==write_row;
`ifdef KWT_SHARED_QUANT_POOL
 assign shared_reset_n=child_reset;
 assign shared_status_ready=2'b11;
`endif
 generate for(genvar l=0;l<2;l=l+1)begin: direct_lanes
  localparam LANE_BIT=(l!=0);
  assign command_valid[l]=child_reset && !command_active[l] && command_row[l]<99;
  assign command_tag[l]={tag,4'h2,op,command_row[l],1'(LANE_BIT)};
  assign scalar_valid[l]=child_reset && pair_full && pair_lane==LANE_BIT;
  assign scalar_data[l]=pair_data[0];assign pair_data_hi[l]=pair_data[1];
  assign scalar_last[l]=pair_last;
  assign m_valid[l]=child_reset && packet_valid[l];
  assign m_data[l]=packet_data[l];assign m_tag[l]=packet_tag[l];
`ifdef KWT_SHARED_QUANT_POOL
  assign shared_cmd_valid[l]=command_valid[l];assign command_ready[l]=shared_cmd_ready[l];
  assign shared_cmd_length[l]=32;assign shared_cmd_tag[l]=command_tag[l];
  assign shared_s_valid[l]=scalar_valid[l];assign scalar_ready[l]=shared_s_ready[l];
  assign shared_s_data[l]=scalar_data[l];assign shared_s_data_hi[l]=0;assign shared_s_last[l]=scalar_last[l];
  assign packet_valid[l]=shared_m_valid[l];assign packet_data[l]=shared_m_data[l];assign packet_tag[l]=shared_m_tag[l];
  assign shared_m_ready[l]=m_ready[l] && child_reset;
  assign status_valid[l]=shared_status_valid[l];assign status_code[l]=shared_status_code[l];assign status_tag[l]=shared_status_tag[l];
`else
  kwt_quant_block quant(.clk(clk),.rst_n(child_reset),.cmd_valid(command_valid[l]),.cmd_ready(command_ready[l]),
   .cmd_length(6'd32),.cmd_tag(command_tag[l]),
   .s_valid(scalar_valid[l]),.s_ready(scalar_ready[l]),.s_data(scalar_data[l]),.s_last(scalar_last[l]),
   .m_valid(packet_valid[l]),.m_ready(m_ready[l] && child_reset),.m_data(packet_data[l]),.m_tag(packet_tag[l]),
   .status_valid(status_valid[l]),.status_ready(1'b1),.status_code(status_code[l]),.status_tag(status_tag[l]));
`endif
  always @(posedge clk)begin
   if(!child_reset)begin command_active[l]<=0;command_row[l]<=0;active_row[l]<=0;packet_row[l]<=0;status_row[l]<=0;end
   else begin
    if(command_valid[l] && command_ready[l])begin
     command_active[l]<=1;active_row[l]<=command_row[l];command_row[l]<=command_row[l]+1'b1;
    end
    if(last_pop[l])command_active[l]<=0;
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
  if(!rst_n)begin
   busy<=0;done<=0;error<=0;tag<=0;op<=0;write_row<=0;write_pair<=0;
   pair_full<=0;pair_half<=0;pair_lane<=0;pair_last<=0;outputs<=0;statuses<=0;
  end else begin
   done<=0;
   if(start_valid && start_ready)begin
    busy<=1;done<=0;error<=0;tag<=start_tag;op<=start_op;write_row<=0;write_pair<=0;
    pair_full<=0;pair_half<=0;pair_lane<=0;pair_last<=0;outputs<=0;statuses<=0;
   end else if(busy)begin
    if(write_fire)begin
     pair_full<=1;pair_half<=0;pair_lane<=write_pair[4];pair_last<=write_pair[3:0]==15;
     
     if(write_pair==31)begin write_pair<=0;write_row<=write_row+1'b1;end
     else write_pair<=write_pair+1'b1;
    end
    if(scalar_fire)begin
     pair_full<=0;pair_half<=0;
    end
    outputs<=outputs+(m_valid[0] && m_ready[0])+(m_valid[1] && m_ready[1]);
    statuses<=statuses+status_valid[0]+status_valid[1];
    if(write_row==99 && !pair_full && command_active==0 && outputs==198 && statuses==198)begin busy<=0;done<=1;end
    if(cancel || (p_valid && p_row!=write_row) || bad_status || bad_packet)begin
     busy<=0;done<=1;pair_full<=0;pair_half<=0;error<=cancel?8:7;
    end
   end
  end
 end
`ifndef SYNTHESIS
 always @(posedge clk)if(child_reset)begin
  if(outputs>198 || statuses>198)$fatal(1,"Q0 packet/status count overflow");
  if(pair_full && !command_active[pair_lane])$fatal(1,"Q0 data without an accepted block command");
 end
`endif

endmodule
