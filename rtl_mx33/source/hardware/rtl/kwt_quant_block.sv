// Whole 264-bit atomic quantized output, including canonical 0x80 tail elements.
// The unchanged arithmetic need not spend output cycles sending known padding.
module kwt_quant_block(
 input clk,rst_n,cmd_valid,output cmd_ready,input [5:0] cmd_length,input [31:0] cmd_tag,
 input s_valid,output s_ready,input [31:0] s_data,input s_last,
 output reg m_valid,input m_ready,output reg [263:0] m_data,output reg [31:0] m_tag,
 output status_valid,input status_ready,output [1:0] status_code,output [31:0] status_tag
);
 wire q_valid,q_ready,q_last;wire [7:0] q_data,q_scale;wire [31:0] q_tag;
 reg [4:0] index;
 reg [255:0] partial;
 reg [255:0] next_partial;
 assign q_ready=!q_last || !m_valid || m_ready;
 always @(*)begin
  next_partial=index==0?{32{8'h80}}:partial;
  next_partial[index*8+:8]=q_data;
 end
 kwt_quant_pipe #(.PAD_OUTPUT(0)) quant(.clk(clk),.rst_n(rst_n),.cmd_valid(cmd_valid),.cmd_ready(cmd_ready),
  .cmd_length(cmd_length),.cmd_tag(cmd_tag),.s_valid(s_valid),.s_ready(s_ready),.s_data(s_data),.s_last(s_last),
  .m_valid(q_valid),.m_ready(q_ready),.m_data(q_data),.m_scale(q_scale),.m_last(q_last),.m_tag(q_tag),
  .status_valid(status_valid),.status_ready(status_ready),.status_code(status_code),.status_tag(status_tag));
 always @(posedge clk)begin
  if(!rst_n)begin m_valid<=0;index<=0;partial<={32{8'h80}};m_data<=0;m_tag<=0;end
  else begin
   if(m_valid && m_ready)m_valid<=0;
   if(q_valid && q_ready)begin
    partial<=next_partial;
    if(q_last)begin m_valid<=1;m_data<={q_scale,next_partial};m_tag<=q_tag;index<=0;end
    else index<=index+1'b1;
   end
  end
 end
endmodule
