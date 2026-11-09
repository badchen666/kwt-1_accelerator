// Weight-cache SRAM wrapper. Two MXE lanes share each physical macro group
// in the 2x2 configuration because all lanes use identical controls/addresses.
// The normal RTL simulation model remains parameterizable; DC defines
// MXFP8_USE_SMIC40_SRAM to bind the storage to the SMIC40 RAMSP128X16 macro.
module mxfp8_weight_cache_sram #(
    parameter LANES  = 2,
    parameter ENTRY_W = 264,
    parameter ADDR_W = 5,
    parameter DEPTH  = 32
) (
    input  wire                     clk,
    input  wire                     csb,
    input  wire                     web,
    input  wire [ADDR_W-1:0]        addr,
    input  wire [LANES*ENTRY_W-1:0] din,
    output wire [LANES*ENTRY_W-1:0] dout
);

`ifdef MXFP8_USE_SMIC40_SRAM
    localparam MACRO_W    = 16;
    localparam TOTAL_W    = LANES * ENTRY_W;
    localparam MACRO_NUM  = (TOTAL_W + MACRO_W - 1) / MACRO_W;

    initial begin
        if ((LANES != 2 && LANES != 4) || DEPTH > 128 || ADDR_W > 7) begin
            $display("ERROR: unsupported SMIC40 weight SRAM configuration");
            $finish;
        end
    end

    wire [MACRO_NUM*MACRO_W-1:0] macro_dout;
    assign dout = macro_dout[TOTAL_W-1:0];

    genvar word;
    generate
        for (word = 0; word < MACRO_NUM; word = word + 1) begin : g_macro
            wire [MACRO_W-1:0] macro_din;
            if ((word+1)*MACRO_W <= TOTAL_W) begin : g_full_word
                assign macro_din = din[word*MACRO_W +: MACRO_W];
            end else begin : g_partial_word
                assign macro_din = {{(word+1)*MACRO_W-TOTAL_W{1'b0}},
                                    din[word*MACRO_W +: TOTAL_W-word*MACRO_W]};
            end

            RAMSP128X16 u_ram (
                .Q    (macro_dout[word*MACRO_W +: MACRO_W]),
                .CLK  (clk),
                .CEN  (csb),
                .WEN  ({MACRO_W{web}}),
                .A    ({{(7-ADDR_W){1'b0}}, addr}),
                .D    (macro_din),
                .EMA  (3'b010),
                .EMAW (2'b00),
                .GWEN (web),
                .RET1N(1'b1)
            );
        end
    endgenerate
`else
    reg [LANES*ENTRY_W-1:0] mem [0:DEPTH-1];
    reg [LANES*ENTRY_W-1:0] dout_r;
    assign dout = dout_r;

    always @(posedge clk) begin
        if (!csb) begin
            if (!web)
                mem[addr] <= din;
            dout_r <= mem[addr];
        end
    end
`endif

endmodule
