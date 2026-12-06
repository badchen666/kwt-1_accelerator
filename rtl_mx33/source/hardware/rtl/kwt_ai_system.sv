// Synthesis boundary matching the two AI-related SoC instances. Include NICE,
// descriptor/DMA logic and ALL new CPU/DMA shared-bank adaptation. Only the
// sixteen physical platform RAMSP4KX64 arrays may be subtracted from area.
module kwt_ai_system(
 input clk,rst_n,
 input nice_req_valid,output nice_req_ready,input [31:0] nice_req_inst,nice_req_rs1,nice_req_rs2,
 output nice_rsp_valid,input nice_rsp_ready,output [31:0] nice_rsp_data,output nice_rsp_error,
 input cpu_valid,output cpu_ready,input cpu_read,input [31:0] cpu_addr,cpu_wdata,input [3:0] cpu_wmask,
 output cpu_rsp_valid,input cpu_rsp_ready,output [31:0] cpu_rsp_data,output cpu_rsp_error,
 output busy,done,output [7:0] error_code,output [31:0] task_tag,cycles
);
 wire dma_valid,dma_ready,dma_read,dma_rsp_valid,dma_rsp_ready,dma_rsp_error;
 wire [31:0] dma_addr,dma_wmask;wire [255:0] dma_wdata,dma_rsp_data;
 kwt_ai_h16 engine(.clk(clk),.rst_n(rst_n),
  .nice_req_valid(nice_req_valid),.nice_req_ready(nice_req_ready),.nice_req_inst(nice_req_inst),.nice_req_rs1(nice_req_rs1),.nice_req_rs2(nice_req_rs2),
  .nice_rsp_valid(nice_rsp_valid),.nice_rsp_ready(nice_rsp_ready),.nice_rsp_data(nice_rsp_data),.nice_rsp_error(nice_rsp_error),
  .dma_valid(dma_valid),.dma_ready(dma_ready),.dma_read(dma_read),.dma_addr(dma_addr),.dma_wdata(dma_wdata),.dma_wmask(dma_wmask),
  .dma_rsp_valid(dma_rsp_valid),.dma_rsp_ready(dma_rsp_ready),.dma_rsp_data(dma_rsp_data),.dma_rsp_error(dma_rsp_error),
  .busy(busy),.done(done),.error_code(error_code),.task_tag(task_tag),.cycles(cycles));
 kwt_shared_sram fabric(.clk(clk),.rst_n(rst_n),
  .cpu_valid(cpu_valid),.cpu_ready(cpu_ready),.cpu_read(cpu_read),.cpu_addr(cpu_addr),.cpu_wdata(cpu_wdata),.cpu_wmask(cpu_wmask),
  .cpu_rsp_valid(cpu_rsp_valid),.cpu_rsp_ready(cpu_rsp_ready),.cpu_rsp_data(cpu_rsp_data),.cpu_rsp_error(cpu_rsp_error),
  .dma_valid(dma_valid),.dma_ready(dma_ready),.dma_read(dma_read),.dma_addr(dma_addr),.dma_wdata(dma_wdata),.dma_wmask(dma_wmask),
  .dma_rsp_valid(dma_rsp_valid),.dma_rsp_ready(dma_rsp_ready),.dma_rsp_data(dma_rsp_data),.dma_rsp_error(dma_rsp_error),.dma_outstanding());
endmodule
