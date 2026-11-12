"""Add measured idle hotspots to the validated fine-gated and WFI candidate."""
from common import *
import shutil

BUNDLE='''// Idle gates for the residual/LN feeder and the FP32 input quantization path.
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
'''

BIND='''    wire n6_stream_idle_clk,quant_pipeline_idle_clk;
    encoder_idle_gate_bundle u_idle_gate_bundle (
        .clk(clk),.rst_n(rst_n),.n6_start_valid(n6_start_valid),.n6_busy(n6_busy),
        .mxe_valid_in(mxe_valid_in),.acc_valid(dbg_mxe_acc65_valid),
        .n6_mem_resp_valid(n6_stream_rd_resp_valid),.n6_result_done(n6_result_done),.n6_done_valid(n6_done_valid),
        .quant_req_valid(quant_req_valid),.quant_busy(quant_busy),.quant_resp_valid(q_resp_valid),
        .data_wr_valid(data_wr_valid),.scale_wr_valid(scale_wr_valid),.quant_done_valid(quant_done_valid),
        .pack_start_valid(pack_start_valid),.pack_busy(pack_busy),.pack_abort(pack_abort),
        .pack_fill_valid(pack_fill_valid),.pack_done_valid(pack_done_valid),
        .n6_stream_clk(n6_stream_idle_clk),.quant_pipeline_clk(quant_pipeline_idle_clk));
'''


def prepare():
    src=ROOT/'final/source';shutil.copytree(ROOT/'combined/source',src)
    p=src/'attention_top/rtl/attention/dma_parallel_top.sv';s=p.read_text()
    assert s.count('    fp32_mxfp8_block_quantizer u_quantizer (')==1
    s=s.replace('    fp32_mxfp8_block_quantizer u_quantizer (',BIND+'\n    fp32_mxfp8_block_quantizer u_quantizer (')
    for inst,clock in [('u_quantizer','quant_pipeline_idle_clk'),('u_packer','quant_pipeline_idle_clk'),('u_n6_stream','n6_stream_idle_clk')]:
        old=inst+' (\n        .clk(clk),';assert s.count(old)==1,(inst,s.count(old))
        s=s.replace(old,inst+' (\n        .clk('+clock+'),')
    p.write_text(s)
    (src/'rtl/common/encoder_idle_gate_bundle.sv').write_text(BUNDLE)
    p=src/'filelists/encoder_full.f';s=p.read_text();s+='\n../rtl/common/encoder_idle_gate_bundle.sv\n';p.write_text(s)
    return src


try:
    while not (ROOT/'combined/regression.json').exists():
        p=ROOT/'combined.status.json'
        if p.exists() and json.loads(p.read_text())['stage']=='FAILED':raise RuntimeError('WFI regression failed')
        status('final','WAITING_FOR_WFI_REGRESSION');time.sleep(15)
    prepare();status('final','BUILDING_FINAL_MODEL');sim=build('final')
    import common
    original_env=common.firmware_env
    common.firmware_env=lambda:dict(original_env(),CPU_COPY_FIRMWARE=str(ROOT/'combined/firmware_wfi.hex'))
    summary=regression('final',sim)
    assert summary['total_cycles']==2134812,summary['total_cycles']
    status('final','SAIF_SAMPLING_PASS',total_cycles=summary['total_cycles'])
except Exception as e:
    status('final','FAILED',error=repr(e));raise
