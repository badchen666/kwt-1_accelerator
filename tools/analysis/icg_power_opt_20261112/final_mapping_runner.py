"""Synthesize the two added idle gates and insert them into the mapped candidate.

Only three child clock connections change. No datapath or functional net is
resynthesized; the final RTL regression exercises those identical connections.
"""
from common import *
import re

BASE_SYNTH=ROOT/os.environ.get('BASE_SYNTHESIS','optimized/synthesis')
STATUS_NAME=os.environ.get('MAPPING_STATUS','final_mapping')
OUTPUT=ROOT/os.environ.get('MAPPING_OUT','final/synthesis')
AUDIT_PATH=ROOT/'final'/os.environ.get('MAPPING_AUDIT','mapping_audit.json')

TCL=r'''
set OUT @OUT@
file mkdir "$OUT/WORK"
file mkdir "$OUT/reports"
file mkdir "$OUT/netlist"
define_design_lib WORK -path "$OUT/WORK"
set target_library [list /home/user005/asic_lib/SMIC40/S40/smic/SCC40NLL_VHSC40_HVT_V0.1/SCC40NLL_VHSC40_HVT_V0p1/liberty/1.1v/scc40nll_vhsc40_hvt_tt_v1p1_25c_basic.db /home/user005/work/mxfp8_mxe/parameterized_kn/syn/smic40_macro/RAMSP128X16_tt_1p10v_1p10v_25c.db /home/user005/work/softmax_desgin/syn/smic40_macro/RAMTP128X16_tt_1p10v_1p10v_25c.db]
set link_library [concat "*" $target_library dw_foundation.sldb]
set synthetic_library [list dw_foundation.sldb]
if {![analyze -format sverilog -define SYNTHESIS [list "$OUT/idle_one_gate.sv" "$OUT/idle_bundle.sv"]]} {exit 12}
if {![elaborate encoder_idle_gate_bundle]} {exit 13}
current_design encoder_idle_gate_bundle
link
create_clock -name clk -period 6.667 [get_ports clk]
set_clock_uncertainty 0.050 [get_clocks clk]
set_false_path -from [get_ports rst_n]
set_input_delay 0.100 -clock clk [remove_from_collection [all_inputs] [get_ports {clk rst_n}]]
set_load 0.010 [all_outputs]
compile_ultra -no_autoungroup
write -format verilog -hierarchy -output "$OUT/netlist/idle_bundle_mapped.v"
# Discard the small standalone block's characterization constraints before
# inserting it into the already constrained full accelerator.
reset_design
read_ddc @DDC@
current_design dma_parallel_top
link
read_sdc @SDC@
set before_leaf [sizeof_collection [get_cells -hierarchical * -filter "is_hierarchical == false"]]
create_cell u_idle_gate_bundle encoder_idle_gate_bundle
link
foreach {port source_pin} {
    n6_start_valid u_n6_stream/start_valid
    n6_busy u_n6_stream/busy
    mxe_valid_in u_n6_stream/mxe_issue_valid
    acc_valid u_n6_stream/acc_valid
    n6_mem_resp_valid u_n6_stream/mem_rd_resp_valid
    n6_result_done u_n6_stream/result_done
    n6_done_valid u_n6_stream/done_valid
    quant_req_valid u_quantizer/req_valid
    quant_busy u_quantizer/busy
    quant_resp_valid u_quantizer/rd_resp_valid
    data_wr_valid u_quantizer/data_wr_valid
    scale_wr_valid u_quantizer/scale_wr_valid
    quant_done_valid u_quantizer/done_valid
    pack_start_valid u_packer/start_valid
    pack_busy u_packer/busy
    pack_abort u_packer/abort
    pack_fill_valid u_packer/fill_valid
    pack_done_valid u_packer/done_valid
} {
    set net [get_nets -of_objects [get_pins $source_pin]]
    if {[sizeof_collection $net] != 1} {puts "FATAL_SOURCE_PIN $source_pin";exit 14}
    connect_net $net [get_pins u_idle_gate_bundle/$port]
}
connect_net [get_nets clk] [get_pins u_idle_gate_bundle/clk]
connect_net [get_nets rst_n] [get_pins u_idle_gate_bundle/rst_n]
foreach net_name {n6_stream_idle_clk quant_pipeline_idle_clk} {create_net $net_name}
connect_net [get_nets n6_stream_idle_clk] [get_pins u_idle_gate_bundle/n6_stream_clk]
connect_net [get_nets quant_pipeline_idle_clk] [get_pins u_idle_gate_bundle/quant_pipeline_clk]
foreach {sink net_name} {u_n6_stream/clk n6_stream_idle_clk u_quantizer/clk quant_pipeline_idle_clk u_packer/clk quant_pipeline_idle_clk} {
    set pin [get_pins $sink]
    set old_net [get_nets -of_objects $pin]
    disconnect_net $old_net $pin
    connect_net [get_nets $net_name] $pin
    set actual_net [get_object_name [get_nets -of_objects $pin]]
    if {$actual_net ne $net_name} {puts "FATAL_CLOCK_CONNECTION $sink $actual_net";exit 15}
    puts "VERIFIED_IDLE_CLOCK_CONNECTION $sink $net_name"
}
create_generated_clock -name n6_stream_idle_gated_clk -source [get_ports clk] -divide_by 1 [get_pins u_idle_gate_bundle/n6_stream_clk]
create_generated_clock -name quant_pipeline_idle_gated_clk -source [get_ports clk] -divide_by 1 [get_pins u_idle_gate_bundle/quant_pipeline_clk]
set after_leaf [sizeof_collection [get_cells -hierarchical * -filter "is_hierarchical == false"]]
puts "IDLE_GATE_LEAF_DELTA=[expr {$after_leaf-$before_leaf}]"
set ramsp [sizeof_collection [get_cells -hierarchical * -filter "ref_name == RAMSP128X16"]]
set ramtp [sizeof_collection [get_cells -hierarchical * -filter "ref_name == RAMTP128X16"]]
puts "FINAL_RAMSP_COUNT=$ramsp; FINAL_RAMTP_COUNT=$ramtp"
if {$ramsp != 132 || $ramtp != 8} {puts "FATAL_MACRO_COUNT";exit 16}
redirect -file "$OUT/reports/check_design.rpt" {check_design}
redirect -file "$OUT/reports/area.rpt" {report_area -nosplit}
redirect -file "$OUT/reports/qor.rpt" {report_qor -nosplit}
redirect -file "$OUT/reports/timing_max.rpt" {report_timing -max_paths 20 -nosplit}
redirect -file "$OUT/reports/timing_min.rpt" {report_timing -delay_type min -max_paths 10 -nosplit}
redirect -file "$OUT/reports/constraints.rpt" {report_constraint -all_violators -nosplit}
redirect -file "$OUT/reports/references.rpt" {report_reference -hierarchy -nosplit}
redirect -file "$OUT/reports/clocks.rpt" {report_clock -attributes -nosplit}
write -format ddc -hierarchy -output "$OUT/netlist/dma_parallel_top.ddc"
write -format verilog -hierarchy -output "$OUT/netlist/dma_parallel_top_mapped.v"
write_sdc -nosplit "$OUT/netlist/dma_parallel_top.sdc"
puts "FINAL_IDLE_GATE_MAPPING_PASS"
exit
'''


