// Ordered read/write frontend. Eight TOTAL credits, including a held command
// before fabric acceptance; mixed mode reserves two of the eight for writes.
// The held command is pre-reserved against the same limits before source accept.
module kwt_dma_queues #(parameter CREDIT_LIMIT=8,READ_LIMIT=6)(
 input clk,rst_n,stop_new,reserve_writes,w_urgent,
 input r_valid,output r_ready,input [31:0] r_addr,input [15:0] r_tag,
 output r_rsp_valid,input r_rsp_ready,output [255:0] r_rsp_data,output [15:0] r_rsp_tag,output r_rsp_error,
 input w_valid,output w_ready,input [31:0] w_addr,input [255:0] w_data,input [31:0] w_mask,input [15:0] w_tag,
 output w_rsp_valid,input w_rsp_ready,output [15:0] w_rsp_tag,output w_rsp_error,
 output reg dma_valid,input dma_ready,output reg dma_read,output reg [31:0] dma_addr,
 output reg [255:0] dma_wdata,output reg [31:0] dma_wmask,
 input dma_rsp_valid,output dma_rsp_ready,input [255:0] dma_rsp_data,input dma_rsp_error,
 output [3:0] outstanding,read_outstanding,output idle,output fault
);
 reg [3:0] used,read_used;
 reg [2:0] head,tail;
 reg [7:0] is_read;reg [15:0] tags[0:7],command_tag;
 reg favor_write;
 wire fire=dma_valid && dma_ready;
 wire pop=dma_rsp_valid && dma_rsp_ready;
 wire read_pop=pop && is_read[head];
 wire [4:0] next_used={1'b0,used}+fire-pop;
 wire [4:0] next_reads={1'b0,read_used}+(fire && dma_read)-read_pop;
 wire available=(!dma_valid || fire) && next_used<CREDIT_LIMIT && !stop_new;
 wire can_read=available && next_reads<(reserve_writes?READ_LIMIT:CREDIT_LIMIT);
 wire rwant=r_valid && can_read;
 wire wwant=w_valid && available;
 wire choose_write=wwant && (!rwant || w_urgent || favor_write);
 assign r_ready=can_read && !choose_write;
 assign w_ready=available && choose_write;
 assign r_rsp_valid=dma_rsp_valid && used!=0 && is_read[head];
 assign w_rsp_valid=dma_rsp_valid && used!=0 && !is_read[head];
 assign dma_rsp_ready=used!=0 && (is_read[head]?r_rsp_ready:w_rsp_ready);
 assign r_rsp_data=dma_rsp_data;
 assign r_rsp_tag=tags[head];assign w_rsp_tag=tags[head];
 assign r_rsp_error=dma_rsp_error;assign w_rsp_error=dma_rsp_error;
 assign outstanding=used;assign read_outstanding=read_used;
 assign idle=used==0 && !dma_valid;
 assign fault=(dma_rsp_valid && used==0) || used>8 || read_used>used;
 always @(posedge clk)begin
  if(!rst_n)begin used<=0;read_used<=0;head<=0;tail<=0;is_read<=0;dma_valid<=0;dma_read<=1;dma_addr<=0;dma_wdata<=0;dma_wmask<=0;command_tag<=0;favor_write<=1;end
  else begin
   used<=next_used[3:0];read_used<=next_reads[3:0];
   if(pop)head<=head+1'b1;
   if(fire)begin is_read[tail]<=dma_read;tags[tail]<=command_tag;tail<=tail+1'b1;dma_valid<=0;end
   if(r_valid && r_ready)begin dma_valid<=1;dma_read<=1;dma_addr<=r_addr;dma_wdata<=0;dma_wmask<=0;command_tag<=r_tag;end
   if(w_valid && w_ready)begin dma_valid<=1;dma_read<=0;dma_addr<=w_addr;dma_wdata<=w_data;dma_wmask<=w_mask;command_tag<=w_tag;end
   if(rwant && wwant)favor_write<=!choose_write;
  end
 end
`ifndef SYNTHESIS
 always @(posedge clk)if(rst_n)begin
  if(fault)$fatal(1,"DMA queue response/credit fault");
  if(reserve_writes && read_used+(dma_valid && dma_read)>READ_LIMIT)$fatal(1,"read prefetch exhausted reserved write credits");
  if(used+(dma_valid?1:0)>CREDIT_LIMIT)$fatal(1,"held DMA command was not credited");
 end
`endif
endmodule
