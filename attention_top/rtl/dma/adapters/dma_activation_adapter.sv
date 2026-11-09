// Shared-SRAM MXFP8 blocks to Activation reuse-buffer entries.
// Activation and Weight buffers share the same configurable entry geometry;
// the 2x2 implementation packs two blocks into each 528-bit entry.
module dma_activation_adapter #(
    parameter SRAM_SIZE = 32'd524288,
    parameter BLOCKS_PER_ENTRY = 2
) (
    input  wire         clk,
    input  wire         rst_n,

    input  wire         start_valid,
    output wire         start_ready,
    input  wire [31:0]  cfg_src_base,
    input  wire [31:0]  cfg_src_stride,
    input  wire [15:0]  cfg_block_count,
    input  wire         cfg_dst_bank,
    input  wire [6:0]   cfg_dst_entry,
    input  wire [1:0]   cfg_priority,
    input  wire         buffer_active_bank,
    input  wire         abort,
    output wire         busy,
    output wire         done_valid,
    output wire         error_valid,
    output wire [7:0]   error_code,
    output wire [31:0]  error_addr,

    output wire         mem_rd_req_valid,
    input  wire         mem_rd_req_ready,
    output wire [31:0]  mem_rd_req_addr,
    output wire         mem_rd_req_last,
    output wire [1:0]   mem_rd_req_priority,
    output wire         mem_rd_req_credit,
    input  wire         mem_rd_resp_valid,
    input  wire [255:0] mem_rd_resp_data,
    input  wire         mem_rd_resp_last,

    output wire         fill_valid,
    output wire         fill_bank,
    output wire [6:0]   fill_entry,
    output wire [BLOCKS_PER_ENTRY*256-1:0] fill_data,
    output wire [BLOCKS_PER_ENTRY*8-1:0] fill_scale,
    output wire         fill_last
);

    dma_weight_adapter #(
        .SRAM_SIZE(SRAM_SIZE),
        .BLOCKS_PER_ENTRY(BLOCKS_PER_ENTRY)
    ) u_entry_adapter (
        .clk(clk), .rst_n(rst_n),
        .start_valid(start_valid), .start_ready(start_ready),
        .cfg_src_base(cfg_src_base), .cfg_src_stride(cfg_src_stride),
        .cfg_block_count(cfg_block_count), .cfg_dst_bank(cfg_dst_bank),
        .cfg_dst_entry(cfg_dst_entry), .cfg_priority(cfg_priority),
        .buffer_active_bank(buffer_active_bank), .abort(abort),
        .busy(busy), .done_valid(done_valid),
        .error_valid(error_valid), .error_code(error_code),
        .error_addr(error_addr),
        .mem_rd_req_valid(mem_rd_req_valid), .mem_rd_req_ready(mem_rd_req_ready),
        .mem_rd_req_addr(mem_rd_req_addr), .mem_rd_req_last(mem_rd_req_last),
        .mem_rd_req_priority(mem_rd_req_priority),
        .mem_rd_req_credit(mem_rd_req_credit),
        .mem_rd_resp_valid(mem_rd_resp_valid), .mem_rd_resp_data(mem_rd_resp_data),
        .mem_rd_resp_last(mem_rd_resp_last),
        .fill_valid(fill_valid), .fill_bank(fill_bank), .fill_entry(fill_entry),
        .fill_data(fill_data), .fill_scale(fill_scale), .fill_last(fill_last)
    );

endmodule
