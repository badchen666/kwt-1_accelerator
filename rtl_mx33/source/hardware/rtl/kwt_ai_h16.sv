// Shared NICE frontend: copy and H16 jobs own the wide DMA port in separate epochs.
module kwt_ai_h16(
 output x_dma_valid,input x_dma_ready,output [31:0] x_dma_addr,
 input x_dma_rsp_valid,output x_dma_rsp_ready,input [255:0] x_dma_rsp_data,input x_dma_rsp_error,
 input clk,rst_n,
 input nice_req_valid,output nice_req_ready,input [31:0] nice_req_inst,nice_req_rs1,nice_req_rs2,
 output nice_rsp_valid,input nice_rsp_ready,output [31:0] nice_rsp_data,output nice_rsp_error,
 output dma_valid,input dma_ready,output dma_read,output [31:0] dma_addr,
 output [255:0] dma_wdata,output [31:0] dma_wmask,
 input dma_rsp_valid,output dma_rsp_ready,input [255:0] dma_rsp_data,input dma_rsp_error,
 output busy,done,output [7:0] error_code,output [31:0] task_tag,cycles
);
 wire compute_valid,compute_ready,compute_done,compute_cancel,compute_owner;
 wire [7:0] compute_error;wire [511:0] compute_descriptor;
 wire c_valid,c_read,c_rsp_ready,h_valid,h_read,h_rsp_ready;
 wire [31:0] c_addr,h_addr,c_mask,h_mask;
 wire [255:0] c_data,h_data;
 kwt_nice_dma control(.clk(clk),.rst_n(rst_n),
  .nice_req_valid(nice_req_valid),.nice_req_ready(nice_req_ready),.nice_req_inst(nice_req_inst),
  .nice_req_rs1(nice_req_rs1),.nice_req_rs2(nice_req_rs2),.nice_rsp_valid(nice_rsp_valid),
  .nice_rsp_ready(nice_rsp_ready),.nice_rsp_data(nice_rsp_data),.nice_rsp_error(nice_rsp_error),
  .dma_valid(c_valid),.dma_ready(dma_ready && !compute_owner),.dma_read(c_read),.dma_addr(c_addr),.dma_wdata(c_data),.dma_wmask(c_mask),
  .dma_rsp_valid(dma_rsp_valid && !compute_owner),.dma_rsp_ready(c_rsp_ready),.dma_rsp_data(dma_rsp_data),.dma_rsp_error(dma_rsp_error),
  .compute_valid(compute_valid),.compute_ready(compute_ready),.compute_descriptor(compute_descriptor),
  .compute_done(compute_done),.compute_error(compute_error),.compute_cancel(compute_cancel),.compute_owner(compute_owner),
  .busy(busy),.done(done),.error_code(error_code),.task_tag(task_tag),.cycles(cycles));
`ifdef KWT_LAYER_SYSTEM
 kwt_h16_layer_job compute(.x_dma_valid(x_dma_valid),.x_dma_ready(x_dma_ready),.x_dma_addr(x_dma_addr),.x_dma_rsp_valid(x_dma_rsp_valid),.x_dma_rsp_ready(x_dma_rsp_ready),.x_dma_rsp_data(x_dma_rsp_data),.x_dma_rsp_error(x_dma_rsp_error),.clk(clk),.rst_n(rst_n),.start_valid(compute_valid),.start_ready(compute_ready),
`else
 kwt_h16_project_job compute(.clk(clk),.rst_n(rst_n),.start_valid(compute_valid),.start_ready(compute_ready),
`endif
  .descriptor(compute_descriptor),.cancel(compute_cancel),.done(compute_done),.error(compute_error),
  .dma_valid(h_valid),.dma_ready(dma_ready && compute_owner),.dma_read(h_read),.dma_addr(h_addr),.dma_wdata(h_data),.dma_wmask(h_mask),
  .dma_rsp_valid(dma_rsp_valid && compute_owner),.dma_rsp_ready(h_rsp_ready),.dma_rsp_data(dma_rsp_data),.dma_rsp_error(dma_rsp_error));
 assign dma_valid=compute_owner?h_valid:c_valid;
 assign dma_read=compute_owner?h_read:c_read;
 assign dma_addr=compute_owner?h_addr:c_addr;
 assign dma_wdata=compute_owner?h_data:c_data;
 assign dma_wmask=compute_owner?h_mask:c_mask;
 assign dma_rsp_ready=compute_owner?h_rsp_ready:c_rsp_ready;
endmodule
