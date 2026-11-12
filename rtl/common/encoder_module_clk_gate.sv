// Glitch-free module-level clock gate with a fixed pipeline-drain window.
// The enable latch is transparent only while clk is low.  The ungated hold
// counter keeps a module clock alive after its last visible activity, covering
// fixed-latency pipeline stages that may not be included in its busy output.
module encoder_module_clk_gate #(
    parameter integer HOLD_CYCLES = 16,
    parameter integer HOLD_W = (HOLD_CYCLES < 2) ? 1 : $clog2(HOLD_CYCLES + 1)
) (
    input  wire clk,
    input  wire rst_n,
    input  wire test_en,
    input  wire wake,
    output wire gclk,
    output wire clock_enabled
);
    reg [HOLD_W-1:0] hold_count;
    wire enable_request = !rst_n || test_en || wake || (hold_count != 0);
    reg enable_latch;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            hold_count <= {HOLD_W{1'b0}};
        else if (wake)
            hold_count <= HOLD_CYCLES[HOLD_W-1:0];
        else if (hold_count != 0)
            hold_count <= hold_count - 1'b1;
    end

    always_latch begin
        if (!clk)
            enable_latch = enable_request;
    end

`ifdef SYNTHESIS
    CLKLANAQV0_12TH40 u_icg (.CK(clk),.E(enable_request),.TE(1'b0),.Q(gclk));
`else
    assign gclk = clk & enable_latch;
`endif
    assign clock_enabled = enable_latch;
endmodule
