// 512 KiB shared SRAM, one and only one external 32-bit ICB slave.
// Original bank/row layout retained. No DMA, loader, or streaming side port.
module kwt_shared_sram32(
 input clk,rst_n,input cpu_valid,output cpu_ready,input cpu_read,
 input [31:0] cpu_addr,cpu_wdata,input [3:0] cpu_wmask,
 output cpu_rsp_valid,input cpu_rsp_ready,output [31:0] cpu_rsp_data,
 output cpu_rsp_error
);
 wire legal=cpu_addr[31:19]==13'h1400 && cpu_addr[1:0]==0;
 reg pending,pipe_read,pipe_error;
 reg [1:0] pipe_bank,pipe_lane;reg pipe_half;
 wire fire=cpu_valid && cpu_ready;
 assign cpu_ready=!pending || cpu_rsp_ready;
 // Macro Q is synchronous and held while CEN is inactive. The pending request
 // holds the selector until its response is consumed, including backpressure.
 assign cpu_rsp_valid=pending;
 assign cpu_rsp_data=pipe_read && !pipe_error ? 32'(q[{pipe_bank,pipe_lane}] >> (pipe_half*32)):32'b0;
 assign cpu_rsp_error=pipe_error;
 wire [63:0] q[0:15];
 generate for(genvar b=0;b<4;b=b+1)begin:banks
  for(genvar l=0;l<4;l=l+1)begin:lanes
   wire selected=fire && legal && cpu_addr[6:5]==b && cpu_addr[4:3]==l;
   wire [7:0] bytes=cpu_addr[2]?{cpu_wmask,4'b0}:{4'b0,cpu_wmask};
   wire [63:0] bit_mask;
   for(genvar k=0;k<64;k=k+1)assign bit_mask[k]=!bytes[k/8];
   RAMSP4KX64 ram(.Q(q[b*4+l]),.CLK(clk),.CEN(!selected),
    .A(cpu_addr[18:7]),.D({2{cpu_wdata}}),.GWEN(cpu_read),.WEN(bit_mask),
    .EMA(3'h2),.EMAW(2'h0),.RET1N(1'b1));
  end
 end endgenerate
 always @(posedge clk or negedge rst_n)begin
  if(!rst_n)begin pending<=0;pipe_read<=0;pipe_error<=0;pipe_bank<=0;pipe_lane<=0;pipe_half<=0;end
  else begin
   if(cpu_rsp_valid && cpu_rsp_ready)pending<=0;
   if(fire)begin pending<=1;pipe_read<=cpu_read;pipe_error<=!legal;pipe_bank<=cpu_addr[6:5];pipe_lane<=cpu_addr[4:3];pipe_half<=cpu_addr[2];end
  end
 end
endmodule
