# Re-open the unchanged full-Encoder mapped DDC and report one real-RTL SAIF.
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

# Auto mapping requires an active mapping session even for a mapped DDC.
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
if {[info exists ::env(CHECK_VECTORLESS)] && $::env(CHECK_VECTORLESS) eq "1"} {
    emit_report "$OUT_DIR/reports/power_hier_vectorless_check.rpt" {report_power -hierarchy -nosplit}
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
emit_report "$OUT_DIR/reports/power_groups_saif.rpt" {report_power -groups {clock_network register combinational sequential io_pad black_box} -nosplit}
puts "SAIF_POWER_PASS"
exit
