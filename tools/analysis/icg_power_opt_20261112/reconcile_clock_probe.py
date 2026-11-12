"""Compare inferred CK rates against measured manual clock-gate activity."""
from common import *
import re

OUT=ROOT/'power_reconciliation_20261112/clock_probe_full'
TCL=r'''
set OUT @OUT@
file mkdir "$OUT/reports"
set target_library [list /home/user005/asic_lib/SMIC40/S40/smic/SCC40NLL_VHSC40_HVT_V0.1/SCC40NLL_VHSC40_HVT_V0p1/liberty/1.1v/scc40nll_vhsc40_hvt_tt_v1p1_25c_basic.db /home/user005/work/mxfp8_mxe/parameterized_kn/syn/smic40_macro/RAMSP128X16_tt_1p10v_1p10v_25c.db /home/user005/work/softmax_desgin/syn/smic40_macro/RAMTP128X16_tt_1p10v_1p10v_25c.db]
set link_library [concat "*" $target_library dw_foundation.sldb]
set_app_var high_fanout_net_threshold 0
saif_map -start
read_ddc @DDC@
current_design dma_parallel_top
link
read_sdc @SDC@
remove_ideal_network -all
read_saif -input @SAIF@ -instance_name dma_parallel_top -auto_map_names
redirect -file "$OUT/reports/groups.rpt" {report_power -groups {clock_network memory register combinational sequential io_pad black_box} -nosplit}
redirect -file "$OUT/reports/net_attributes.rpt" {list_attributes -application -class net}
set f [open "$OUT/reports/clock_probe.txt" w]
proc probe_pin {f pin} {
    puts $f "PIN [get_object_name $pin]"
    foreach_in_collection net [get_nets -of_objects $pin] {
        puts $f "NET [get_object_name $net]"
        foreach attr {toggle_rate static_probability activity_source related_clock} {
            set code [catch {get_attribute -quiet $net $attr} value]
            puts $f "$attr $code $value"
        }
    }
}
set cells [get_cells -hierarchical -quiet * -filter "full_name =~ *u_block_dot_core/clk_gate_sign_prod_reg_reg"]
puts $f "AUTOMATIC_SIGN_GATE_COUNT [sizeof_collection $cells]"
foreach_in_collection cell $cells {
    foreach port {CLK EN ENCLK} {
        foreach_in_collection pin [get_pins -of_objects $cell -filter "full_name =~ */$port"] {probe_pin $f $pin}
    }
}
set cells [get_cells -hierarchical -quiet * -filter "full_name =~ *u_block_dot_core/u_product_clk_gate/u_icg"]
puts $f "MANUAL_PRODUCT_GATE_COUNT [sizeof_collection $cells]"
foreach_in_collection cell $cells {
    foreach port {CK E Q} {
        foreach_in_collection pin [get_pins -of_objects $cell -filter "full_name =~ */$port"] {probe_pin $f $pin}
    }
}
close $f
puts "CLOCK_ACTIVITY_PROBE_FINISHED"
exit
'''


try:
    OUT.mkdir(parents=True,exist_ok=False);t=TCL
    for k,v in dict(OUT=OUT,DDC=ROOT/'final/synthesis_timing_fixed/netlist/dma_parallel_top.ddc',SDC=ROOT/'final/synthesis_timing_fixed/netlist/dma_parallel_top.sdc',SAIF=ROOT/'final/activity_12layer.saif').items():t=t.replace('@'+k+'@',str(v))
    (OUT/'probe.tcl').write_text(t);status('clock_probe','RUNNING')
    run([SLOT,'--','dc_shell','-no_home_init','-no_local_init','-f',OUT/'probe.tcl'],OUT/'dc.log',cwd=OUT)
    s=(OUT/'dc.log').read_text(errors='replace');assert 'CLOCK_ACTIVITY_PROBE_FINISHED' in s
    status('clock_probe','COMPLETED')
except Exception as e:status('clock_probe','FAILED',error=repr(e));raise
