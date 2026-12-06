// Ordered C/H scalar stream -> one borrowed quantizer. The quantizer's two
// payload slots provide the only data buffering; no complete raw row is added.
module kwt_stream_quant #(parameter INPUT_OP=5,OUTPUT_OP=6,COLUMNS=64)(
 input clk,rst_n,input [7:0] epoch,input [3:0] version,
 input s_valid,output s_ready,input [31:0] s_data,s_tag,input s_error,
 output q_cmd_valid,input q_cmd_ready,output [5:0] q_cmd_length,output [31:0] q_cmd_tag,
 output q_s_valid,input q_s_ready,output [31:0] q_s_data,output q_s_last,
 input q_m_valid,output q_m_ready,input [263:0] q_m_data,input [31:0] q_m_tag,
 input q_status_valid,output q_status_ready,input [1:0] q_status_code,input [31:0] q_status_tag,
 output m_valid,input m_ready,output [263:0] m_data,output [31:0] m_tag,output reg error,
 output [6:0] rows_consumed
);
 reg feeding;reg [6:0] row;reg [7:0] column;reg [9:0] statuses;
 assign q_cmd_valid=!feeding && row<99 && !error;
 assign q_cmd_length=32;
 assign q_cmd_tag={epoch,version,4'(OUTPUT_OP),row,5'b0,column[7:5],1'b0};
 assign q_s_valid=feeding && s_valid && !error;assign s_ready=feeding && q_s_ready && !error;
 assign q_s_data=s_data;assign q_s_last=column[4:0]==31;
 assign m_valid=q_m_valid && !error;assign q_m_ready=m_ready && !error;assign m_data=q_m_data;assign m_tag=q_m_tag;
 assign q_status_ready=1;assign rows_consumed=row;
 always @(posedge clk)begin
  if(!rst_n)begin feeding<=0;row<=0;column<=0;error<=0;statuses<=0;end
  else begin
   if(q_cmd_valid && q_cmd_ready)feeding<=1;
   if(s_valid && s_ready)begin
    if(s_error || s_tag!={epoch,version,4'(INPUT_OP),row,column,1'b0})error<=1;
    if(column[4:0]==31)feeding<=0;
    if(column==COLUMNS-1)begin column<=0;row<=row+1'b1;end else column<=column+1'b1;
   end
   if(q_status_valid)begin
    statuses<=statuses+1'b1;
    if(q_status_code!=0 || q_status_tag[31:16]!={epoch,version,4'(OUTPUT_OP)} || q_status_tag[15:9]>=99)error<=1;
   end
  end
 end
`ifndef SYNTHESIS
 initial if(COLUMNS%32!=0 || COLUMNS>256)$fatal(1,"stream quantizer geometry invalid");
`endif
endmodule
