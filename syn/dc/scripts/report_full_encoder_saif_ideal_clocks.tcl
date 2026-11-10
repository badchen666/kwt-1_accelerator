# Compare real-RTL SAIF power with ideal, unpriced clock distribution.
# Required environment: DDC_FILE, SDC_FILE, SAIF_FILE, OUT_DIR.
set TOP dma_parallel_top
set DDC_FILE $::env(DDC_FILE)
set SDC_FILE $::env(SDC_FILE)
set SAIF_FILE $::env(SAIF_FILE)
set OUT_DIR $::env(OUT_DIR)
set STD_DB "/home/user005/asic_lib/SMIC40/S40/smic/SCC40NLL_VHSC40_HVT_V0.1/SCC40NLL_VHSC40_HVT_V0p1/liberty/1.1v/scc40nll_vhsc40_hvt_tt_v1p1_25c_basic.db"
set RAMSP_DB "/home/user005/work/mxfp8_mxe/parameterized_kn/syn/smic40_macro/RAMSP128X16_tt_1p10v_1p10v_25c.db"
set RAMTP_DB "/home/user005/work/softmax_desgin/syn/smic40_macro/RAMTP128X16_tt_1p10v_1p10v_25c.db"
set target_library [list $STD_DB $RAMSP_DB $RAMTP_DB]
set link_library [concat "*" $target_library dw_foundation.sldb]
set synthetic_library [list dw_foundation.sldb]
set search_path [list "."]
file mkdir "$OUT_DIR/reports"

saif_map -start
read_ddc $DDC_FILE
current_design $TOP
link
read_sdc $SDC_FILE
# Pre-CTS high-fanout wire-load estimation prices every generated clock as a
# second full clock tree. Exclude distribution-net power in BOTH netlists;
# SAIF still controls register, memory and combinational activity.
set_ideal_network [get_ports clk]
# Ideal propagation stops at generated-clock boundaries in this DC version,
# so explicitly include every manual clock-gate output net as well.
foreach clock_net {mxe_clk ffn1_clk u_n6_ln/ln_core_clk u_n6_ln/shared_quant_clk u_softmax/softmax_compute_clk} {
    set clock_net_objects [get_nets -quiet $clock_net]
    if {[sizeof_collection $clock_net_objects] > 0} {
        set_ideal_network $clock_net_objects
        puts "IDEAL_GATED_CLOCK_NET=$clock_net"
    }
}
puts "IDEAL_CLOCK_DISTRIBUTION_FOR_PRE_CTS_COMPARISON"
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
emit_report "$OUT_DIR/reports/saif_annotation_hier.rpt" {report_saif -hierarchy}
emit_report "$OUT_DIR/reports/power_hier_saif.rpt" {report_power -hierarchy -nosplit}
emit_report "$OUT_DIR/reports/power_saif.rpt" {report_power -nosplit}
emit_report "$OUT_DIR/reports/power_groups_saif.rpt" {report_power -groups {clock_network memory register combinational sequential io_pad black_box} -nosplit}
# This is the primary pre-CTS comparison metric: all priced non-clock groups.
emit_report "$OUT_DIR/reports/power_non_clock_saif.rpt" {report_power -groups {memory register combinational sequential io_pad black_box} -nosplit}
puts "SAIF_POWER_PASS"
exit
