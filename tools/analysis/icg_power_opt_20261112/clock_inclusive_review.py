"""Reprice both netlists with actual clock-pin loads, not high-fanout placeholders."""
from common import *
from concurrent.futures import ThreadPoolExecutor
import re

OUT=ROOT/'clock_inclusive_review'
TCL=r'''
set OUT @OUT@
file mkdir "$OUT/reports"
set target_library [list /home/user005/asic_lib/SMIC40/S40/smic/SCC40NLL_VHSC40_HVT_V0.1/SCC40NLL_VHSC40_HVT_V0p1/liberty/1.1v/scc40nll_vhsc40_hvt_tt_v1p1_25c_basic.db /home/user005/work/mxfp8_mxe/parameterized_kn/syn/smic40_macro/RAMSP128X16_tt_1p10v_1p10v_25c.db /home/user005/work/softmax_desgin/syn/smic40_macro/RAMTP128X16_tt_1p10v_1p10v_25c.db]
set link_library [concat "*" $target_library dw_foundation.sldb]
set synthetic_library [list dw_foundation.sldb]
set_app_var high_fanout_net_threshold 0
saif_map -start
read_ddc @DDC@
current_design dma_parallel_top
link
read_sdc @SDC@
remove_ideal_network -all
# Clocks remain pre-CTS ideal timing clocks. Their loads are priced using
# actual library pin capacitances, with no synthetic 1000-load substitution.
set a [read_saif -input @SAIF@ -instance_name dma_parallel_top -auto_map_names -verbose]
if {!$a} {puts "FATAL_SAIF";exit 12}
redirect -file "$OUT/reports/annotation.rpt" {report_saif -hierarchy}
foreach {label slew} {slew_0ps 0.0 slew_50ps 0.050} {
    set_clock_transition $slew [all_clocks]
    redirect -file "$OUT/reports/${label}_groups.rpt" {report_power -groups {clock_network memory register combinational sequential io_pad black_box} -nosplit}
    redirect -file "$OUT/reports/${label}_non_clock.rpt" {report_power -groups {memory register combinational sequential io_pad black_box} -nosplit}
}
redirect -file "$OUT/reports/variables.rpt" {printvar high_fanout_net_threshold;printvar high_fanout_net_pin_capacitance}
puts "ACTUAL_CLOCK_PIN_LOAD_REVIEW_PASS"
exit
'''


def case(name):
    p=OUT/name;p.mkdir(parents=True,exist_ok=False)
    synth=SYNTH if name=='baseline' else ROOT/'final/synthesis_timing_fixed'
    t=TCL
    for k,v in dict(OUT=p,DDC=synth/'netlist/dma_parallel_top.ddc',SDC=synth/'netlist/dma_parallel_top.sdc',SAIF=ROOT/name/'activity_12layer.saif').items():t=t.replace('@'+k+'@',str(v))
    (p/'review.tcl').write_text(t)
    run([SLOT,'--','dc_shell','-no_home_init','-no_local_init','-f',p/'review.tcl'],p/'dc.log',cwd=p)
    s=(p/'dc.log').read_text(errors='replace');assert 'ACTUAL_CLOCK_PIN_LOAD_REVIEW_PASS' in s
    assert not re.findall(r'^Error:.*$',s,re.M),re.findall(r'^Error:.*$',s,re.M)
    result={}
    for label in ['slew_0ps','slew_50ps']:
        text=(p/'reports'/f'{label}_groups.rpt').read_text()
        m=re.search(r'^clock_network\s+(\S+)\s+(\S+)\s+(\S+)\s+(\S+)\s+\(',text,re.M);assert m
        a,b,c,d=map(float,m.groups())
        total=re.search(r'^Total\s+(\S+) mW\s+(\S+) mW\s+(\S+) uW\s+(\S+) mW',text,re.M);assert total
        result[label]=dict(clock_internal_mw=a,clock_switching_mw=b,clock_leakage_uw=c,clock_total_mw=d,
                           total_mw=float(total[4]),report=str(p/'reports'/f'{label}_groups.rpt'))
    return name,result


try:
    OUT.mkdir(exist_ok=False);status('clock_inclusive','RUNNING')
    with ThreadPoolExecutor(max_workers=2) as pool:result=dict(pool.map(case,['baseline','final']))
    data=dict(status='ACTUAL_CLOCK_PIN_LOAD_REVIEW_PASS',models=result,voltage=1.10,period_ns=6.667,
              assumption='Pre-CTS actual library pin loads; high_fanout_net_threshold=0; ideal timing clocks, zero/50 ps slew sensitivity; physical CTS buffers and extracted clock-wire parasitics absent.',
              excludes='E203, ITCM/DTCM and 512KiB shared SRAM',netlists_changed=False)
    (OUT/'summary.json').write_text(json.dumps(data,indent=2));status('clock_inclusive','COMPLETED')
    print(json.dumps(data))
except Exception as e:
    status('clock_inclusive','FAILED',error=repr(e));raise
