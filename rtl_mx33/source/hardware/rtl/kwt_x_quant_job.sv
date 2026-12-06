// Cold input quantization: shared X[99,64] FP32 -> shared XQ[198] x 36 bytes.
// Two 32-byte read carries feed two of the common quantization lanes. Read
// requests alternate the two row halves; at most six reads leave two write credits.
module kwt_x_quant_job(output [31:0] pair_data_hi[0:1],input [6:0] input_rows_ready,
 output resident_valid,input resident_ready,output [263:0] resident_data,output [7:0] resident_index,
`ifdef KWT_EXTERNAL_DMA_QUEUES
`include "kwt_external_dma_ports.svh"
`endif
`ifdef KWT_SHARED_QUANT_POOL
`include "kwt_shared_quant_ports.svh"
`endif

 input clk,rst_n,start_valid,output start_ready,input [31:0] start_input,start_output,input [15:0] start_tag,input cancel,
 output busy,output reg done,output reg [7:0] error,
 output dma_valid,input dma_ready,output dma_read,output [31:0] dma_addr,
 output [255:0] dma_wdata,output [31:0] dma_wmask,
 input dma_rsp_valid,output dma_rsp_ready,input [255:0] dma_rsp_data,input dma_rsp_error
);
`ifdef KWT_SHARED_QUANT_POOL
 assign shared_s_data_hi[0]=0;assign shared_s_data_hi[1]=0;
`endif
 localparam IDLE=0,START=1,RUN=2,DRAIN=3,FAIL=4;
 reg [2:0] state;
 reg [31:0] input_base,output_base;reg [15:0] tag;
 reg [9:0] read_index;reg [7:0] write_index,output_index;reg [8:0] statuses;
 wire child_reset=rst_n && state!=IDLE && state!=FAIL && !cancel;
