// Two 32-byte carry registers for paired FP32 consumers (X quantization/LN params).
// Read responses may alternate between lanes; each lane consumes one scalar/clock.
module kwt_dma_dual_words #(parameter PAIR=0)(
 input clk,rst_n,input s_valid,output s_ready,input s_lane,input [15:0] s_tag,input [255:0] s_data,
 output [1:0] m_valid,input [1:0] m_ready,output [31:0] m_data[0:1],
 output [31:0] m_data_hi[0:1],output [2:0] m_index[0:1],output [15:0] m_tag[0:1]
);
 reg [1:0] full;
 reg [255:0] data[0:1];reg [15:0] tags[0:1];reg [2:0] index[0:1];
 wire [1:0] pop=m_valid & m_ready;
 assign s_ready=!full[s_lane] || (pop[s_lane] && index[s_lane]==(PAIR?6:7));
 assign m_valid=full;
 generate for(genvar l=0;l<2;l=l+1)begin: lanes
  assign m_data[l]=data[l][index[l]*32+:32];assign m_data_hi[l]=PAIR?data[l][(int'(index[l])+1)*32+:32]:32'b0;assign m_index[l]=index[l];assign m_tag[l]=tags[l];
  always @(posedge clk)begin
   if(!rst_n)begin full[l]<=0;index[l]<=0;end
   else begin
    if(pop[l])begin index[l]<=index[l]+3'(PAIR?2:1);if(index[l]==(PAIR?6:7))full[l]<=0;end
    if(s_valid && s_ready && s_lane==l)begin data[l]<=s_data;tags[l]<=s_tag;index[l]<=0;full[l]<=1;end
   end
  end
 end endgenerate
endmodule
