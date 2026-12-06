// Independent X read acceptance. Three outstanding reads, four rotating tags;
// response payload stays in the existing shared SRAM response slots.
module kwt_x_read_lane(
 input clk,rst_n,stop_new,
 input r_valid,output r_ready,input [31:0] r_addr,input [15:0] r_tag,
 output rsp_valid,input rsp_ready,output [255:0] rsp_data,output [15:0] rsp_tag,output rsp_error,
 output dma_valid,input dma_ready,output [31:0] dma_addr,
 input dma_rsp_valid,output dma_rsp_ready,input [255:0] dma_rsp_data,input dma_rsp_error,
 output idle,fault
);
 reg [2:0] used;reg [1:0] head,tail;reg [15:0] tags[0:3];
 wire fire=dma_valid && dma_ready,pop=dma_rsp_valid && dma_rsp_ready;
 assign dma_valid=r_valid && !stop_new && used<3;
 assign dma_addr=r_addr;assign r_ready=!stop_new && used<3 && dma_ready;
 assign rsp_valid=dma_rsp_valid && used!=0;
 assign dma_rsp_ready=used!=0 && (stop_new || rsp_ready);
 assign rsp_data=dma_rsp_data;assign rsp_error=dma_rsp_error;assign rsp_tag=tags[head];
 assign idle=used==0;assign fault=used>3 || (dma_rsp_valid && used==0);
 always @(posedge clk)begin
  if(!rst_n)begin used<=0;head<=0;tail<=0;end
  else begin
   case({fire,pop})2'b10:used<=used+1'b1;2'b01:used<=used-1'b1;default:;endcase
   if(fire)begin tags[tail]<=r_tag;tail<=tail+1'b1;end
   if(pop)head<=head+1'b1;
  end
 end
`ifndef SYNTHESIS
 always @(posedge clk)if(rst_n && fault)$fatal(1,"independent X read ownership/credit fault");
`endif
endmodule
