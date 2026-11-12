set OUT $env(OUT)
file mkdir "$OUT/reports"
set target_library [list /home/user005/asic_lib/SMIC40/S40/smic/SCC40NLL_VHSC40_HVT_V0.1/SCC40NLL_VHSC40_HVT_V0p1/liberty/1.1v/scc40nll_vhsc40_hvt_tt_v1p1_25c_basic.db /home/user005/work/mxfp8_mxe/parameterized_kn/syn/smic40_macro/RAMSP128X16_tt_1p10v_1p10v_25c.db /home/user005/work/softmax_desgin/syn/smic40_macro/RAMTP128X16_tt_1p10v_1p10v_25c.db]
set link_library [concat "*" $target_library dw_foundation.sldb]
set synthetic_library [list dw_foundation.sldb]
set_app_var high_fanout_net_threshold 0
saif_map -start
read_ddc $env(DDC)
current_design dma_parallel_top
link
read_sdc $env(SDC)
remove_ideal_network -all
set_clock_transition 0.0 [all_clocks]
foreach clock_net {mxe_clk ffn1_clk u_n6_ln/ln_core_clk u_n6_ln/shared_quant_clk u_softmax/softmax_compute_clk} {
    set n [get_nets -quiet $clock_net]
    if {[sizeof_collection $n]} {set_ideal_network $n}
}
foreach_in_collection pin [get_pins -hierarchical -quiet * -filter "full_name =~ *clk_gate/gclk"] {
    set n [get_nets -of_objects $pin]
    if {[sizeof_collection $n]} {set_ideal_network $n}
}
foreach_in_collection cell [get_cells -hierarchical -quiet * -filter "ref_name =~ CLKLA*"] {
    set p [get_pins -quiet [get_object_name $cell]/Q]
    if {[sizeof_collection $p]} {set_ideal_network [get_nets -of_objects $p]}
}
set rtl_ok [read_saif -input $env(RTL_SAIF) -instance_name dma_parallel_top -auto_map_names -verbose]
if {!$rtl_ok} {puts stderr "FATAL_NO_RTL_SAIF";exit 12}
set icg_ok [read_saif -input $env(ICG_SAIF) -instance_name dma_parallel_top -auto_map_names -verbose]
if {!$icg_ok} {puts stderr "FATAL_NO_ICG_SAIF";exit 13}
redirect -file "$OUT/reports/saif_annotation.rpt" {report_saif -hierarchy}
redirect -file "$OUT/reports/power_non_clock.rpt" {report_power -groups {memory register combinational sequential io_pad black_box} -nosplit}
redirect -file "$OUT/reports/power_hier.rpt" {report_power -hierarchy -nosplit}
redirect -file "$OUT/reports/power_groups.rpt" {report_power -groups {memory register combinational sequential io_pad black_box clock_network} -nosplit}
redirect -file "$OUT/reports/area.rpt" {report_area -nosplit}
redirect -file "$OUT/reports/qor.rpt" {report_qor -nosplit}
set f [open "$OUT/reports/clock_probe.txt" w]
proc probe_pin {f pin} {
    puts $f "PIN [get_object_name $pin]"
    foreach_in_collection net [get_nets -of_objects $pin] {
        puts $f "NET [get_object_name $net]"
        foreach attr {switching_activity static_probability saif_toggle_rate_flag related_clock} {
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
puts "MAPPED_ICG_POWER_PASS"
exit
