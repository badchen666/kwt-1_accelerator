# Full AI Engine power including clock distribution, with consistent full-accuracy
# pre-CTS net loads for both ungated and module-gated mapped netlists.
# Required environment: DDC_FILE, SDC_FILE, SAIF_FILE, OUT_DIR.
set TOP dma_parallel_top
set DDC_FILE $::env(DDC_FILE)
set SDC_FILE $::env(SDC_FILE)
set SAIF_FILE $::env(SAIF_FILE)
set OUT_DIR $::env(OUT_DIR)
set STD_DB "/home/user005/asic_lib/SMIC40/S40/smic/SCC40NLL_VHSC40_HVT_V0.1/SCC40NLL_VHSC40_HVT_V0p1/liberty/1.1v/scc40nll_vhsc40_hvt_tt_v1p1_25c_basic.db"
set RAMSP_DB "/home/user005/work/mxfp8_mxe/parameterized_kn/syn/smic40_macro/RAMSP128X16_tt_1p10v_1p10v_25c.db"
set RAMTP_DB "/home/user005/work/softmax_desgin/syn/smic40_macro/RAMTP128X16_tt_1p10v_1p10v_25c.db"
if {[info exists ::env(SHARED_SRAM_DB)]} {
    set SHARED_SRAM_DB $::env(SHARED_SRAM_DB)
} else {
    set SHARED_SRAM_DB "$::env(PROJECT_ROOT)/syn/dc/lib/shared_sram_512kbyte_boundary_tt_1p10v_25c.db"
}
set target_library [list $STD_DB $RAMSP_DB $RAMTP_DB]
set link_library [concat "*" $target_library $SHARED_SRAM_DB dw_foundation.sldb]
set synthetic_library [list dw_foundation.sldb]
set search_path [list "."]
file mkdir "$OUT_DIR/reports"

# DC's default high-fanout shortcut replaces every net above 1000 loads with a
# synthetic 1000 pF load. That is a timing shortcut, not a valid power model.
# Disable it before reading the DDC so both designs use full-accuracy net loads.
# This DC 2018 non-topographical shell has no extract_rc command; report_power
# recomputes its loads using the current threshold and wire-load settings.
set high_fanout_net_threshold 0
printvar high_fanout_net_threshold
saif_map -start
read_ddc $DDC_FILE
current_design $TOP
link
read_sdc $SDC_FILE
proc emit_report {path script} {
    if {[catch {redirect -file $path $script} msg]} {
        puts stderr "REPORT_FAILED: $path: $msg"
        exit 10
    }
}
puts "SAIF_READ_BEGIN file=$SAIF_FILE"
set saif_status [read_saif -input $SAIF_FILE -instance_name $TOP -auto_map_names -verbose]
if {!$saif_status} {
    puts stderr "FATAL: no SAIF object was successfully annotated"
    exit 11
}
puts "SAIF_READ_OK"
set clock_net_names {clk engine_clk mxe_clk ffn1_clk u_n6_ln/ln_core_clk u_n6_ln/shared_quant_clk u_softmax/softmax_compute_clk}
set clock_nets [get_nets -quiet $clock_net_names]
emit_report "$OUT_DIR/reports/saif_annotation_hier.rpt" {report_saif -hierarchy}
emit_report "$OUT_DIR/reports/clock_nets_power.rpt" {report_power -net -only $::clock_nets -verbose -nosplit}
emit_report "$OUT_DIR/reports/power_complete_saif.rpt" {report_power -nosplit}
emit_report "$OUT_DIR/reports/power_complete_groups_saif.rpt" {report_power -groups {clock_network memory register combinational sequential io_pad black_box} -nosplit}
emit_report "$OUT_DIR/reports/power_complete_hier_saif.rpt" {report_power -hierarchy -nosplit}
puts "FULL_CLOCK_SAIF_POWER_PASS"
exit