`ifdef KWT_SHARED_QUANT_POOL
 assign shared_reset_n=child_reset;
 assign shared_status_ready=2'b11;
`endif
 assign busy=state!=IDLE;assign start_ready=state==IDLE;
 wire r_ready,r_rsp_valid,r_rsp_ready,r_rsp_error,w_ready,w_rsp_valid,w_rsp_error,queue_idle,queue_fault;
 wire [255:0] r_rsp_data;wire [15:0] r_rsp_tag,w_rsp_tag;
 wire [3:0] outstanding,read_outstanding;
 wire [1:0] scalar_valid,scalar_ready;
 wire [31:0] scalar_data[0:1];wire [2:0] scalar_index[0:1];wire [15:0] scalar_tag[0:1];
 wire carry_ready;
 wire [1:0] q_command_ready,q_input_ready,q_output_valid,q_status_valid;
 wire [263:0] q_data[0:1];wire [31:0] q_tag[0:1],q_status_tag[0:1];wire [1:0] q_status_code[0:1];
 reg [1:0] feeding;
 wire pack_ready,pack_valid,pack_last,pack_busy,pack_done,pack_error;
 wire [255:0] pack_data;wire [31:0] pack_mask;
 wire selected=output_index[0];
 wire output_bad=state==RUN && output_index<198 && q_output_valid[selected] && q_tag[selected]!={tag,8'h01,output_index};
 wire quant_bad=(q_status_valid[0] && q_status_code[0]!=0) || (q_status_valid[1] && q_status_code[1]!=0);
 wire bus_bad=(r_rsp_valid && r_rsp_error) || (w_rsp_valid && w_rsp_error);
 wire stop=state==FAIL || cancel || bus_bad || quant_bad || output_bad;
 wire read_valid=state==RUN && read_index<792 && read_index[9:3]<input_rows_ready;
 wire [31:0] read_address=input_base+(32'(read_index>>3)<<8)+(read_index[0]?128:0)+(32'(read_index[2:1])<<5);
`ifdef KWT_EXTERNAL_DMA_QUEUES
 assign ext_r_valid=read_valid;assign r_ready=ext_r_ready;assign ext_r_addr=read_address;assign ext_r_tag={6'b0,read_index};
 assign r_rsp_valid=ext_r_rsp_valid;assign ext_r_rsp_ready=r_rsp_ready;assign r_rsp_data=ext_r_rsp_data;assign r_rsp_tag=ext_r_rsp_tag;assign r_rsp_error=ext_r_rsp_error;
 assign ext_w_valid=state==RUN && pack_valid;assign w_ready=ext_w_ready;assign ext_w_addr=output_base+(32'(write_index)<<5);
 assign ext_w_data=pack_data;assign ext_w_mask=pack_mask;assign ext_w_tag={8'b0,write_index};
 assign w_rsp_valid=ext_w_rsp_valid;assign w_rsp_tag=ext_w_rsp_tag;assign w_rsp_error=ext_w_rsp_error;
 assign queue_idle=ext_idle;assign queue_fault=ext_fault;assign ext_stop=stop;
 assign dma_valid=0;assign dma_read=0;assign dma_addr=0;assign dma_wdata=0;assign dma_wmask=0;assign dma_rsp_ready=0;
 assign outstanding=0;assign read_outstanding=0;
`else
 kwt_dma_queues queues(.clk(clk),.rst_n(rst_n),.stop_new(stop),.reserve_writes(1'b1),.w_urgent(pack_valid),
  .r_valid(read_valid),.r_ready(r_ready),.r_addr(read_address),.r_tag({6'b0,read_index}),
  .r_rsp_valid(r_rsp_valid),.r_rsp_ready(r_rsp_ready),.r_rsp_data(r_rsp_data),.r_rsp_tag(r_rsp_tag),.r_rsp_error(r_rsp_error),
  .w_valid(state==RUN && pack_valid),.w_ready(w_ready),.w_addr(output_base+(32'(write_index)<<5)),.w_data(pack_data),.w_mask(pack_mask),.w_tag({8'b0,write_index}),
  .w_rsp_valid(w_rsp_valid),.w_rsp_ready(1'b1),.w_rsp_tag(w_rsp_tag),.w_rsp_error(w_rsp_error),
  .dma_valid(dma_valid),.dma_ready(dma_ready),.dma_read(dma_read),.dma_addr(dma_addr),.dma_wdata(dma_wdata),.dma_wmask(dma_wmask),
  .dma_rsp_valid(dma_rsp_valid),.dma_rsp_ready(dma_rsp_ready),.dma_rsp_data(dma_rsp_data),.dma_rsp_error(dma_rsp_error),
  .outstanding(outstanding),.read_outstanding(read_outstanding),.idle(queue_idle),.fault(queue_fault));
`endif
 assign r_rsp_ready=state==FAIL || r_rsp_error?1'b1:carry_ready;
 kwt_dma_dual_words #(.PAIR(1)) carries(.m_data_hi(pair_data_hi),.clk(clk),.rst_n(child_reset),.s_valid(r_rsp_valid && !r_rsp_error && state==RUN),.s_ready(carry_ready),
  .s_lane(r_rsp_tag[0]),.s_tag(r_rsp_tag),.s_data(r_rsp_data),.m_valid(scalar_valid),.m_ready(scalar_ready),
  .m_data(scalar_data),.m_index(scalar_index),.m_tag(scalar_tag));
 wire [1:0] q_command;
 generate for(genvar l=0;l<2;l=l+1)begin: lanes
  localparam LANE_BIT=(l!=0);
  wire [263:0] packet_data;
  wire [31:0] packet_tag,status_tag;
  wire [1:0] status_code;
  wire packet_valid,status_valid;
  assign q_data[l]=packet_data;
  assign q_tag[l]=packet_tag;
  assign q_status_tag[l]=status_tag;
  assign q_status_code[l]=status_code;
  assign q_output_valid[l]=packet_valid;
  assign q_status_valid[l]=status_valid;
  assign q_command[l]=state==RUN && scalar_valid[l] && scalar_index[l]==0 && scalar_tag[l][2:1]==0 && !feeding[l];
  assign scalar_ready[l]=feeding[l] && q_input_ready[l];
`ifdef KWT_SHARED_QUANT_POOL
  assign shared_cmd_valid[l]=q_command[l];
  assign q_command_ready[l]=shared_cmd_ready[l];
  assign shared_cmd_length[l]=32;
  assign shared_cmd_tag[l]={tag,8'h01,scalar_tag[l][9:3],1'(LANE_BIT)};
  assign shared_s_valid[l]=scalar_valid[l] && feeding[l];
  assign q_input_ready[l]=shared_s_ready[l];
  assign shared_s_data[l]=scalar_data[l];
  assign shared_s_last[l]=scalar_tag[l][2:1]==3 && scalar_index[l]==6;
  assign packet_valid=shared_m_valid[l];assign packet_data=shared_m_data[l];assign packet_tag=shared_m_tag[l];
  assign shared_m_ready[l]=state==RUN && output_index<198 && selected==LANE_BIT && pack_ready && !output_bad;
  assign status_valid=shared_status_valid[l];assign status_code=shared_status_code[l];assign status_tag=shared_status_tag[l];
`else
  kwt_quant_block quant(.clk(clk),.rst_n(child_reset),.cmd_valid(q_command[l]),.cmd_ready(q_command_ready[l]),
   .cmd_length(6'd32),.cmd_tag({tag,8'h01,scalar_tag[l][9:3],1'(LANE_BIT)}),
   .s_valid(scalar_valid[l] && feeding[l]),.s_ready(q_input_ready[l]),.s_data(scalar_data[l]),.s_last(scalar_tag[l][2:1]==3 && scalar_index[l]==6),
   .m_valid(packet_valid),.m_ready(state==RUN && output_index<198 && selected==LANE_BIT && pack_ready && !output_bad),
   .m_data(packet_data),.m_tag(packet_tag),.status_valid(status_valid),.status_ready(1'b1),.status_code(status_code),.status_tag(status_tag));
`endif
 end endgenerate
 wire block_fire=state==RUN && output_index<198 && q_output_valid[selected] && pack_ready && !output_bad;
 // The original quantizer holds its packet until the resident bank accepts.
 assign resident_valid=state==RUN && output_index<198 && q_output_valid[selected] && !output_bad;
 assign resident_data=q_data[selected];assign resident_index=output_index;
 assign pack_ready=resident_ready;assign pack_valid=0;assign pack_last=0;
 assign pack_data=0;assign pack_mask=0;assign pack_busy=0;
 assign pack_done=output_index==198;assign pack_error=0;
 function legal(input [31:0] address,input [31:0] bytes);
  legal=address[4:0]==0 && address>=32'ha0000000 && {1'b0,address}+{1'b0,bytes}<=33'ha0080000;
 endfunction
 always @(posedge clk)begin
  if(!rst_n)begin state<=IDLE;done<=0;error<=0;input_base<=0;output_base<=0;tag<=0;read_index<=0;write_index<=0;output_index<=0;statuses<=0;feeding<=0;end
  else begin
   done<=0;
   if(start_valid && start_ready)begin
    input_base<=start_input;output_base<=start_output;tag<=start_tag;read_index<=0;write_index<=0;output_index<=0;statuses<=0;feeding<=0;error<=0;
    if(!legal(start_input,25344) || !legal(start_output,7128))begin state<=FAIL;error<=3;end
    else if({1'b0,start_input}<{1'b0,start_output}+7128 && {1'b0,start_output}<{1'b0,start_input}+25344)begin state<=FAIL;error<=4;end
    else state<=START;
   end else begin
    if(state==START)state<=RUN;
    if(read_valid && r_ready)read_index<=read_index+1'b1;
    if(state==RUN && pack_valid && w_ready)write_index<=write_index+1'b1;
    if(block_fire)output_index<=output_index+1'b1;
    if(state==RUN)statuses<=statuses+q_status_valid[0]+q_status_valid[1];
    for(integer lane_index=0;lane_index<2;lane_index=lane_index+1)begin
     if(q_command[lane_index] && q_command_ready[lane_index])feeding[lane_index]<=1;
     if(scalar_valid[lane_index] && scalar_ready[lane_index] && scalar_tag[lane_index][2:1]==3 && scalar_index[lane_index]==6)feeding[lane_index]<=0;
    end
    if(state==RUN && pack_done && output_index==198 && statuses==198 && read_index==792)state<=DRAIN;
    if((state==DRAIN || state==FAIL) && queue_idle)begin state<=IDLE;done<=1;feeding<=0;end
    if(state!=IDLE && state!=FAIL && (stop || queue_fault || pack_error))begin
     state<=FAIL;error<=cancel?8:bus_bad?5:quant_bad?7:6;
    end
   end
  end
 end
endmodule
