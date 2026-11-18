// E1 integration: all DMA and host traffic reaches shared SRAM through sysbus.
module encoder_e1_dma_r2_top (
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
    input wire [3:0] aux_rd_valid,output wire [3:0] aux_rd_ready,input wire [127:0] aux_rd_addr,
    input wire [31:0] aux_rd_tag,input wire [3:0] aux_rd_last,input wire [7:0] aux_rd_priority,
    input wire [3:0] aux_rd_credit,output wire [3:0] aux_rd_resp_valid,output wire [255:0] aux_rd_resp_data,
    output wire [7:0] aux_rd_resp_tag,output wire aux_rd_resp_last,
    input wire seq_rd_valid,output wire seq_rd_ready,input wire [31:0] seq_rd_addr,
    output wire seq_rd_resp_valid,output wire [255:0] seq_rd_resp_data,
    input wire [1:0] aux_wr_valid,output wire [1:0] aux_wr_ready,input wire [63:0] aux_wr_addr,
    input wire [511:0] aux_wr_data,input wire [63:0] aux_wr_strb,input wire [1:0] aux_wr_last,
    input wire [3:0] aux_wr_priority,output wire adapter_rd_error,adapter_wr_error,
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

    encoder_e1_dma_r1_top u_dma(.*);
    dma_sram_adapter u_sram_adapter (
        .clk(clk),.rst_n(rst_n),
        .mem_rd_req_valid(mem_rd_req_valid),.mem_rd_req_ready(mem_rd_req_ready),
        .mem_rd_req_addr(mem_rd_req_addr),.mem_rd_req_tag(mem_rd_req_tag),
        .mem_rd_req_last(mem_rd_req_last),.mem_rd_resp_valid(mem_rd_resp_valid),
        .mem_rd_resp_data(mem_rd_resp_data),.mem_rd_resp_tag(mem_rd_resp_tag),
        .mem_rd_resp_last(mem_rd_resp_last),.rd_error_valid(adapter_rd_error),
        .rd_error_addr(adapter_rd_error_addr),.mem_wr_req_valid(mem_wr_req_valid),
        .mem_wr_req_ready(mem_wr_req_ready),.mem_wr_req_addr(mem_wr_req_addr),
        .mem_wr_req_data(mem_wr_req_data),.mem_wr_req_strb(mem_wr_req_strb),
        .wr_error_valid(adapter_wr_error),.wr_error_addr(adapter_wr_error_addr),
        .sysbus_cmd_valid(dma_sysbus_cmd_valid),.sysbus_cmd_ready(dma_sysbus_cmd_ready),
        .sysbus_cmd_read(dma_sysbus_cmd_read),.sysbus_cmd_addr(dma_sysbus_cmd_addr),
        .sysbus_cmd_wdata(dma_sysbus_cmd_wdata),.sysbus_cmd_wmask(dma_sysbus_cmd_wmask),
        .sysbus_rsp_valid(dma_sysbus_rsp_valid),.sysbus_rsp_ready(dma_sysbus_rsp_ready),
        .sysbus_rsp_rdata(dma_sysbus_rsp_rdata),.sysbus_rsp_err(dma_sysbus_rsp_err)
    );
    shared_sram_sysbus_bridge u_shared_sram_sysbus (
        .clk(clk),.rst_n(rst_n),
        .dma_sysbus_cmd_valid(dma_sysbus_cmd_valid),.dma_sysbus_cmd_ready(dma_sysbus_cmd_ready),
        .dma_sysbus_cmd_read(dma_sysbus_cmd_read),.dma_sysbus_cmd_addr(dma_sysbus_cmd_addr),
        .dma_sysbus_cmd_wdata(dma_sysbus_cmd_wdata),.dma_sysbus_cmd_wmask(dma_sysbus_cmd_wmask),
        .dma_sysbus_rsp_valid(dma_sysbus_rsp_valid),.dma_sysbus_rsp_ready(dma_sysbus_rsp_ready),
        .dma_sysbus_rsp_rdata(dma_sysbus_rsp_rdata),.dma_sysbus_rsp_err(dma_sysbus_rsp_err),
        .host_sysbus_cmd_valid(host_sysbus_cmd_valid),.host_sysbus_cmd_ready(host_sysbus_cmd_ready),
        .host_sysbus_cmd_read(host_sysbus_cmd_read),.host_sysbus_cmd_addr(host_sysbus_cmd_addr),
        .host_sysbus_cmd_wdata(host_sysbus_cmd_wdata),.host_sysbus_cmd_wmask(host_sysbus_cmd_wmask),
        .host_sysbus_rsp_valid(host_sysbus_rsp_valid),.host_sysbus_rsp_ready(host_sysbus_rsp_ready),
        .host_sysbus_rsp_rdata(host_sysbus_rsp_rdata),.host_sysbus_rsp_err(host_sysbus_rsp_err)
    );
endmodule
