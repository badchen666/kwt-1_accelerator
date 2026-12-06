// Two FP32 rows, parity-banked 1R1W storage, two exact block quantizers.
// Quantizer 1 starts one cycle after 0; read arbitration resolves later stalls.
// The row is released after both halves' last FP32 input has been consumed.
module kwt_raw_quant_rows(
`ifdef KWT_SHARED_QUANT_POOL
`include "kwt_shared_quant_ports.svh"
`endif

 input clk,rst_n,start_valid,output start_ready,input [15:0] start_tag,input [3:0] start_op,input cancel,
 input p_valid,output p_ready,input [6:0] p_row,input [31:0] p_data[0:1],
 output [1:0] m_valid,input [1:0] m_ready,output [263:0] m_data[0:1],output [31:0] m_tag[0:1],
 output reg busy,output reg done,output reg [7:0] error
);
`ifdef KWT_Q0
`include "kwt_q0_direct.svh"
`else
 reg [15:0] tag;reg [3:0] op;
 reg [6:0] write_row,owner_row[0:1];reg [4:0] write_pair;
 reg [1:0] row_busy,row_full,read_done[0:1];
 reg [8:0] outputs,statuses;
 wire child_reset=rst_n && busy && !cancel;
`ifdef KWT_SHARED_QUANT_POOL
 assign shared_reset_n=child_reset;
 assign shared_status_ready=2'b11;
`endif
 assign start_ready=!busy;
 assign p_ready=busy && write_row<99 && p_row==write_row &&
                (!row_busy[write_row[0]] || (write_pair!=0 && owner_row[write_row[0]]==write_row));
 wire write_fire=p_valid && p_ready;
 wire [1:0] read_request,read_bank,read_grant,last_pop,q_status_valid;
 wire [5:0] read_address[0:1];
 wire [31:0] raw_data[0:1];wire [1:0] q_status_code[0:1];
 wire [6:0] active_row[0:1],next_row[0:1];
 reg favor_lane1;
 wire conflict=(&read_request) && read_bank[0]==read_bank[1];
 assign read_grant[0]=read_request[0] && (!conflict || !favor_lane1);
 assign read_grant[1]=read_request[1] && (!conflict || favor_lane1);
 generate for(genvar b=0;b<2;b=b+1)begin: parity_banks
  localparam BANK_BIT=(b!=0);
  wire lane0=read_grant[0] && read_bank[0]==BANK_BIT;
  wire lane1=read_grant[1] && read_bank[1]==BANK_BIT;
  pipeline_sram_1r1w #(.WIDTH(32),.DEPTH(64),.ADDR_W(6),.DUAL_PORT(1)) storage(
   .clk(clk),.read_en(lane0 || lane1),.read_address(lane0?read_address[0]:read_address[1]),.read_data(raw_data[b]),
   .write_en(child_reset && write_fire),.write_address({write_row[0],write_pair}),.write_data(p_data[b]),.write_mask(32'hffffffff));
 end
 for(genvar l=0;l<2;l=l+1)begin: lanes
  localparam LANE_BIT=(l!=0);
  reg feeding;reg [6:0] command_row,current_row;reg [5:0] issue_index;
  reg [1:0] used,complete;reg head,tail,pending,pending_slot,pending_bank;
  reg [31:0] data[0:1];reg [1:0] last;
  wire q_ready,q_cmd_ready,packet_valid,status_valid;
  wire [263:0] packet_data;wire [31:0] packet_tag,status_tag;wire [1:0] status_code;
  wire input_valid=feeding && used!=0 && complete[head];
  wire pop=input_valid && q_ready;
  wire command=busy && !feeding && used==0 && command_row<99 && row_full[command_row[0]] && owner_row[command_row[0]]==command_row &&
               (!LANE_BIT || command_row<next_row[0]);
  assign next_row[l]=command_row;assign active_row[l]=current_row;
  assign read_request[l]=feeding && issue_index<32 && (used<2 || pop);
  assign read_bank[l]=issue_index[0];
  assign read_address[l]={current_row[0],1'(LANE_BIT),issue_index[4:1]};
  assign last_pop[l]=pop && last[head];
  assign m_valid[l]=busy && packet_valid;assign m_data[l]=packet_data;assign m_tag[l]=packet_tag;
  assign q_status_valid[l]=status_valid;assign q_status_code[l]=status_code;
`ifdef KWT_SHARED_QUANT_POOL
  assign shared_cmd_valid[l]=command;
  assign q_cmd_ready=shared_cmd_ready[l];
  assign shared_cmd_length[l]=32;
  assign shared_cmd_tag[l]={tag,4'h2,op,command_row,1'(LANE_BIT)};
  assign shared_s_valid[l]=input_valid;assign q_ready=shared_s_ready[l];
  assign shared_s_data[l]=data[head];assign shared_s_last[l]=last[head];
  assign packet_valid=shared_m_valid[l];assign packet_data=shared_m_data[l];assign packet_tag=shared_m_tag[l];
  assign shared_m_ready[l]=m_ready[l] && busy;
  assign status_valid=shared_status_valid[l];assign status_code=shared_status_code[l];assign status_tag=shared_status_tag[l];
`else
  kwt_quant_block quant(.clk(clk),.rst_n(child_reset),.cmd_valid(command),.cmd_ready(q_cmd_ready),
   .cmd_length(6'd32),.cmd_tag({tag,4'h2,op,command_row,1'(LANE_BIT)}),
   .s_valid(input_valid),.s_ready(q_ready),.s_data(data[head]),.s_last(last[head]),
   .m_valid(packet_valid),.m_ready(m_ready[l] && busy),.m_data(packet_data),.m_tag(packet_tag),
   .status_valid(status_valid),.status_ready(1'b1),.status_code(status_code),.status_tag(status_tag));
`endif
  always @(posedge clk)begin
   if(!child_reset)begin feeding<=0;command_row<=0;current_row<=0;issue_index<=0;used<=0;complete<=0;head<=0;tail<=0;pending<=0;end
   else begin
    case({read_grant[l],pop})
     2'b10:used<=used+1'b1;
     2'b01:used<=used-1'b1;
     default:;
    endcase
    if(pop)begin complete[head]<=0;head<=!head;if(last[head])feeding<=0;end
    if(read_grant[l])begin
     last[tail]<=issue_index==31;complete[tail]<=0;tail<=!tail;issue_index<=issue_index+1'b1;
    end
    pending<=read_grant[l];
    if(read_grant[l])begin pending_slot<=tail;pending_bank<=read_bank[l];end
    if(pending)begin data[pending_slot]<=raw_data[pending_bank];complete[pending_slot]<=1;end
    if(command && q_cmd_ready)begin feeding<=1;current_row<=command_row;command_row<=command_row+1'b1;issue_index<=0;end
   end
  end
`ifndef SYNTHESIS
  always @(posedge clk)if(child_reset && used>2)$fatal(1,"raw quant read credit overflow");
`endif
 end endgenerate
 always @(posedge clk)begin
  if(!rst_n)begin busy<=0;done<=0;error<=0;tag<=0;op<=0;write_row<=0;write_pair<=0;row_busy<=0;row_full<=0;outputs<=0;statuses<=0;favor_lane1<=0;read_done[0]<=0;read_done[1]<=0;end
  else begin
   done<=0;
   if(start_valid && start_ready)begin
    busy<=1;error<=0;tag<=start_tag;op<=start_op;write_row<=0;write_pair<=0;row_busy<=0;row_full<=0;outputs<=0;statuses<=0;favor_lane1<=0;read_done[0]<=0;read_done[1]<=0;
   end else if(busy)begin
    if(conflict)favor_lane1<=read_grant[0];
    if(write_fire)begin
     if(write_pair==0)begin row_busy[write_row[0]]<=1;owner_row[write_row[0]]<=write_row;read_done[write_row[0]]<=0;end
     if(write_pair==31)begin row_full[write_row[0]]<=1;write_pair<=0;write_row<=write_row+1'b1;end else write_pair<=write_pair+1'b1;
    end
    for(integer slot=0;slot<2;slot=slot+1)begin
     if(last_pop[0] && active_row[0][0]==slot)read_done[slot][0]<=1;
     if(last_pop[1] && active_row[1][0]==slot)read_done[slot][1]<=1;
     if(row_full[slot] && (read_done[slot][0] || (last_pop[0] && active_row[0][0]==slot)) &&
                         (read_done[slot][1] || (last_pop[1] && active_row[1][0]==slot)))begin row_busy[slot]<=0;row_full[slot]<=0;end
    end
    outputs<=outputs+(m_valid[0] && m_ready[0])+(m_valid[1] && m_ready[1]);
    statuses<=statuses+q_status_valid[0]+q_status_valid[1];
    if(outputs==198 && statuses==198 && write_row==99 && row_busy==0)begin busy<=0;done<=1;end
    if((p_valid && p_row!=write_row) || (q_status_valid[0] && q_status_code[0]!=0) || (q_status_valid[1] && q_status_code[1]!=0) || cancel)begin
     busy<=0;done<=1;error<=cancel?8:7;
    end
   end
  end
 end
`endif
endmodule
