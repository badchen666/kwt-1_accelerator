from common import *
from merge_activity import merge
import re


TEMPLATE=r'''
set OUT @OUT@
file mkdir "$OUT/reports"
set target_library [list /home/user005/asic_lib/SMIC40/S40/smic/SCC40NLL_VHSC40_HVT_V0.1/SCC40NLL_VHSC40_HVT_V0p1/liberty/1.1v/scc40nll_vhsc40_hvt_tt_v1p1_25c_basic.db /home/user005/work/mxfp8_mxe/parameterized_kn/syn/smic40_macro/RAMSP128X16_tt_1p10v_1p10v_25c.db /home/user005/work/softmax_desgin/syn/smic40_macro/RAMTP128X16_tt_1p10v_1p10v_25c.db]
set link_library [concat "*" $target_library dw_foundation.sldb]
set synthetic_library [list dw_foundation.sldb]
saif_map -start
read_ddc @DDC@
current_design dma_parallel_top
link
read_sdc @SDC@
set_ideal_network [get_ports clk]
foreach clock_net {mxe_clk ffn1_clk u_n6_ln/ln_core_clk u_n6_ln/shared_quant_clk u_softmax/softmax_compute_clk} {
    set n [get_nets -quiet $clock_net]
    if {[sizeof_collection $n]} {set_ideal_network $n}
}
# Include the output of every additional manual or automatic ICG in this
# identical pre-CTS metric.  Register/memory internal power remains priced.
foreach_in_collection pin [get_pins -hierarchical -quiet * -filter "full_name =~ *clk_gate/gclk"] {
    set n [get_nets -of_objects $pin]
    if {[sizeof_collection $n]} {set_ideal_network $n}
}
foreach_in_collection cell [get_cells -hierarchical -quiet * -filter "ref_name =~ CLKLA*"] {
    set p [get_pins -quiet [get_object_name $cell]/Q]
    if {[sizeof_collection $p]} {set_ideal_network [get_nets -of_objects $p]}
}
set a [read_saif -input @SAIF@ -instance_name dma_parallel_top -auto_map_names -verbose]
if {!$a} {puts stderr "FATAL_NO_SAIF";exit 12}
redirect -file "$OUT/reports/saif_annotation.rpt" {report_saif -hierarchy}
redirect -file "$OUT/reports/power_non_clock.rpt" {report_power -groups {memory register combinational sequential io_pad black_box} -nosplit}
redirect -file "$OUT/reports/power_hier.rpt" {report_power -hierarchy -nosplit}
redirect -file "$OUT/reports/power_groups.rpt" {report_power -groups {memory register combinational sequential io_pad black_box clock_network} -nosplit}
redirect -file "$OUT/reports/area.rpt" {report_area -nosplit}
redirect -file "$OUT/reports/qor.rpt" {report_qor -nosplit}
redirect -file "$OUT/reports/timing_max.rpt" {report_timing -max_paths 10 -nosplit}
redirect -file "$OUT/reports/timing_min.rpt" {report_timing -delay_type min -max_paths 5 -nosplit}
puts "MATCHED_WORKLOAD_POWER_PASS"
exit
'''


def main(name,synth_override=None,out_name='power',status_name=None):
    key=status_name or name+'_power'
    try:
        while not (ROOT/name/'regression.json').exists():
            p=ROOT/(name+'.status.json')
            if p.exists() and json.loads(p.read_text())['stage']=='FAILED':raise RuntimeError('regression failed')
            status(key,'WAITING_FOR_ACTIVITY');time.sleep(15)
        if synth_override is not None:
            manifest=json.loads((ROOT/name/'activity_manifest.json').read_text())
            saif=Path(manifest['activity']);assert sha(saif)==manifest['sha256']
        else:
            status(key,'MERGING_SAIF');saif=merge(name)
        synth=Path(synth_override) if synth_override is not None else SYNTH if name=='baseline' else ROOT/'optimized/synthesis'
        if name!='baseline':
            while not (synth/'netlist/dma_parallel_top.sdc').exists():
                p=ROOT/'synthesis.status.json'
                if p.exists() and json.loads(p.read_text())['stage']=='FAILED':raise RuntimeError('synthesis failed')
                status(key,'WAITING_FOR_SYNTHESIS');time.sleep(20)
        out=ROOT/name/out_name;out.mkdir(exist_ok=False)
        t=TEMPLATE
        for k,v in dict(OUT=out,DDC=synth/'netlist/dma_parallel_top.ddc',SDC=synth/'netlist/dma_parallel_top.sdc',SAIF=saif).items():t=t.replace('@'+k+'@',str(v))
        assert '@' not in t
        (out/'power.tcl').write_text(t)
        status(key,'RUNNING_DC')
        run([SLOT,'--','dc_shell','-no_home_init','-no_local_init','-f',out/'power.tcl'],out/'dc.log',cwd=out)
        log=(out/'dc.log').read_text(errors='replace');assert 'MATCHED_WORKLOAD_POWER_PASS' in log
        assert not re.findall(r'^Error:.*$',log,re.M),re.findall(r'^Error:.*$',log,re.M)
        status(key,'COMPLETED')
    except Exception as e:
        status(key,'FAILED',error=repr(e));raise


if __name__=='__main__':
    # This entry is intentionally serial; no simulator or synthesis state is shared.
    main('baseline');main('optimized')
