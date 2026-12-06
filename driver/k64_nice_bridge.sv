`default_nettype none
// Same E203 NICE and native 32-bit SystemBus ports as the comparison platform.
module k64_nice_bridge (
    input  wire clk, rst_n,
    input  wire req_valid,
    output wire req_ready,
    input  wire [31:0] req_inst, req_rs1, req_rs2,
    output wire rsp_valid,
    input  wire rsp_ready,
    output wire [31:0] rsp_data,
    output wire rsp_error,
    input  wire commit_write,
    input  wire [31:0] commit_address, commit_data,
    input  wire [3:0] commit_mask,
    output wire dma_cmd_valid,
    input  wire dma_cmd_ready,
    output wire dma_cmd_read,
    output wire [31:0] dma_cmd_addr, dma_cmd_wdata,
    output wire [3:0] dma_cmd_wmask,
    input  wire dma_rsp_valid,
    output wire dma_rsp_ready,
    input  wire [31:0] dma_rsp_rdata,
    input  wire dma_rsp_err
);
    localparam IMAGE_BYTES = 322368;
    reg [31:0] watermark;
    always @(posedge clk) begin
        if (!rst_n) watermark <= 0;
        else if (commit_write && commit_address == 32'ha007f004 && commit_mask == 4'hf)
            watermark <= commit_data;
    end

    kse_eng_icb #(.LN_LANES(2), .SM_LANES(2), .DMA_BASE(32'ha0000000)) engine (
        .clk(clk), .rst_n(rst_n),
        .mmio_cmd_valid(req_valid), .mmio_cmd_ready(req_ready),
        .mmio_cmd_addr(req_rs1), .mmio_cmd_read(req_inst[25]),
        .mmio_cmd_wdata(req_rs2), .mmio_cmd_wmask(4'hf),
        .mmio_rsp_valid(rsp_valid), .mmio_rsp_ready(rsp_ready),
        .mmio_rsp_rdata(rsp_data), .mmio_rsp_err(rsp_error),
        .dma_cmd_valid(dma_cmd_valid), .dma_cmd_ready(dma_cmd_ready),
        .dma_cmd_addr(dma_cmd_addr), .dma_cmd_read(dma_cmd_read),
        .dma_cmd_wdata(dma_cmd_wdata), .dma_cmd_wmask(dma_cmd_wmask),
        .dma_rsp_valid(dma_rsp_valid), .dma_rsp_ready(dma_rsp_ready),
        .dma_rsp_rdata(dma_rsp_rdata), .dma_rsp_err(dma_rsp_err),
        .ldr_wptr(watermark), .ldr_base(32'd0), .ldr_wptr_valid(watermark != 0),
        .ldr_done(watermark == IMAGE_BYTES), .irq()
    );
`ifndef SYNTHESIS
    always @(posedge clk) if (rst_n && commit_write && commit_address == 32'ha007f004) begin
        if (commit_mask != 4'hf || commit_data > IMAGE_BYTES || commit_data < watermark)
            $fatal(1, "Illegal E203 K64 watermark");
    end
`endif
endmodule
`default_nettype wire
