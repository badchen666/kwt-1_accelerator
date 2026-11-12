// Parameterized independent lanes, each with two single-port synchronous SRAM banks.
// This 2x2 project uses two lanes per physical SRAM group, halving entry width.
// A write loads one complete {scale, 32 x MXFP8} entry in every lane.  The
// selected read bank is registered with the read so an active-bank switch on
// the following cycle cannot corrupt an in-flight block.
module mxfp8_weight_cache #(
    parameter LANES         = 2,
    parameter BLOCK_FP8_NUM = 32,
    parameter DEPTH         = 128,
    parameter ADDR_W        = $clog2(DEPTH)
) (
    input  wire                          clk,
    input  wire                          rst_n,
    input  wire                          wr_en,
    input  wire                          wr_bank,
    input  wire [ADDR_W-1:0]             wr_addr,
    input  wire [LANES*BLOCK_FP8_NUM*8-1:0] wr_weight,
    input  wire [LANES*8-1:0]            wr_scale_weight,
    input  wire                          rd_en,
    input  wire                          rd_bank,
    input  wire [ADDR_W-1:0]             rd_addr,
    output wire [LANES*BLOCK_FP8_NUM*8-1:0] rd_weight,
    output wire [LANES*8-1:0]            rd_scale_weight
);

localparam DATA_W  = BLOCK_FP8_NUM * 8;
localparam SCALE_W = 8;
localparam ENTRY_W = DATA_W + SCALE_W;

initial begin
    if (LANES < 2 || (LANES % 2) != 0) begin
        $display("ERROR: mxfp8_weight_cache LANES must be a positive multiple of 2");
        $finish;
    end
end

wire [LANES*ENTRY_W-1:0] bank0_dout;
wire [LANES*ENTRY_W-1:0] bank1_dout;
wire [LANES*ENTRY_W-1:0] selected_dout;
reg                     rd_bank_d1;

always @(posedge clk or negedge rst_n) begin
    if (!rst_n)
        rd_bank_d1 <= 1'b0;
    else if (rd_en)
        rd_bank_d1 <= rd_bank;
end

assign selected_dout = rd_bank_d1 ? bank1_dout : bank0_dout;

localparam GROUP_LANES = 2;
localparam GROUP_W     = GROUP_LANES * ENTRY_W;

wire bank0_write = wr_en && !wr_bank;
wire bank1_write = wr_en &&  wr_bank;
wire bank0_read  = rd_en && !rd_bank;
wire bank1_read  = rd_en &&  rd_bank;

// Software must not read and write the same bank in one cycle.  Write
// priority is only a deterministic hardware fallback, not a supported
// conflict-resolution protocol.
wire bank0_clk;
encoder_module_clk_gate #(.HOLD_CYCLES(0)) u_bank0_clk_gate (
    .clk(clk),.rst_n(rst_n),.test_en(1'b0),.wake(bank0_write || bank0_read),
    .gclk(bank0_clk),.clock_enabled());
wire bank1_clk;
encoder_module_clk_gate #(.HOLD_CYCLES(0)) u_bank1_clk_gate (
    .clk(clk),.rst_n(rst_n),.test_en(1'b0),.wake(bank1_write || bank1_read),
    .gclk(bank1_clk),.clock_enabled());
wire bank0_csb = !(bank0_write || bank0_read);
wire bank1_csb = !(bank1_write || bank1_read);
wire bank0_web = !bank0_write;
wire bank1_web = !bank1_write;
wire [ADDR_W-1:0] bank0_addr = bank0_write ? wr_addr : bank0_read ? rd_addr : {ADDR_W{1'b0}};
wire [ADDR_W-1:0] bank1_addr = bank1_write ? wr_addr : bank1_read ? rd_addr : {ADDR_W{1'b0}};

genvar group;
genvar lane;
generate
    for (group = 0; group < LANES; group = group + GROUP_LANES) begin : g_lane_group
        wire [GROUP_W-1:0] group_din;
        for (lane = 0; lane < GROUP_LANES; lane = lane + 1) begin : g_pack
            assign group_din[lane*ENTRY_W +: ENTRY_W] =
                {wr_scale_weight[(group+lane)*SCALE_W +: SCALE_W],
                 wr_weight[(group+lane)*DATA_W +: DATA_W]};
        end

        mxfp8_weight_cache_sram #(
            .LANES(GROUP_LANES),
            .ENTRY_W(ENTRY_W),
            .ADDR_W(ADDR_W),
            .DEPTH(DEPTH)
        ) u_bank0 (
            .clk(bank0_clk),
            .csb(bank0_csb),
            .web(bank0_web),
            .addr(bank0_addr),
            .din(bank0_write ? group_din : {GROUP_W{1'b0}}),
            .dout(bank0_dout[group*ENTRY_W +: GROUP_W])
        );

        mxfp8_weight_cache_sram #(
            .LANES(GROUP_LANES),
            .ENTRY_W(ENTRY_W),
            .ADDR_W(ADDR_W),
            .DEPTH(DEPTH)
        ) u_bank1 (
            .clk(bank1_clk),
            .csb(bank1_csb),
            .web(bank1_web),
            .addr(bank1_addr),
            .din(bank1_write ? group_din : {GROUP_W{1'b0}}),
            .dout(bank1_dout[group*ENTRY_W +: GROUP_W])
        );
    end

    for (lane = 0; lane < LANES; lane = lane + 1) begin : g_unpack
        assign rd_weight[lane*DATA_W +: DATA_W] =
            selected_dout[lane*ENTRY_W +: DATA_W];
        assign rd_scale_weight[lane*SCALE_W +: SCALE_W] =
            selected_dout[lane*ENTRY_W+DATA_W +: SCALE_W];
    end
endgenerate

endmodule
