// R2 integration with the shared SRAM isolated behind a 32-bit sysbus bridge.
module dma_r2_top (
    input wire clk,rst_n,input wire cmd_valid,output wire cmd_ready,input wire [31:0] cmd_desc_addr,
    input wire [1:0] cmd_priority,input wire cmd_abort,output wire busy,done_valid,
    output wire [15:0] done_desc_id,output wire done_chain,error_valid,output wire [7:0] error_code,
    output wire [15:0] error_desc_id,output wire [31:0] error_addr,output wire [15:0] completed_desc_id,
    output wire mem_rd_req_valid,mem_rd_req_ready,output wire [31:0] mem_rd_req_addr,
    output wire [7:0] mem_rd_req_tag,output wire mem_rd_req_last,mem_rd_resp_valid,
    output wire [255:0] mem_rd_resp_data,output wire [7:0] mem_rd_resp_tag,output wire mem_rd_resp_last,
    output wire mem_wr_req_valid,mem_wr_req_ready,output wire [31:0] mem_wr_req_addr,
    output wire [255:0] mem_wr_req_data,output wire [31:0] mem_wr_req_strb,output wire mem_wr_req_last,
    output wire gen_rd_valid,input wire gen_rd_ready,output wire [255:0] gen_rd_data,
    output wire [31:0] gen_rd_keep,output wire gen_rd_last,input wire gen_wr_valid,
    output wire gen_wr_ready,input wire [255:0] gen_wr_data,input wire [31:0] gen_wr_strb,input wire gen_wr_last,
    input wire [2:0] aux_rd_valid,output wire [2:0] aux_rd_ready,input wire [95:0] aux_rd_addr,
    input wire [23:0] aux_rd_tag,input wire [2:0] aux_rd_last,input wire [5:0] aux_rd_priority,
    input wire [2:0] aux_rd_credit,output wire [2:0] aux_rd_resp_valid,output wire [255:0] aux_rd_resp_data,
    output wire [7:0] aux_rd_resp_tag,output wire aux_rd_resp_last,
    input wire [2:0] aux_wr_valid,output wire [2:0] aux_wr_ready,input wire [95:0] aux_wr_addr,
    input wire [767:0] aux_wr_data,input wire [95:0] aux_wr_strb,input wire [2:0] aux_wr_last,
    input wire [5:0] aux_wr_priority,output wire adapter_rd_error,adapter_wr_error,
    input wire host_sysbus_cmd_valid,output wire host_sysbus_cmd_ready,input wire host_sysbus_cmd_read,
    input wire [31:0] host_sysbus_cmd_addr,input wire [31:0] host_sysbus_cmd_wdata,
    input wire [3:0] host_sysbus_cmd_wmask,output wire host_sysbus_rsp_valid,
    input wire host_sysbus_rsp_ready,output wire [31:0] host_sysbus_rsp_rdata,
    output wire host_sysbus_rsp_err
);
    wire dma_sysbus_cmd_valid,dma_sysbus_cmd_ready,dma_sysbus_cmd_read;
    wire [31:0] dma_sysbus_cmd_addr,dma_sysbus_cmd_wdata;
    wire [3:0] dma_sysbus_cmd_wmask;
    wire dma_sysbus_rsp_valid,dma_sysbus_rsp_ready,dma_sysbus_rsp_err;
    wire [31:0] dma_sysbus_rsp_rdata;
    wire [31:0] adapter_rd_error_addr,adapter_wr_error_addr;

    dma_r1_top u_dma (
        .clk(clk),.rst_n(rst_n),.cmd_valid(cmd_valid),.cmd_ready(cmd_ready),
        .cmd_desc_addr(cmd_desc_addr),.cmd_priority(cmd_priority),.cmd_abort(cmd_abort),
        .busy(busy),.done_valid(done_valid),.done_desc_id(done_desc_id),.done_chain(done_chain),
        .error_valid(error_valid),.error_code(error_code),.error_desc_id(error_desc_id),
        .error_addr(error_addr),.completed_desc_id(completed_desc_id),
        .mem_rd_req_valid(mem_rd_req_valid),.mem_rd_req_ready(mem_rd_req_ready),
        .mem_rd_req_addr(mem_rd_req_addr),.mem_rd_req_tag(mem_rd_req_tag),
        .mem_rd_req_last(mem_rd_req_last),.mem_rd_resp_valid(mem_rd_resp_valid),
        .mem_rd_resp_data(mem_rd_resp_data),.mem_rd_resp_tag(mem_rd_resp_tag),
        .mem_rd_resp_last(mem_rd_resp_last),.mem_wr_req_valid(mem_wr_req_valid),
        .mem_wr_req_ready(mem_wr_req_ready),.mem_wr_req_addr(mem_wr_req_addr),
        .mem_wr_req_data(mem_wr_req_data),.mem_wr_req_strb(mem_wr_req_strb),
        .mem_wr_req_last(mem_wr_req_last),.gen_rd_valid(gen_rd_valid),.gen_rd_ready(gen_rd_ready),
        .gen_rd_data(gen_rd_data),.gen_rd_keep(gen_rd_keep),.gen_rd_last(gen_rd_last),
        .gen_wr_valid(gen_wr_valid),.gen_wr_ready(gen_wr_ready),.gen_wr_data(gen_wr_data),
        .gen_wr_strb(gen_wr_strb),.gen_wr_last(gen_wr_last),.aux_rd_valid(aux_rd_valid),
        .aux_rd_ready(aux_rd_ready),.aux_rd_addr(aux_rd_addr),.aux_rd_tag(aux_rd_tag),
        .aux_rd_last(aux_rd_last),.aux_rd_priority(aux_rd_priority),.aux_rd_credit(aux_rd_credit),
        .aux_rd_resp_valid(aux_rd_resp_valid),.aux_rd_resp_data(aux_rd_resp_data),
        .aux_rd_resp_tag(aux_rd_resp_tag),.aux_rd_resp_last(aux_rd_resp_last),
        .aux_wr_valid(aux_wr_valid),.aux_wr_ready(aux_wr_ready),.aux_wr_addr(aux_wr_addr),
        .aux_wr_data(aux_wr_data),.aux_wr_strb(aux_wr_strb),.aux_wr_last(aux_wr_last),
        .aux_wr_priority(aux_wr_priority)
    );
    dma_sram_adapter u_sram_adapter (
        .clk(clk),.rst_n(rst_n),.mem_rd_req_valid(mem_rd_req_valid),
        .mem_rd_req_ready(mem_rd_req_ready),.mem_rd_req_addr(mem_rd_req_addr),
        .mem_rd_req_tag(mem_rd_req_tag),.mem_rd_req_last(mem_rd_req_last),
        .mem_rd_resp_valid(mem_rd_resp_valid),.mem_rd_resp_data(mem_rd_resp_data),
        .mem_rd_resp_tag(mem_rd_resp_tag),.mem_rd_resp_last(mem_rd_resp_last),
        .rd_error_valid(adapter_rd_error),.rd_error_addr(adapter_rd_error_addr),
        .mem_wr_req_valid(mem_wr_req_valid),.mem_wr_req_ready(mem_wr_req_ready),
        .mem_wr_req_addr(mem_wr_req_addr),.mem_wr_req_data(mem_wr_req_data),
        .mem_wr_req_strb(mem_wr_req_strb),.wr_error_valid(adapter_wr_error),
        .wr_error_addr(adapter_wr_error_addr),.sysbus_cmd_valid(dma_sysbus_cmd_valid),
        .sysbus_cmd_ready(dma_sysbus_cmd_ready),.sysbus_cmd_read(dma_sysbus_cmd_read),
        .sysbus_cmd_addr(dma_sysbus_cmd_addr),.sysbus_cmd_wdata(dma_sysbus_cmd_wdata),
        .sysbus_cmd_wmask(dma_sysbus_cmd_wmask),.sysbus_rsp_valid(dma_sysbus_rsp_valid),
        .sysbus_rsp_ready(dma_sysbus_rsp_ready),.sysbus_rsp_rdata(dma_sysbus_rsp_rdata),
        .sysbus_rsp_err(dma_sysbus_rsp_err)
    );
    shared_sram_sysbus_bridge u_shared_sram_sysbus (
        .clk(clk),.rst_n(rst_n),.dma_sysbus_cmd_valid(dma_sysbus_cmd_valid),
        .dma_sysbus_cmd_ready(dma_sysbus_cmd_ready),.dma_sysbus_cmd_read(dma_sysbus_cmd_read),
        .dma_sysbus_cmd_addr(dma_sysbus_cmd_addr),.dma_sysbus_cmd_wdata(dma_sysbus_cmd_wdata),
        .dma_sysbus_cmd_wmask(dma_sysbus_cmd_wmask),.dma_sysbus_rsp_valid(dma_sysbus_rsp_valid),
        .dma_sysbus_rsp_ready(dma_sysbus_rsp_ready),.dma_sysbus_rsp_rdata(dma_sysbus_rsp_rdata),
        .dma_sysbus_rsp_err(dma_sysbus_rsp_err),.host_sysbus_cmd_valid(host_sysbus_cmd_valid),
        .host_sysbus_cmd_ready(host_sysbus_cmd_ready),.host_sysbus_cmd_read(host_sysbus_cmd_read),
        .host_sysbus_cmd_addr(host_sysbus_cmd_addr),.host_sysbus_cmd_wdata(host_sysbus_cmd_wdata),
        .host_sysbus_cmd_wmask(host_sysbus_cmd_wmask),.host_sysbus_rsp_valid(host_sysbus_rsp_valid),
        .host_sysbus_rsp_ready(host_sysbus_rsp_ready),.host_sysbus_rsp_rdata(host_sysbus_rsp_rdata),
        .host_sysbus_rsp_err(host_sysbus_rsp_err)
    );
endmodule