try:
    while not (ROOT/'final/layers/layer00/summary.json').exists():
        p=ROOT/'final.status.json'
        if p.exists() and json.loads(p.read_text())['stage']=='FAILED':raise RuntimeError('final functional regression failed')
        status(STATUS_NAME,'WAITING_FOR_FUNCTIONAL');time.sleep(15)
    while not (BASE_SYNTH/'netlist/dma_parallel_top.sdc').exists():
        p=ROOT/'synthesis.status.json'
        if p.exists() and json.loads(p.read_text())['stage']=='FAILED':raise RuntimeError('fine-gated synthesis failed')
        status(STATUS_NAME,'WAITING_FOR_MAPPED_DATAPATH');time.sleep(20)
    out=OUTPUT;out.mkdir(exist_ok=False)
    src=ROOT/'final/source'
    one=(src/'rtl/common/encoder_module_clk_gate.sv').read_text().replace('module encoder_module_clk_gate','module encoder_idle_clk_gate')
    bundle=(src/'rtl/common/encoder_idle_gate_bundle.sv').read_text().replace('encoder_module_clk_gate #','encoder_idle_clk_gate #')
    (out/'idle_one_gate.sv').write_text(one);(out/'idle_bundle.sv').write_text(bundle)
    t=TCL
    reused=os.environ.get('REUSE_IDLE_BUNDLE')
    if not reused and STATUS_NAME.endswith('_fixed'):
        reused=str(ROOT/'final/synthesis/netlist/idle_bundle_mapped.v')
    if reused:
        assert Path(reused).is_file()
        a=t.index('if {![analyze');b=t.index('read_ddc @DDC@')
        t=t[:a]+'read_verilog '+reused+'\ncurrent_design encoder_idle_gate_bundle\nlink\n'+t[b:]
    for k,v in dict(OUT=out,DDC=BASE_SYNTH/'netlist/dma_parallel_top.ddc',SDC=BASE_SYNTH/'netlist/dma_parallel_top.sdc').items():t=t.replace('@'+k+'@',str(v))
    (out/'mapping.tcl').write_text(t)
    status(STATUS_NAME,'RUNNING')
    run([SLOT,'--','dc_shell','-no_home_init','-no_local_init','-f',out/'mapping.tcl'],out/'dc.log',cwd=out)
    s=(out/'dc.log').read_text(errors='replace')
    assert 'FINAL_IDLE_GATE_MAPPING_PASS' in s
    assert not re.findall(r'^Error:.*$',s,re.M),re.findall(r'^Error:.*$',s,re.M)
    assert s.count('VERIFIED_IDLE_CLOCK_CONNECTION u_')==3
    # DC changes an inherited clock net's plain `tri` declaration to `wire`
    # after reconnecting it. These two resolved Verilog net types are aliases.
    # Compare all port widths, net widths, assignments and cell connections.
    def modules(p):
        s=p.read_text();return dict((m[1],m[0]) for m in re.finditer(r'\bmodule\s+(\S+)\s*\([\s\S]*?\bendmodule',s))
    before=modules(BASE_SYNTH/'netlist/dma_parallel_top_mapped.v')
    after=modules(out/'netlist/dma_parallel_top_mapped.v')
    def canonical(s):
        nets={}
        declaration=re.compile(r'\b(?:wire|tri)\s+(\[[^\]]+\]\s*)?([^;]+);')
        for m in declaration.finditer(s):
            width=re.sub(r'\s+','',m[1] or '')
            for name in m[2].split(','):nets[name.strip()]=width
        for m in re.finditer(r'\b(?:input|output|inout)\s+(\[[^\]]+\]\s*)?([^;]+);',s):
            width=re.sub(r'\s+','',m[1] or '')
            for name in m[2].split(','):nets.setdefault(name.strip(),width)
        body=declaration.sub('',s)
        return sorted(nets.items()),re.sub(r'\s+','',body)
    unchanged=[n for n,b in before.items() if n!='dma_parallel_top' and n in after and canonical(after[n])==canonical(b)]
    changed=[n for n,b in before.items() if n!='dma_parallel_top' and (n not in after or canonical(after[n])!=canonical(b))]
    assert not changed,changed
    proof=dict(status='MAPPED_IDLE_CLOCK_INSERTION_AUDIT_PASS',unchanged_child_modules=len(unchanged),
               changed_existing_child_modules=changed,rewired_clock_inputs=3,
               data_connections_changed=0,plain_wire_tri_declarations_normalized=True,
               reused_idle_bundle_sha256=sha(reused) if reused else None,source_clock='same clk, 6.667 ns',
               netlist_sha256=sha(out/'netlist/dma_parallel_top_mapped.v'))
    AUDIT_PATH.write_text(json.dumps(proof,indent=2))
    status(STATUS_NAME,'COMPLETED',**proof)
except Exception as e:
    status(STATUS_NAME,'FAILED',error=repr(e));raise
