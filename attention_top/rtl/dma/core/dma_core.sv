// R1 DMA core top-level.  The external interface is unchanged; task control,
// descriptor parsing, online transfer and bus boundaries are separate modules.
module dma_core #(
    parameter SRAM_SIZE = 32'd524288,
    parameter MAX_DESC_PER_CHAIN = 6'd16
) (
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

    output wire         desc_rd_req_valid,
    input  wire         desc_rd_req_ready,
    output wire [31:0]  desc_rd_req_addr,
    input  wire         desc_rd_resp_valid,
    input  wire [255:0] desc_rd_resp_data,

    output wire         gen_rd_req_valid,
    input  wire         gen_rd_req_ready,
    output wire [31:0]  gen_rd_req_addr,
    output wire         gen_rd_req_last,
    output wire [1:0]   gen_rd_req_priority,
    output wire         gen_rd_req_credit,
    input  wire         gen_rd_resp_valid,
    input  wire [255:0] gen_rd_resp_data,
    input  wire         gen_rd_resp_last,

    output wire         gen_rd_valid,
    input  wire         gen_rd_ready,
    output wire [255:0] gen_rd_data,
    output wire [31:0]  gen_rd_keep,
    output wire         gen_rd_last,

    output wire         gen_wr_req_valid,
    input  wire         gen_wr_req_ready,
    output wire [31:0]  gen_wr_req_addr,
    output wire [255:0] gen_wr_req_data,
    output wire [31:0]  gen_wr_req_strb,
    output wire         gen_wr_req_last,
    output wire [1:0]   gen_wr_req_priority,
    input  wire         gen_wr_valid,
    output wire         gen_wr_ready,
    input  wire [255:0] gen_wr_data,
    input  wire [31:0]  gen_wr_strb,
    input  wire         gen_wr_last
);
    wire parser_start_valid, parser_start_ready, parser_busy;
    wire [31:0] parser_start_addr;
    wire [5:0] parser_chain_count;
    wire parser_result_valid;
    wire [31:0] parser_w0, parser_w1, parser_w2, parser_w3;
    wire [31:0] parser_w4, parser_w5, parser_w6, parser_w7;
    wire parser_error_valid;
    wire [7:0] parser_error_code;
    wire [15:0] parser_error_desc_id;
    wire [31:0] parser_error_addr;

    wire [31:0] cfg_w0, cfg_w1, cfg_w2, cfg_w3, cfg_w4, cfg_w5, cfg_w6, cfg_w7;
    wire pipe_start_valid, pipe_start_ready, pipe_busy;
    wire pipe_done_valid, pipe_error_valid;
    wire [7:0] pipe_error_code;
    wire [31:0] pipe_error_addr;
    wire abort;

    wire parser_req_valid, parser_req_ready;
    wire [31:0] parser_req_addr;
    wire parser_resp_valid;
    wire pipe_req_valid, pipe_req_ready;
    wire [31:0] pipe_req_addr;
    wire pipe_req_last, pipe_req_credit;
    wire [1:0] pipe_req_priority;
    wire pipe_resp_valid, pipe_resp_last;
    wire wr_active, wr_last, wr_beat_fire;
    wire [31:0] wr_addr;
    wire [1:0] wr_priority;

    dma_task_cfg_regs u_task_cfg_regs (
        .clk(clk), .rst_n(rst_n),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready),
        .cmd_desc_addr(cmd_desc_addr), .cmd_priority(cmd_priority),
        .cmd_abort(cmd_abort), .busy(busy),
        .done_valid(done_valid), .done_desc_id(done_desc_id),
        .done_chain(done_chain), .error_valid(error_valid),
        .error_code(error_code), .error_desc_id(error_desc_id),
        .error_addr(error_addr), .completed_desc_id(completed_desc_id),
        .parser_start_valid(parser_start_valid),
        .parser_start_ready(parser_start_ready),
        .parser_start_addr(parser_start_addr),
        .parser_chain_count(parser_chain_count), .parser_busy(parser_busy),
        .parser_result_valid(parser_result_valid),
        .parser_w0(parser_w0), .parser_w1(parser_w1),
        .parser_w2(parser_w2), .parser_w3(parser_w3),
        .parser_w4(parser_w4), .parser_w5(parser_w5),
        .parser_w6(parser_w6), .parser_w7(parser_w7),
        .parser_error_valid(parser_error_valid),
        .parser_error_code(parser_error_code),
        .parser_error_desc_id(parser_error_desc_id),
        .parser_error_addr(parser_error_addr),
        .pipe_start_valid(pipe_start_valid),
        .pipe_start_ready(pipe_start_ready), .pipe_busy(pipe_busy),
        .pipe_done_valid(pipe_done_valid),
        .pipe_error_valid(pipe_error_valid),
        .pipe_error_code(pipe_error_code), .pipe_error_addr(pipe_error_addr),
        .cfg_w0(cfg_w0), .cfg_w1(cfg_w1), .cfg_w2(cfg_w2), .cfg_w3(cfg_w3),
        .cfg_w4(cfg_w4), .cfg_w5(cfg_w5), .cfg_w6(cfg_w6), .cfg_w7(cfg_w7),
        .abort(abort)
    );

    dma_desc_parser #(
        .SRAM_SIZE(SRAM_SIZE), .MAX_DESC_PER_CHAIN(MAX_DESC_PER_CHAIN)
    ) u_desc_parser (
        .clk(clk), .rst_n(rst_n),
        .start_valid(parser_start_valid), .start_ready(parser_start_ready),
        .start_addr(parser_start_addr), .chain_count(parser_chain_count),
        .abort(abort), .busy(parser_busy),
        .result_valid(parser_result_valid),
        .d_w0(parser_w0), .d_w1(parser_w1), .d_w2(parser_w2), .d_w3(parser_w3),
        .d_w4(parser_w4), .d_w5(parser_w5), .d_w6(parser_w6), .d_w7(parser_w7),
        .error_valid(parser_error_valid), .error_code(parser_error_code),
        .error_desc_id(parser_error_desc_id), .error_addr(parser_error_addr),
        .mem_req_valid(parser_req_valid), .mem_req_ready(parser_req_ready),
        .mem_req_addr(parser_req_addr), .mem_resp_valid(parser_resp_valid),
        .mem_resp_data(desc_rd_resp_data)
    );

    dma_online_pipeline u_online_pipeline (
        .clk(clk), .rst_n(rst_n),
        .start_valid(pipe_start_valid), .start_ready(pipe_start_ready),
        .abort(abort),
        .cfg_w0(cfg_w0), .cfg_w1(cfg_w1), .cfg_w2(cfg_w2),
        .cfg_w3(cfg_w3), .cfg_w4(cfg_w4), .cfg_w5(cfg_w5),
        .busy(pipe_busy), .done_valid(pipe_done_valid),
        .error_valid(pipe_error_valid), .error_code(pipe_error_code),
        .error_addr(pipe_error_addr),
        .gen_rd_req_valid(pipe_req_valid), .gen_rd_req_ready(pipe_req_ready),
        .gen_rd_req_addr(pipe_req_addr), .gen_rd_req_last(pipe_req_last),
        .gen_rd_req_priority(pipe_req_priority),
        .gen_rd_req_credit(pipe_req_credit),
        .gen_rd_resp_valid(pipe_resp_valid),
        .gen_rd_resp_data(gen_rd_resp_data), .gen_rd_resp_last(pipe_resp_last),
        .gen_rd_valid(gen_rd_valid), .gen_rd_ready(gen_rd_ready),
        .gen_rd_data(gen_rd_data), .gen_rd_keep(gen_rd_keep),
        .gen_rd_last(gen_rd_last),
        .wr_active(wr_active), .wr_addr(wr_addr), .wr_last(wr_last),
        .wr_priority(wr_priority), .wr_beat_fire(wr_beat_fire),
        .gen_wr_strb(gen_wr_strb), .gen_wr_last(gen_wr_last)
    );

    dma_r_itf u_r_itf (
        .parser_req_valid(parser_req_valid), .parser_req_ready(parser_req_ready),
        .parser_req_addr(parser_req_addr), .parser_resp_valid(parser_resp_valid),
        .pipe_req_valid(pipe_req_valid), .pipe_req_ready(pipe_req_ready),
        .pipe_req_addr(pipe_req_addr), .pipe_req_last(pipe_req_last),
        .pipe_req_priority(pipe_req_priority), .pipe_req_credit(pipe_req_credit),
        .pipe_resp_valid(pipe_resp_valid), .pipe_resp_last(gen_rd_resp_last),
        .desc_req_valid(desc_rd_req_valid), .desc_req_ready(desc_rd_req_ready),
        .desc_req_addr(desc_rd_req_addr), .desc_resp_valid(desc_rd_resp_valid),
        .gen_req_valid(gen_rd_req_valid), .gen_req_ready(gen_rd_req_ready),
        .gen_req_addr(gen_rd_req_addr), .gen_req_last(gen_rd_req_last),
        .gen_req_priority(gen_rd_req_priority),
        .gen_req_credit(gen_rd_req_credit), .gen_resp_valid(gen_rd_resp_valid),
        .gen_resp_last(pipe_resp_last)
    );

    dma_w_itf u_w_itf (
        .pipe_active(wr_active), .pipe_addr(wr_addr), .pipe_last(wr_last),
        .pipe_priority(wr_priority), .pipe_beat_fire(wr_beat_fire),
        .gen_wr_valid(gen_wr_valid), .gen_wr_ready(gen_wr_ready),
        .gen_wr_data(gen_wr_data), .gen_wr_strb(gen_wr_strb),
        .mem_req_valid(gen_wr_req_valid), .mem_req_ready(gen_wr_req_ready),
        .mem_req_addr(gen_wr_req_addr), .mem_req_data(gen_wr_req_data),
        .mem_req_strb(gen_wr_req_strb), .mem_req_last(gen_wr_req_last),
        .mem_req_priority(gen_wr_req_priority)
    );
endmodule
