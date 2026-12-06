// Resident Q reader, derived from the original ordered Q row DMA client.
module kwt_a_dma_rows(
 input clk,rst_n,enable,input [6:0] rows_ready,input [31:0] base,input [1:0] slot_writable,
 output r_valid,input r_ready,output [31:0] r_addr,output [15:0] r_tag,
 input rsp_valid,output rsp_ready,input [255:0] rsp_data,input [15:0] rsp_tag,input rsp_error,
 output m_valid,input m_ready,output [263:0] m_data,output [6:0] m_row,output m_block,output reg error,
 output bank_read_valid,input bank_read_ready,output [6:0] bank_read_row,output bank_read_block,input [263:0] bank_read_data
);
 reg [6:0] row;reg block_index,pending,full;reg [263:0] carry;
 assign r_valid=0;assign r_addr=0;assign r_tag=0;assign rsp_ready=1;
 assign bank_read_valid=enable && !error && row<rows_ready && row<99 && slot_writable[row[0]] && !pending && !full;
 assign bank_read_row=row;assign bank_read_block=block_index;
 assign m_valid=enable && !error && full;assign m_data=carry;assign m_row=row;assign m_block=block_index;
 always @(posedge clk)begin
  if(!rst_n || !enable)begin row<=0;block_index<=0;pending<=0;full<=0;error<=0;end
  else begin
   pending<=bank_read_valid && bank_read_ready;
   if(pending)begin carry<=bank_read_data;full<=1;end
   if(m_valid && m_ready)begin full<=0;if(block_index)begin block_index<=0;row<=row+1'b1;end else block_index<=1;end
   if(rsp_valid && rsp_error)error<=1;
  end
 end
endmodule
