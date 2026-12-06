// Full-layer NICE operation 3. The control frontend has already fetched the
// descriptor through shared DMA before transferring exclusive port ownership.
module kwt_h16_layer_job(
 output x_dma_valid,input x_dma_ready,output [31:0] x_dma_addr,
 input x_dma_rsp_valid,output x_dma_rsp_ready,input [255:0] x_dma_rsp_data,input x_dma_rsp_error,
 input clk,rst_n,start_valid,output start_ready,input [511:0] descriptor,input cancel,
 output done,output [7:0] error,
 output dma_valid,input dma_ready,output dma_read,output [31:0] dma_addr,
 output [255:0] dma_wdata,output [31:0] dma_wmask,
 input dma_rsp_valid,output dma_rsp_ready,input [255:0] dma_rsp_data,input dma_rsp_error
);
 wire core_ready,core_done,core_busy;wire [7:0] core_error;
 wire header_ok=descriptor[31:0]==32'h4b575431 && descriptor[63:32]==3 &&
                descriptor[223:192]<12 && descriptor[255:228]==0 && descriptor[511:256]==0;
 reg invalid_pending,invalid_done;reg [7:0] invalid_error;
 assign start_ready=core_ready && !invalid_pending && !invalid_done;
 assign done=core_done || invalid_done;assign error=invalid_error!=0?invalid_error:core_error;
 kwt_h16_layer layer(.x_dma_valid(x_dma_valid),.x_dma_ready(x_dma_ready),.x_dma_addr(x_dma_addr),.x_dma_rsp_valid(x_dma_rsp_valid),.x_dma_rsp_ready(x_dma_rsp_ready),.x_dma_rsp_data(x_dma_rsp_data),.x_dma_rsp_error(x_dma_rsp_error),.clk(clk),.rst_n(rst_n),.start_valid(start_valid && start_ready && header_ok),.start_ready(core_ready),
  .start_input(descriptor[95:64]),.start_output(descriptor[127:96]),.start_parameters(descriptor[159:128]),
  .start_tag({descriptor[191:184],4'b0,descriptor[227:224]}),.start_cold_layer(descriptor[223:192]==0),.cancel(cancel),.busy(core_busy),.done(core_done),.error(core_error),
  .dma_valid(dma_valid),.dma_ready(dma_ready),.dma_read(dma_read),.dma_addr(dma_addr),.dma_wdata(dma_wdata),.dma_wmask(dma_wmask),
  .dma_rsp_valid(dma_rsp_valid),.dma_rsp_ready(dma_rsp_ready),.dma_rsp_data(dma_rsp_data),.dma_rsp_error(dma_rsp_error),
  .cycles(),.stage_a_cycles(),.stage_b_cycles(),.phase());
 always @(posedge clk)begin
  if(!rst_n)begin invalid_pending<=0;invalid_done<=0;invalid_error<=0;end
  else begin
   invalid_done<=0;
   if(start_valid && start_ready)begin invalid_error<=header_ok?0:3;invalid_pending<=!header_ok;end
   if(invalid_pending)begin invalid_pending<=0;invalid_done<=1;end
  end
 end
endmodule
