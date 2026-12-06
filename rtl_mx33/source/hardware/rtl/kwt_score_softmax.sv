// Two QK cores -> four TP128 score macros -> the frozen Softmax/P arithmetic.
// The output is four atomic MXFP8 blocks per row, including canonical padding.
module kwt_score_softmax(input lease_rvalid,input [2:0] lease_rbank,input [6:0] lease_raddress,output lease_rready,output [31:0] lease_rdata,
 input lease_wvalid,input [2:0] lease_wbank,input [6:0] lease_waddress,input [31:0] lease_wdata,output lease_wready,
input lease_tail_wvalid,lease_tail_index,input [31:0] lease_tail_wdata,
 output lease_tail_ready,output [31:0] lease_tail_data[0:1],

 input clk,rst_n,power_reset_n,input [7:0] epoch,input [3:0] version,
 input [1:0] s_valid,output [1:0] s_ready,input [31:0] s_data[0:1],s_tag[0:1],input [1:0] s_error,
 output m_valid,input m_ready,output [263:0] m_data,output [6:0] m_row,output [1:0] m_block,
 output reg error,output [6:0] rows_retired
);
 wire score_valid,score_last,score_error;wire [31:0] score_data[0:0];wire [6:0] score_row;wire [7:0] score_column;
 wire score_ready;
 kwt_matrix_rows #(.CORES(2),.COLUMNS(99),.OUTPUTS(1),.OP(4)) scores(.lease_rvalid(lease_rvalid),.lease_rbank(lease_rbank),.lease_raddress(lease_raddress),.lease_rready(lease_rready),.lease_rdata(lease_rdata),.lease_wvalid(lease_wvalid),.lease_wbank(lease_wbank),.lease_waddress(lease_waddress),.lease_wdata(lease_wdata),.lease_wready(lease_wready),.lease_tail_wvalid(lease_tail_wvalid),.lease_tail_index(lease_tail_index),.lease_tail_wdata(lease_tail_wdata),.lease_tail_ready(lease_tail_ready),.lease_tail_data(lease_tail_data),
  .clk(clk),.rst_n(rst_n),.epoch(epoch),.version(version),.s_valid(s_valid),.s_ready(s_ready),.s_data(s_data),.s_tag(s_tag),.s_error(s_error),
  .m_valid(score_valid),.m_ready(score_ready),.m_data(score_data),.m_row(score_row),.m_column(score_column),.m_last(score_last),.error(score_error),.rows_retired(rows_retired));
 reg loading;reg [6:0] command_row,current_row;
 wire sm_cmd_ready,sm_ready,sm_valid,sm_last,sm_status;
 wire [7:0] sm_data,sm_scale;wire [31:0] sm_tag,sm_status_tag;wire [2:0] sm_code;wire [1:0] sm_source;
 wire command=!loading && command_row<99 && score_valid && score_row==command_row && !error;
 assign score_ready=loading && sm_ready && !error;
 wire [31:0] command_tag={epoch,version,4'h4,command_row,9'b0};
 wire output_ready;
 attention_softmax_pipe_sram softmax(.clk(clk),.rst_n(rst_n && !error),
  .cmd_valid(command),.cmd_ready(sm_cmd_ready),.cmd_tag(command_tag),
  .s_valid(score_valid && loading && !error),.s_ready(sm_ready),.s_qk(score_data[0]),.s_last(score_last),
  .m_valid(sm_valid),.m_ready(output_ready),.m_data(sm_data),.m_scale(sm_scale),.m_last(sm_last),.m_tag(sm_tag),
  .status_valid(sm_status),.status_ready(1'b1),.status_tag(sm_status_tag),.status_code(sm_code),.status_source(sm_source));
 reg packet_valid;reg [263:0] packet;reg [6:0] packet_row;
 reg [1:0] packet_block;reg [6:0] byte_index;reg [247:0] partial;
 reg [6:0] output_row;reg [6:0] statuses;
 assign output_ready=!error && (byte_index[4:0]!=31 || !packet_valid || m_ready);
 assign m_valid=packet_valid && !error;assign m_data=packet;assign m_row=packet_row;assign m_block=packet_block;
 reg payload_reset_seen;
 always @(posedge clk or negedge power_reset_n)
  if(!power_reset_n)payload_reset_seen<=1'b0;
  else payload_reset_seen<=!rst_n;
 wire payload_clear=!power_reset_n || (!rst_n && !payload_reset_seen);
 wire payload_byte_take=rst_n && sm_valid && output_ready;
 wire payload_packet_clock;
 GENERIC_CLOCKGATE_RVT payload_packet_gate(
  .CK(clk),.E(payload_clear || (payload_byte_take && byte_index[4:0]==31)),
  .SE(1'b0),.ECK(payload_packet_clock));
 always @(posedge payload_packet_clock)
  if(!rst_n)packet<=0;
  else packet<={sm_scale,sm_data,partial};
 for(genvar byte_idx=0;byte_idx<31;byte_idx++)begin:payload_bytes
  wire payload_clock;
  GENERIC_CLOCKGATE_RVT byte_gate(.CK(clk),.E(payload_clear || (payload_byte_take && byte_index[4:0]==byte_idx)),
    .SE(1'b0),.ECK(payload_clock));
  always @(posedge payload_clock)
   if(!rst_n)partial[byte_idx*8+:8]<=0;
   else partial[byte_idx*8+:8]<=sm_data;
 end
 always @(posedge clk)begin
  if(!rst_n)begin
   loading<=0;command_row<=0;current_row<=0;error<=0;
   packet_valid<=0;packet_row<=0;packet_block<=0;byte_index<=0;output_row<=0;statuses<=0;
  end else begin
   if(command && sm_cmd_ready)begin loading<=1;current_row<=command_row;command_row<=command_row+1'b1;end
   if(score_valid && score_ready)begin
    if(score_row!=current_row || score_column>=99)error<=1;
    if(score_last)loading<=0;
   end
   if(packet_valid && m_ready)packet_valid<=0;
   if(sm_valid && output_ready)begin
    if(sm_tag!={epoch,version,4'h4,output_row,9'b0} || sm_last!=(byte_index==127))error<=1;
    if(byte_index[4:0]==31)begin
     packet_valid<=1;
     packet_row<=output_row;packet_block<=byte_index[6:5];
    end
    if(byte_index==127)begin byte_index<=0;output_row<=output_row+1'b1;end else byte_index<=byte_index+1'b1;
   end
   if(sm_status)begin
    statuses<=statuses+1'b1;
    if(sm_code!=0 || sm_status_tag!={epoch,version,4'h4,statuses,9'b0})error<=1;
   end
   if(score_error)error<=1;
  end
 end
endmodule
