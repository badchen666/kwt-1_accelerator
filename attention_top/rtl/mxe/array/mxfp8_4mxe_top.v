// Two 2-lane MXE arrays with identical double-bank activation and weight
// reuse buffers. Each buffer entry contains two independent 32-element
// MXFP8 blocks and their two scales; depth remains 128 entries per bank.
//
// The external 512 KiB shared SRAM is the system main memory and the DMA
// data source.  The on-chip buffers are software-managed reuse buffers,
// not hardware caches: they have no tags, replacement or coherence logic.
// E203 configures the DMA and computation schedule; the DMA explicitly
// fills an inactive bank while the other bank supplies the MXE arrays.
//
// Activation mapping: up to 64 two-row groups x four K blocks = 256 logical
// entries; an individual resident chunk is limited to 128 entries per bank.
// Weight mapping follows the same two-column-tile rule. There is no per-MXE
// row buffer or load/reuse state machine.
module mxfp8_4mxe_top #(
    parameter K_MAX = 128,
    parameter N_MAX = 64,
    parameter NUM_MXE = 2,
    parameter MXE_LANES = 2,
    parameter K_BLOCKS = (K_MAX + 31) / 32,
    parameter N_TILES = (N_MAX + MXE_LANES - 1) / MXE_LANES,
    parameter CACHE_DEPTH = K_BLOCKS * N_TILES,
    parameter CACHE_ADDR_W = (CACHE_DEPTH <= 1) ? 1 : $clog2(CACHE_DEPTH)
) (
    input  wire                              clk,
    input  wire                              rst_n,

    // Compute-side buffer read schedule.  Each valid beat reads one entry
    // from the active activation bank and one from the active weight bank.
    input  wire                              valid_in,
    input  wire                              last_in,

    // DMA fill interface from the 512 KiB shared SRAM.  Each write entry
    // contains four activation rows and their scales.
    input  wire [NUM_MXE*32*8-1:0]           activation_in,
    input  wire [NUM_MXE*8-1:0]              scale_activation_in,
    input  wire                              activation_reuse_buffer_wr_en,
    input  wire                              activation_reuse_buffer_wr_bank,
    input  wire [CACHE_ADDR_W-1:0]           activation_reuse_buffer_wr_addr,
    // Compute-side activation bank selection and four-row-group base.
    input  wire                              activation_reuse_buffer_bank,
    input  wire [CACHE_ADDR_W-1:0]           activation_reuse_buffer_rd_base,

    // DMA fill interface from the 512 KiB shared SRAM.  Each write entry
    // contains four weight columns; reads are broadcast to all MXEs.
    input  wire [MXE_LANES*32*8-1:0]         weight_in,
    input  wire [MXE_LANES*8-1:0]            scale_weight_in,
    input  wire                              weight_reuse_buffer_wr_en,
    input  wire                              weight_reuse_buffer_wr_bank,
    input  wire [CACHE_ADDR_W-1:0]           weight_reuse_buffer_wr_addr,
    // Compute-side weight bank selection and four-column-tile base.
    input  wire                              weight_reuse_buffer_bank,
    input  wire [CACHE_ADDR_W-1:0]           weight_reuse_buffer_rd_base,

    // Matrix-command-stable output format and tile metadata.  Metadata is
    // delayed alongside the arithmetic pipeline to the ACC65/FP32 outputs.
    input  wire                              result_fmt,
    input  wire [5:0]                        tile_row_group,
    input  wire [6:0]                        tile_col_tile,
    input  wire [3:0]                        tile_row_valid,
    input  wire [3:0]                        tile_col_valid,
    input  wire                              tile_last,

    output wire [NUM_MXE*MXE_LANES*32-1:0]   data_out,
    output wire [NUM_MXE-1:0]                valid_out,
    output wire [NUM_MXE*MXE_LANES*65-1:0]   acc65_sum_out,
    output wire [NUM_MXE*MXE_LANES-1:0]      acc65_is_nan,
    output wire [NUM_MXE*MXE_LANES-1:0]      acc65_is_overflow,
    output wire                              acc65_valid_out,
    output wire [5:0]                        acc65_row_group,
    output wire [6:0]                        acc65_col_tile,
    output wire [3:0]                        acc65_row_valid,
    output wire [3:0]                        acc65_col_valid,
    output wire                              acc65_last,
    output wire [5:0]                        fp32_row_group,
    output wire [6:0]                        fp32_col_tile,
    output wire [3:0]                        fp32_row_valid,
    output wire [3:0]                        fp32_col_valid,
    output wire                              fp32_last
);

// Split the arithmetic clock from the independently clocked reuse banks.
reg [10:0] compute_tokens;
always @(posedge clk or negedge rst_n) begin
    if(!rst_n) compute_tokens <= 11'b0;
    else compute_tokens <= {compute_tokens[9:0],valid_in};
end
wire compute_clk;
encoder_module_clk_gate #(.HOLD_CYCLES(0)) u_compute_clk_gate (
    .clk(clk),.rst_n(rst_n),.test_en(1'b0),
    .wake(valid_in || (|compute_tokens)),.gclk(compute_clk),.clock_enabled());
localparam DATA_W  = 32 * 8;
localparam SCALE_W = 8;

initial begin
    if (NUM_MXE != 2 || MXE_LANES != 2) begin
        $display("ERROR: 2x2 project requires NUM_MXE=2 and MXE_LANES=2");
        $finish;
    end
    if (CACHE_DEPTH > 128) begin
        $display("ERROR: each 528-bit reuse buffer bank supports at most 128 entries");
        $finish;
    end
end

reg                           valid_d1;
reg                           last_d1;
reg [CACHE_ADDR_W-1:0]        cache_rd_offset;

