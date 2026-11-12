"""Compile the accepted RTL candidate at the original SMIC40 TT constraints."""
from common import *
import re

try:
    while not (ROOT/'optimized/source/attention_top/rtl/mxe/array/mxfp8_4mxe_top.v').exists():time.sleep(3)
    # Begin expensive synthesis only after one real CPU-copy layer is bit exact.
    while not (ROOT/'optimized/layers/layer00/summary.json').exists():
        p=ROOT/'optimized.status.json'
        if p.exists() and json.loads(p.read_text())['stage']=='FAILED':raise RuntimeError('candidate functional regression failed')
        status('synthesis','WAITING_FOR_FIRST_LAYER');time.sleep(10)
    first=json.loads((ROOT/'optimized/layers/layer00/summary.json').read_text())
    assert first['status']=='E203_RTL_ENCODER_2X2_PASS' and first['boot_to_complete_cycles']==177892
    src=ROOT/'optimized/source';out=ROOT/'optimized/synthesis';out.mkdir(exist_ok=False)
    s=(OLD/'syn/dc/scripts/synth_full_encoder_smic40.tcl').read_text()
    s=s.replace('set TOP dma_parallel_top','set TOP dma_parallel_top\nset_host_options -max_cores 4')
    marker='set active_inputs [remove_from_collection'
    more='''# Additional hand-gated compute, SRAM-bank and valid-qualified stage clocks.
set added_clock_count 0
foreach_in_collection pin [get_pins -hierarchical -quiet * -filter "full_name =~ *clk_gate/gclk"] {
    set pin_name [get_object_name $pin]
    if {[lsearch -exact {u_mxe_clk_gate/gclk u_softmax/u_softmax_compute_clk_gate/gclk u_n6_ln/u_ln_core_clk_gate/gclk u_n6_ln/u_shared_quant_clk_gate/gclk u_ffn1_clk_gate/gclk} $pin_name] >= 0} {continue}
    incr added_clock_count
    create_generated_clock -name fine_gated_$added_clock_count -source [get_ports clk] -divide_by 1 $pin
}
puts "ADDED_MANUAL_CLOCKS=$added_clock_count"
# The library's integrated cells have pre/post test-control attributes.
# Manual gates bind to CLKLANAQ with TE=0; inferred banks use latch+AND so
# no new, unconnected test-mode port is introduced by Power Compiler.
set_clock_gating_style -sequential_cell latch -positive_edge_logic {and} -control_point none -minimum_bitwidth 8 -max_fanout 64
'''
    assert s.count(marker)==1;s=s.replace(marker,more+marker)
    s=s.replace('compile_ultra -no_autoungroup\n','''write -format ddc -hierarchy -output "$NETLIST_DIR/elaborated.ddc"
compile_ultra -gate_clock -no_autoungroup
emit_report "$RPT_DIR/clock_gating.rpt" {report_clock_gating -nosplit}
''')
    s=s.replace('write_sdc -nosplit "$NETLIST_DIR/${TOP}.sdc"\nexit',
                'write_sdc -nosplit "$NETLIST_DIR/${TOP}.sdc"\nputs "OPTIMIZED_SYNTHESIS_PASS"\nexit')
    (out/'synthesis.tcl').write_text(s)
    env=dict(ENV,PROJECT_ROOT=str(src),MXE_ROOT='/home/user005/work/mxfp8_mxe/parameterized_kn',
             SOFTMAX_ROOT='/home/user005/work/softmax_desgin',OUT_DIR=str(out))
    status('synthesis','COMPILING',out=str(out))
    run([SLOT,'--','dc_shell','-no_home_init','-no_local_init','-f',out/'synthesis.tcl'],out/'dc.log',env=env,cwd=out)
    log=(out/'dc.log').read_text(errors='replace')
    assert 'OPTIMIZED_SYNTHESIS_PASS' in log
    errors=re.findall(r'^Error:.*$',log,re.M)
    assert not errors,errors
    assert (out/'netlist/dma_parallel_top.ddc').is_file()
    status('synthesis','COMPLETED',netlist_sha256=sha(out/'netlist/dma_parallel_top_mapped.v'))
except Exception as e:
    status('synthesis','FAILED',error=repr(e));raise
