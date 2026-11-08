// R2 integration: R1 DMA and arbiters connected to the real four-bank SRAM.
// Logical memory signals remain visible for protocol and response scoreboards.
module dma_r2_top (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         cmd_valid,
    output wire         cmd_ready,
    input  wire [31:0]  cmd_desc_addr,
    input  wire [1:0]   cmd_priority,
    input  wire         cmd_abort,
    output wire         busy,
    output wire         done_valid,
    output wire [15:0]  done_desc_id,
    output wire         done_chain,
    output wire         error_valid,
    output wire [7:0]   error_code,
    output wire [15:0]  error_desc_id,
    output wire [31:0]  error_addr,
    output wire [15:0]  completed_desc_id,

    output wire         mem_rd_req_valid,
    output wire         mem_rd_req_ready,
    output wire [31:0]  mem_rd_req_addr,
    output wire [7:0]   mem_rd_req_tag,
    output wire         mem_rd_req_last,
    output wire         mem_rd_resp_valid,
    output wire [255:0] mem_rd_resp_data,
    output wire [7:0]   mem_rd_resp_tag,
    output wire         mem_rd_resp_last,

    output wire         mem_wr_req_valid,
    output wire         mem_wr_req_ready,
    output wire [31:0]  mem_wr_req_addr,
    output wire [255:0] mem_wr_req_data,
    output wire [31:0]  mem_wr_req_strb,
    output wire         mem_wr_req_last,

    output wire         gen_rd_valid,
    input  wire         gen_rd_ready,
    output wire [255:0] gen_rd_data,
    output wire [31:0]  gen_rd_keep,
    output wire         gen_rd_last,
    input  wire         gen_wr_valid,
    output wire         gen_wr_ready,
    input  wire [255:0] gen_wr_data,
    input  wire [31:0]  gen_wr_strb,
    input  wire         gen_wr_last,

    input  wire [2:0]   aux_rd_valid,
    output wire [2:0]   aux_rd_ready,
    input  wire [95:0]  aux_rd_addr,
    input  wire [23:0]  aux_rd_tag,
    input  wire [2:0]   aux_rd_last,
    input  wire [5:0]   aux_rd_priority,
    input  wire [2:0]   aux_rd_credit,
    output wire [2:0]   aux_rd_resp_valid,
    output wire [255:0] aux_rd_resp_data,
    output wire [7:0]   aux_rd_resp_tag,
    output wire         aux_rd_resp_last,

    input  wire [2:0]   aux_wr_valid,
    output wire [2:0]   aux_wr_ready,
    input  wire [95:0]  aux_wr_addr,
    input  wire [767:0] aux_wr_data,
    input  wire [95:0]  aux_wr_strb,
    input  wire [2:0]   aux_wr_last,
    input  wire [5:0]   aux_wr_priority,
    output wire         adapter_rd_error,
    output wire         adapter_wr_error
);
    wire sram_r0_en, sram_r0_ready, sram_r1_en, sram_r1_ready;
    wire [14:0] sram_r0_addr, sram_r1_addr;
    wire [127:0] sram_r0_rdata, sram_r1_rdata;
    wire sram_w0_en, sram_w0_ready, sram_w1_en, sram_w1_ready;
    wire [14:0] sram_w0_addr, sram_w1_addr;
    wire [127:0] sram_w0_wdata, sram_w1_wdata;
    wire [15:0] sram_w0_wstrb, sram_w1_wstrb;
    wire [31:0] adapter_rd_error_addr, adapter_wr_error_addr;

    dma_r1_top u_dma (
        .clk(clk), .rst_n(rst_n),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready),
        .cmd_desc_addr(cmd_desc_addr), .cmd_priority(cmd_priority),
        .cmd_abort(cmd_abort), .busy(busy), .done_valid(done_valid),
        .done_desc_id(done_desc_id), .done_chain(done_chain),
        .error_valid(error_valid), .error_code(error_code),
        .error_desc_id(error_desc_id), .error_addr(error_addr),
        .completed_desc_id(completed_desc_id),
        .mem_rd_req_valid(mem_rd_req_valid), .mem_rd_req_ready(mem_rd_req_ready),
        .mem_rd_req_addr(mem_rd_req_addr), .mem_rd_req_tag(mem_rd_req_tag),
        .mem_rd_req_last(mem_rd_req_last), .mem_rd_resp_valid(mem_rd_resp_valid),
        .mem_rd_resp_data(mem_rd_resp_data), .mem_rd_resp_tag(mem_rd_resp_tag),
        .mem_rd_resp_last(mem_rd_resp_last),
        .mem_wr_req_valid(mem_wr_req_valid), .mem_wr_req_ready(mem_wr_req_ready),
        .mem_wr_req_addr(mem_wr_req_addr), .mem_wr_req_data(mem_wr_req_data),
        .mem_wr_req_strb(mem_wr_req_strb), .mem_wr_req_last(mem_wr_req_last),
        .gen_rd_valid(gen_rd_valid), .gen_rd_ready(gen_rd_ready),
        .gen_rd_data(gen_rd_data), .gen_rd_keep(gen_rd_keep),
        .gen_rd_last(gen_rd_last), .gen_wr_valid(gen_wr_valid),
        .gen_wr_ready(gen_wr_ready), .gen_wr_data(gen_wr_data),
        .gen_wr_strb(gen_wr_strb), .gen_wr_last(gen_wr_last),
        .aux_rd_valid(aux_rd_valid), .aux_rd_ready(aux_rd_ready),
        .aux_rd_addr(aux_rd_addr), .aux_rd_tag(aux_rd_tag),
        .aux_rd_last(aux_rd_last), .aux_rd_priority(aux_rd_priority),
        .aux_rd_credit(aux_rd_credit), .aux_rd_resp_valid(aux_rd_resp_valid),
        .aux_rd_resp_data(aux_rd_resp_data), .aux_rd_resp_tag(aux_rd_resp_tag),
        .aux_rd_resp_last(aux_rd_resp_last),
        .aux_wr_valid(aux_wr_valid), .aux_wr_ready(aux_wr_ready),
        .aux_wr_addr(aux_wr_addr), .aux_wr_data(aux_wr_data),
        .aux_wr_strb(aux_wr_strb), .aux_wr_last(aux_wr_last),
        .aux_wr_priority(aux_wr_priority)
    );

    dma_sram_adapter u_sram_adapter (
        .clk(clk), .rst_n(rst_n),
        .mem_rd_req_valid(mem_rd_req_valid), .mem_rd_req_ready(mem_rd_req_ready),
        .mem_rd_req_addr(mem_rd_req_addr), .mem_rd_req_tag(mem_rd_req_tag),
        .mem_rd_req_last(mem_rd_req_last), .mem_rd_resp_valid(mem_rd_resp_valid),
        .mem_rd_resp_data(mem_rd_resp_data), .mem_rd_resp_tag(mem_rd_resp_tag),
        .mem_rd_resp_last(mem_rd_resp_last),
        .rd_error_valid(adapter_rd_error), .rd_error_addr(adapter_rd_error_addr),
        .mem_wr_req_valid(mem_wr_req_valid), .mem_wr_req_ready(mem_wr_req_ready),
        .mem_wr_req_addr(mem_wr_req_addr), .mem_wr_req_data(mem_wr_req_data),
        .mem_wr_req_strb(mem_wr_req_strb),
        .wr_error_valid(adapter_wr_error), .wr_error_addr(adapter_wr_error_addr),
        .sram_r0_en(sram_r0_en), .sram_r0_ready(sram_r0_ready),
        .sram_r0_addr(sram_r0_addr), .sram_r0_rdata(sram_r0_rdata),
        .sram_r1_en(sram_r1_en), .sram_r1_ready(sram_r1_ready),
        .sram_r1_addr(sram_r1_addr), .sram_r1_rdata(sram_r1_rdata),
        .sram_w0_en(sram_w0_en), .sram_w0_ready(sram_w0_ready),
        .sram_w0_addr(sram_w0_addr), .sram_w0_wdata(sram_w0_wdata),
        .sram_w0_wstrb(sram_w0_wstrb), .sram_w1_en(sram_w1_en),
        .sram_w1_ready(sram_w1_ready), .sram_w1_addr(sram_w1_addr),
        .sram_w1_wdata(sram_w1_wdata), .sram_w1_wstrb(sram_w1_wstrb)
    );

    shared_sram_512kbyte u_shared_sram (
        .clk(clk),
        .r0_en(sram_r0_en), .r0_ready(sram_r0_ready),
        .r0_addr(sram_r0_addr), .r0_rdata(sram_r0_rdata),
        .r1_en(sram_r1_en), .r1_ready(sram_r1_ready),
        .r1_addr(sram_r1_addr), .r1_rdata(sram_r1_rdata),
        .w0_en(sram_w0_en), .w0_ready(sram_w0_ready),
        .w0_addr(sram_w0_addr), .w0_wdata(sram_w0_wdata),
        .w0_wstrb(sram_w0_wstrb), .w1_en(sram_w1_en),
        .w1_ready(sram_w1_ready), .w1_addr(sram_w1_addr),
        .w1_wdata(sram_w1_wdata), .w1_wstrb(sram_w1_wstrb)
    );
endmodule
