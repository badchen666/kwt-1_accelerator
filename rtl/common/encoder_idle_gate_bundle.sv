// Idle gates for the residual/LN feeder and the FP32 input quantization path.
// Busy and response strobes keep each domain alive through backpressure;
// the 16-cycle tail clears pulse/valid state before the clock can stop.
module encoder_idle_gate_bundle (
    input wire clk,input wire rst_n,
    input wire n6_start_valid,input wire n6_busy,input wire mxe_valid_in,input wire acc_valid,
    input wire n6_mem_resp_valid,input wire n6_result_done,input wire n6_done_valid,
    input wire quant_req_valid,input wire quant_busy,input wire quant_resp_valid,
    input wire data_wr_valid,input wire scale_wr_valid,input wire quant_done_valid,
    input wire pack_start_valid,input wire pack_busy,input wire pack_abort,
    input wire pack_fill_valid,input wire pack_done_valid,
    output wire n6_stream_clk,output wire quant_pipeline_clk
);
wire n6_wake=n6_start_valid || n6_busy || mxe_valid_in || acc_valid ||
    n6_mem_resp_valid || n6_result_done || n6_done_valid;
wire quant_wake=quant_req_valid || quant_busy || quant_resp_valid || data_wr_valid ||
    scale_wr_valid || quant_done_valid || pack_start_valid || pack_busy || pack_abort ||
    pack_fill_valid || pack_done_valid;
encoder_module_clk_gate #(.HOLD_CYCLES(16)) u_n6_stream_clk_gate (
    .clk(clk),.rst_n(rst_n),.test_en(1'b0),.wake(n6_wake),.gclk(n6_stream_clk),.clock_enabled());
encoder_module_clk_gate #(.HOLD_CYCLES(16)) u_quant_pipeline_clk_gate (
    .clk(clk),.rst_n(rst_n),.test_en(1'b0),.wake(quant_wake),.gclk(quant_pipeline_clk),.clock_enabled());
endmodule