wire [CACHE_ADDR_W-1:0]       activation_reuse_buffer_rd_addr;
wire [CACHE_ADDR_W-1:0]       weight_reuse_buffer_rd_addr;
wire [NUM_MXE*DATA_W-1:0]     cached_activation;
wire [NUM_MXE*SCALE_W-1:0]    cached_scale_activation;
wire [MXE_LANES*DATA_W-1:0]   cached_weight;
wire [MXE_LANES*SCALE_W-1:0]  cached_scale_weight;

assign activation_reuse_buffer_rd_addr = activation_reuse_buffer_rd_base + cache_rd_offset;
assign weight_reuse_buffer_rd_addr     = weight_reuse_buffer_rd_base + cache_rd_offset;

// The command stream marks the actual final K block with last_in.  Using
// that marker instead of the K_MAX-derived constant supports both K=64 and
// K=256 without changing the 128-entry physical buffer geometry.
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        cache_rd_offset <= {CACHE_ADDR_W{1'b0}};
    end else if (valid_in) begin
        if (last_in)
            cache_rd_offset <= {CACHE_ADDR_W{1'b0}};
        else
            cache_rd_offset <= cache_rd_offset + 1'b1;
    end
end

// Match the one-cycle synchronous SRAM latency.  Cached activation and
// weight data then enter all four arithmetic arrays in the same cycle.
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        valid_d1 <= 1'b0;
        last_d1  <= 1'b0;
    end else begin
        valid_d1 <= valid_in;
        last_d1  <= last_in;
    end
end

// The activation buffer intentionally uses the same implementation and
// geometry as the weight buffer: 1056 bits x 128 entries per bank.
mxfp8_weight_cache #(
    .LANES(NUM_MXE),
    .BLOCK_FP8_NUM(32),
    .DEPTH(CACHE_DEPTH),
    .ADDR_W(CACHE_ADDR_W)
) u_activation_reuse_buffer (
    .clk(clk),
    .rst_n(rst_n),
    .wr_en(activation_reuse_buffer_wr_en),
    .wr_bank(activation_reuse_buffer_wr_bank),
    .wr_addr(activation_reuse_buffer_wr_addr),
    .wr_weight(activation_in),
    .wr_scale_weight(scale_activation_in),
    .rd_en(valid_in),
    .rd_bank(activation_reuse_buffer_bank),
    .rd_addr(activation_reuse_buffer_rd_addr),
    .rd_weight(cached_activation),
    .rd_scale_weight(cached_scale_activation)
);

mxfp8_weight_cache #(
    .LANES(MXE_LANES),
    .BLOCK_FP8_NUM(32),
    .DEPTH(CACHE_DEPTH),
    .ADDR_W(CACHE_ADDR_W)
) u_weight_cache (
    .clk(clk),
    .rst_n(rst_n),
    .wr_en(weight_reuse_buffer_wr_en),
    .wr_bank(weight_reuse_buffer_wr_bank),
    .wr_addr(weight_reuse_buffer_wr_addr),
    .wr_weight(weight_in),
    .wr_scale_weight(scale_weight_in),
    .rd_en(valid_in),
    .rd_bank(weight_reuse_buffer_bank),
    .rd_addr(weight_reuse_buffer_rd_addr),
    .rd_weight(cached_weight),
    .rd_scale_weight(cached_scale_weight)
);

// Tile metadata follows top valid_d1, block-dot valid_pipe[4], the
// stream block_valid_d1 register, and the final accumulator register.
// Eight metadata stages are therefore required from the external issue beat
// to ACC65; FP32 adds the finalizer's valid_d1/valid_d2 stages.
reg [21:0] meta_pipe [0:7];
reg [21:0] fp32_meta_d1, fp32_meta_d2;
integer meta_stage;
reg [9:0] meta_valid_pipe;
always @(posedge compute_clk or negedge rst_n) begin
    if(!rst_n) meta_valid_pipe <= 10'b0;
    else meta_valid_pipe <= {meta_valid_pipe[8:0],valid_in};
end
always @(posedge compute_clk) begin
    if(valid_in) meta_pipe[0] <= {tile_row_group,tile_col_tile,tile_row_valid,tile_col_valid,tile_last};
    for(meta_stage=1;meta_stage<8;meta_stage=meta_stage+1)
        if(meta_valid_pipe[meta_stage-1]) meta_pipe[meta_stage] <= meta_pipe[meta_stage-1];
    if(meta_valid_pipe[7]) fp32_meta_d1 <= meta_pipe[7];
    if(meta_valid_pipe[8]) fp32_meta_d2 <= fp32_meta_d1;
end

assign {acc65_row_group, acc65_col_tile, acc65_row_valid,
        acc65_col_valid, acc65_last} = meta_pipe[7];
assign {fp32_row_group, fp32_col_tile, fp32_row_valid,
        fp32_col_valid, fp32_last} = fp32_meta_d2;

// The four arithmetic arrays are grouped separately from both reuse buffers.
// valid_d1/last_d1 align the buffer outputs with the arithmetic module inputs.
mxfp8_4mxe #(
    .NUM_MXE(NUM_MXE),
    .MXE_LANES(MXE_LANES)
) u_mxfp8_4mxe (
    .clk(compute_clk),
    .rst_n(rst_n),
    .valid_in(valid_d1),
    .last_in(last_d1),
    .result_fmt(result_fmt),
    .activation_in(cached_activation),
    .scale_activation_in(cached_scale_activation),
    .weight_in(cached_weight),
    .scale_weight_in(cached_scale_weight),
    .data_out(data_out),
    .valid_out(valid_out),
    .acc65_sum_out(acc65_sum_out),
    .acc65_is_nan(acc65_is_nan),
    .acc65_is_overflow(acc65_is_overflow),
    .acc65_valid_out(acc65_valid_out)
);

endmodule
