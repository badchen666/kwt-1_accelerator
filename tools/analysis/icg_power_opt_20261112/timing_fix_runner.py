"""Repair 150 MHz timing without rerunning RTL elaboration or arithmetic mapping."""
from common import *
import re

TCL=r'''
set OUT @OUT@
file mkdir "$OUT/reports"
file mkdir "$OUT/netlist"
set_host_options -max_cores 4
set target_library [list /home/user005/asic_lib/SMIC40/S40/smic/SCC40NLL_VHSC40_HVT_V0.1/SCC40NLL_VHSC40_HVT_V0p1/liberty/1.1v/scc40nll_vhsc40_hvt_tt_v1p1_25c_basic.db /home/user005/work/mxfp8_mxe/parameterized_kn/syn/smic40_macro/RAMSP128X16_tt_1p10v_1p10v_25c.db /home/user005/work/softmax_desgin/syn/smic40_macro/RAMTP128X16_tt_1p10v_1p10v_25c.db]
set link_library [concat "*" $target_library dw_foundation.sldb]
set synthetic_library [list dw_foundation.sldb]
read_ddc @DDC@
current_design dma_parallel_top
link
read_sdc @SDC@
set candidates [list]
set paths [get_timing_paths -slack_lesser_than 0.0 -max_paths 20000 -nworst 1]
foreach_in_collection path $paths {
    set pin [get_attribute $path endpoint]
    set cell [get_object_name [get_cells -of_objects $pin]]
    if {[regexp {^(.*[/]clk_gate_[^/]+)/latch$} $cell unused parent]} {lappend candidates $parent}
}
set candidates [lsort -unique $candidates]
puts "VIOLATING_ENDPOINT_PATHS=[sizeof_collection $paths]"
puts "REVERT_CRITICAL_AUTOMATIC_GATES=[llength $candidates]"
set f [open "$OUT/reports/critical_gates_reverted.txt" w]
foreach c $candidates {puts $f $c}
close $f
if {[llength $candidates]} {remove_clock_gating -gating_cells [get_cells $candidates] -verbose}
# Keep the accepted area's budget available to timing repair.  The first
# compile's zero-area/zero-leakage objectives otherwise keep shrinking cells.
set_max_area 1038089.280126
set_max_leakage_power 1000
compile_ultra -incremental -no_autoungroup
redirect -file "$OUT/reports/qor.rpt" {report_qor -nosplit}
redirect -file "$OUT/reports/area.rpt" {report_area -nosplit}
redirect -file "$OUT/reports/timing_max.rpt" {report_timing -max_paths 5 -nosplit}
redirect -file "$OUT/reports/timing_min.rpt" {report_timing -delay_type min -max_paths 5 -nosplit}
redirect -file "$OUT/reports/constraints.rpt" {report_constraint -all_violators -nosplit}
redirect -file "$OUT/reports/clock_gating.rpt" {report_clock_gating -nosplit}
write -format ddc -hierarchy -output "$OUT/netlist/dma_parallel_top.ddc"
write -format verilog -hierarchy -output "$OUT/netlist/dma_parallel_top_mapped.v"
write_sdc -nosplit "$OUT/netlist/dma_parallel_top.sdc"
puts "TIMING_REPAIR_COMPILE_FINISHED"
exit
'''


try:
    out=ROOT/'timing_fix';out.mkdir(exist_ok=False)
    t=TCL
    for k,v in dict(OUT=out,DDC=ROOT/'optimized/synthesis/netlist/dma_parallel_top.ddc',SDC=ROOT/'optimized/synthesis/netlist/dma_parallel_top.sdc').items():t=t.replace('@'+k+'@',str(v))
    (out/'repair.tcl').write_text(t);status('timing_fix','COMPILING')
    run([SLOT,'--','dc_shell','-no_home_init','-no_local_init','-f',out/'repair.tcl'],out/'dc.log',cwd=out)
    s=(out/'dc.log').read_text(errors='replace');assert 'TIMING_REPAIR_COMPILE_FINISHED' in s
    assert not re.findall(r'^Error:.*$',s,re.M),re.findall(r'^Error:.*$',s,re.M)
    q=(out/'reports/qor.rpt').read_text()
    assert 'Design  WNS: 0.00  TNS: 0.00  Number of Violating Paths: 0' in q,'setup still violated'
    assert 'Design (Hold)  WNS: 0.00  TNS: 0.00  Number of Violating Paths: 0' in q,'hold violated'
    status('timing_fix','COMPLETED',netlist_sha256=sha(out/'netlist/dma_parallel_top_mapped.v'))
except Exception as e:
    status('timing_fix','FAILED',error=repr(e));raise
