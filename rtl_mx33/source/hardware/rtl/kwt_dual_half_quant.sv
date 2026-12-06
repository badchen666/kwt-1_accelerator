// C or H: steer each unchanged 32-element half-row to one original scalar
// quantizer. No FP32 holding register or quantization payload is added here.
`include "kwt_quant_links.svh"
module kwt_dual_half_quant(
`include "kwt_shared_quant_ports.svh"
 input clk,rst_n,start_valid,output start_ready,input [3:0] start_input_op,start_output_op,
 input [7:0] epoch,input [3:0] version,input cancel,
 input s_valid,output s_ready,input [31:0] s_data,s_tag,input s_error,
 output [1:0] m_valid,input [1:0] m_ready,output [263:0] m_data[0:1],output [31:0] m_tag[0:1],
 output busy,output reg done,output reg [7:0] error,output [6:0] rows_consumed
);
 reg active;reg [3:0] input_op,output_op;
 reg [6:0] row,next_row[0:1],active_row[0:1],outputs[0:1],statuses[0:1];
 reg [5:0] column;reg [1:0] feeding;
 wire lane=column[5];wire running=active && error==0 && !cancel;
 assign busy=active;assign start_ready=!active && !cancel;
 assign shared_reset_n=rst_n && error==0 && !cancel;
 assign shared_status_ready={2{running}};
 assign rows_consumed=row;
 assign s_ready=running && row<99 && feeding[lane] && shared_s_ready[lane];
 function automatic [31:0] result_tag(input [6:0] index,input block_half);
  result_tag={epoch,version,output_op,index,7'b0,block_half,1'b0};
 endfunction
 generate for(genvar l=0;l<2;l=l+1)begin: lanes
  assign shared_cmd_valid[l]=running && !feeding[l] && next_row[l]<99;
  assign shared_cmd_length[l]=32;assign shared_cmd_tag[l]=result_tag(next_row[l],1'(l));
  assign shared_s_valid[l]=running && s_valid && row<99 && lane==l && feeding[l];
  assign shared_s_data[l]=s_data;assign shared_s_data_hi[l]=0;
  assign shared_s_last[l]=column[4:0]==31;
  assign m_valid[l]=running && shared_m_valid[l];assign m_data[l]=shared_m_data[l];assign m_tag[l]=shared_m_tag[l];
  assign shared_m_ready[l]=running && m_ready[l];
 end endgenerate
 wire bad_input=s_valid && s_ready && (s_error || s_tag!={epoch,version,input_op,row,2'b0,column,1'b0} || active_row[lane]!=row);
 reg bad_result,bad_status;
 always @* begin
  bad_result=0;bad_status=0;
  for(integer l=0;l<2;l=l+1)begin
   if(m_valid[l] && m_ready[l] && (outputs[l]>=99 || m_tag[l]!=result_tag(outputs[l],1'(l))))bad_result=1;
   if(shared_status_valid[l] && shared_status_ready[l] && (statuses[l]>=99 || shared_status_code[l]!=0 || shared_status_tag[l]!=result_tag(statuses[l],1'(l))))bad_status=1;
  end
 end
 always @(posedge clk)begin
  if(!rst_n)begin
   active<=0;done<=0;error<=0;input_op<=0;output_op<=0;row<=0;column<=0;feeding<=0;
   for(integer l=0;l<2;l=l+1)begin next_row[l]<=0;active_row[l]<=0;outputs[l]<=0;statuses[l]<=0;end
  end else begin
   done<=0;
   if(start_valid && start_ready)begin
    active<=1;error<=0;input_op<=start_input_op;output_op<=start_output_op;row<=0;column<=0;feeding<=0;
    for(integer l=0;l<2;l=l+1)begin next_row[l]<=0;active_row[l]<=0;outputs[l]<=0;statuses[l]<=0;end
   end else if(active)begin
    for(integer l=0;l<2;l=l+1)begin
     if(shared_cmd_valid[l] && shared_cmd_ready[l])begin feeding[l]<=1;active_row[l]<=next_row[l];next_row[l]<=next_row[l]+1'b1;end
     if(shared_s_valid[l] && shared_s_ready[l] && shared_s_last[l])feeding[l]<=0;
     if(m_valid[l] && m_ready[l])outputs[l]<=outputs[l]+1'b1;
     if(shared_status_valid[l] && shared_status_ready[l])statuses[l]<=statuses[l]+1'b1;
    end
    if(s_valid && s_ready)begin if(column==63)begin column<=0;row<=row+1'b1;end else column<=column+1'b1;end
    if(row==99 && feeding==0 && outputs[0]==99 && outputs[1]==99 && statuses[0]==99 && statuses[1]==99)begin active<=0;done<=1;end
    if(cancel || bad_input || bad_result || bad_status)begin active<=0;done<=1;error<=cancel?8:bad_input?6:5;end
   end
  end
 end
endmodule
