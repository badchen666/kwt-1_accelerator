// Convert one aligned 32-byte logical port to the two 16-byte channels of
// shared_sram_512kbyte.  Read responses retain the logical request tag/last.
module dma_sram_adapter #(
    parameter SRAM_SIZE = 32'd524288
) (
    input  wire         clk,
    input  wire         rst_n,

    input  wire         mem_rd_req_valid,
    output wire         mem_rd_req_ready,
    input  wire [31:0]  mem_rd_req_addr,
    input  wire [7:0]   mem_rd_req_tag,
    input  wire         mem_rd_req_last,
    output reg          mem_rd_resp_valid,
    output wire [255:0] mem_rd_resp_data,
    output reg  [7:0]   mem_rd_resp_tag,
    output reg          mem_rd_resp_last,
    output wire         rd_error_valid,
    output wire [31:0]  rd_error_addr,

    input  wire         mem_wr_req_valid,
    output wire         mem_wr_req_ready,
    input  wire [31:0]  mem_wr_req_addr,
    input  wire [255:0] mem_wr_req_data,
    input  wire [31:0]  mem_wr_req_strb,
    output wire         wr_error_valid,
    output wire [31:0]  wr_error_addr,

    output wire         sram_r0_en,
    input  wire         sram_r0_ready,
    output wire [14:0]  sram_r0_addr,
    input  wire [127:0] sram_r0_rdata,
    output wire         sram_r1_en,
    input  wire         sram_r1_ready,
    output wire [14:0]  sram_r1_addr,
    input  wire [127:0] sram_r1_rdata,

    output wire         sram_w0_en,
    input  wire         sram_w0_ready,
    output wire [14:0]  sram_w0_addr,
    output wire [127:0] sram_w0_wdata,
    output wire [15:0]  sram_w0_wstrb,
    output wire         sram_w1_en,
    input  wire         sram_w1_ready,
    output wire [14:0]  sram_w1_addr,
    output wire [127:0] sram_w1_wdata,
    output wire [15:0]  sram_w1_wstrb
);
    wire rd_aligned = mem_rd_req_addr[4:0] == 5'd0;
    wire wr_aligned = mem_wr_req_addr[4:0] == 5'd0;
    wire rd_in_range = mem_rd_req_addr <= SRAM_SIZE - 32'd32;
    wire wr_in_range = mem_wr_req_addr <= SRAM_SIZE - 32'd32;
    wire rd_legal = rd_aligned && rd_in_range;
    wire wr_legal = wr_aligned && wr_in_range;
    wire rd_fire = mem_rd_req_valid && mem_rd_req_ready && rd_legal;

    assign rd_error_valid = mem_rd_req_valid && !rd_legal;
    assign rd_error_addr = mem_rd_req_addr;
    assign wr_error_valid = mem_wr_req_valid && !wr_legal;
    assign wr_error_addr = mem_wr_req_addr;

    // Every legal 32-byte access uses adjacent banks and is accepted in one
    // cycle.  Illegal requests are reported through *_error_valid and gated
    // off below; the DMA core rejects them before issuing a memory request.
    assign mem_rd_req_ready = 1'b1;
    assign sram_r0_en = mem_rd_req_valid && rd_legal;
    assign sram_r1_en = mem_rd_req_valid && rd_legal;
    assign sram_r0_addr = mem_rd_req_addr[18:4];
    assign sram_r1_addr = mem_rd_req_addr[18:4] + 1'b1;

    assign mem_wr_req_ready = 1'b1;
    assign sram_w0_en = mem_wr_req_valid && wr_legal;
    assign sram_w1_en = mem_wr_req_valid && wr_legal;
    assign sram_w0_addr = mem_wr_req_addr[18:4];
    assign sram_w1_addr = mem_wr_req_addr[18:4] + 1'b1;
    assign sram_w0_wdata = mem_wr_req_data[127:0];
    assign sram_w1_wdata = mem_wr_req_data[255:128];
    assign sram_w0_wstrb = mem_wr_req_strb[15:0];
    assign sram_w1_wstrb = mem_wr_req_strb[31:16];

    assign mem_rd_resp_data = {sram_r1_rdata, sram_r0_rdata};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            mem_rd_resp_valid <= 1'b0;
            mem_rd_resp_tag <= 8'd0;
            mem_rd_resp_last <= 1'b0;
        end else begin
            mem_rd_resp_valid <= rd_fire;
            if (rd_fire) begin
                mem_rd_resp_tag <= mem_rd_req_tag;
                mem_rd_resp_last <= mem_rd_req_last;
            end
        end
    end
endmodule
