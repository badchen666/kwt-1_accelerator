# Incremental design-rule repair for the mapped 2x2 module-clock-gated engine.
# Required environment: BASE_DDC, BASE_SDC, OUT_DIR, MXE_ROOT, SOFTMAX_ROOT.
# Optional environment: STD_DB, RAMSP_DB, RAMTP_DB.
set TOP dma_parallel_top
set BASE_DDC $::env(BASE_DDC)
set BASE_SDC $::env(BASE_SDC)
set OUT_DIR $::env(OUT_DIR)
set MXE_ROOT $::env(MXE_ROOT)
set SOFTMAX_ROOT $::env(SOFTMAX_ROOT)
if {[info exists ::env(STD_DB)]} {
    set STD_DB $::env(STD_DB)
} else {
    set STD_DB "/home/user005/asic_lib/SMIC40/S40/smic/SCC40NLL_VHSC40_HVT_V0.1/SCC40NLL_VHSC40_HVT_V0p1/liberty/1.1v/scc40nll_vhsc40_hvt_tt_v1p1_25c_basic.db"
}
if {[info exists ::env(RAMSP_DB)]} {
    set RAMSP_DB $::env(RAMSP_DB)
} else {
    set RAMSP_DB "$MXE_ROOT/syn/smic40_macro/RAMSP128X16_tt_1p10v_1p10v_25c.db"
}
if {[info exists ::env(RAMTP_DB)]} {
    set RAMTP_DB $::env(RAMTP_DB)
} else {
    set RAMTP_DB "$SOFTMAX_ROOT/syn/smic40_macro/RAMTP128X16_tt_1p10v_1p10v_25c.db"
}
if {[info exists ::env(SHARED_SRAM_DB)]} {
    set SHARED_SRAM_DB $::env(SHARED_SRAM_DB)
} else {
    set SHARED_SRAM_DB "$::env(PROJECT_ROOT)/syn/dc/lib/shared_sram_512kbyte_boundary_tt_1p10v_25c.db"
}
set target_library [list $STD_DB $RAMSP_DB $RAMTP_DB]
set link_library [concat "*" $target_library $SHARED_SRAM_DB dw_foundation.sldb]
set synthetic_library [list dw_foundation.sldb]
set RPT_DIR "$OUT_DIR/reports"
set NETLIST_DIR "$OUT_DIR/netlist"
file mkdir $RPT_DIR
file mkdir $NETLIST_DIR
file mkdir "$OUT_DIR/WORK"
define_design_lib WORK -path "$OUT_DIR/WORK"
set_svf "$NETLIST_DIR/${TOP}_drc.svf"

proc emit_report {path script} {
    if {[catch {redirect -file $path $script} msg]} {
        puts stderr "REPORT_FAILED: $path: $msg"
        exit 10
    }
}

read_ddc $BASE_DDC
current_design $TOP
link
read_sdc $BASE_SDC

# The interface-only shared-SRAM Liberty cell supplies input pin capacitances
# from the contest-provided RAMSP4096X16 TT 1.10 V 25 C model:
#   bus(A) = 0.001818 pF; pin(CEN) = 0.002070 pF.
# Only boundary loads are modeled; shared-SRAM area remains excluded.
# Each read-1/write-1 address bus is 15 bits (addr[0:14]).
set shared_addr_nets [get_nets -quiet {u_r2/sram_r1_addr* u_r2/sram_w1_addr*}]
if {[sizeof_collection $shared_addr_nets] != 30} {
    puts stderr "FATAL: expected 30 shared-SRAM address nets, found [sizeof_collection $shared_addr_nets]"
    exit 20
}
set shared_enable_net [get_nets -quiet {u_r2/sram_w0_en}]
if {[sizeof_collection $shared_enable_net] != 1} {
    puts stderr "FATAL: expected one shared-SRAM w0_en net"
    exit 21
}

set cfg [open "$RPT_DIR/drc_repair_configuration.rpt" w]
puts $cfg "BASE_DDC=$BASE_DDC"
puts $cfg "BASE_SDC=$BASE_SDC"
puts $cfg "METHOD=compile_ultra -incremental -no_autoungroup"
puts $cfg "SHARED_SRAM_ADDRESS_LOAD_PF=0.001818"
puts $cfg "SHARED_SRAM_ENABLE_LOAD_PF=0.002070"
puts $cfg "LOAD_MODEL=RAMSP4096X16 TT 1.10V 25C bus(A) and pin(CEN) as Liberty input pins"
puts $cfg "SHARED_SRAM_AREA=black_box_excluded_zero_area_interface_model"
puts $cfg "STD_DB=$STD_DB"
puts $cfg "RAMSP_DB=$RAMSP_DB"
puts $cfg "RAMTP_DB=$RAMTP_DB"
puts $cfg "SHARED_SRAM_DB=$SHARED_SRAM_DB"
close $cfg

emit_report "$RPT_DIR/constraints_before.rpt" {report_constraint -all_violators -significant_digits 6}
set compile_status [catch {compile_ultra -incremental -no_autoungroup} compile_msg]
puts "INCREMENTAL_COMPILE_STATUS=$compile_status $compile_msg"
if {$compile_status != 0} {
    exit 30
}

emit_report "$RPT_DIR/final_constraints.rpt" {report_constraint -all_violators -significant_digits 6}
emit_report "$RPT_DIR/qor.rpt" {report_qor -nosplit}
emit_report "$RPT_DIR/timing_max.rpt" {report_timing -delay_type max -max_paths 50 -input_pins -nets -transition_time -capacitance -significant_digits 6 -nosplit}
emit_report "$RPT_DIR/timing_min.rpt" {report_timing -delay_type min -max_paths 20 -significant_digits 6 -nosplit}
emit_report "$RPT_DIR/area.rpt" {report_area -nosplit}
emit_report "$RPT_DIR/area_hier.rpt" {report_area -hierarchy -nosplit}
emit_report "$RPT_DIR/power_groups.rpt" {report_power -groups {clock_network memory register combinational sequential io_pad black_box} -nosplit}
emit_report "$RPT_DIR/check_design.rpt" {check_design}
write -format verilog -hierarchy -output "$NETLIST_DIR/${TOP}_mapped.v"
write -format ddc -hierarchy -output "$NETLIST_DIR/${TOP}.ddc"
write_sdc -nosplit "$NETLIST_DIR/${TOP}.sdc"
puts "ICG_INCREMENTAL_DRC_REPAIR_COMPLETE"
exit
