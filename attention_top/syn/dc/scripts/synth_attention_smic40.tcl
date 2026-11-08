set TOP dma_parallel_top
set PROJECT_ROOT $::env(PROJECT_ROOT)
set MXE_ROOT $::env(MXE_ROOT)
set OUT_DIR $::env(OUT_DIR)
set STD_DB "/home/user005/asic_lib/SMIC40/S40/smic/SCC40NLL_VHSC40_HVT_V0.1/SCC40NLL_VHSC40_HVT_V0p1/liberty/1.1v/scc40nll_vhsc40_hvt_tt_v1p1_25c_basic.db"
set SRAM_DB "$MXE_ROOT/syn/smic40_macro/RAMSP128X16_tt_1p10v_1p10v_25c.db"
set RPT_DIR "$OUT_DIR/reports"
set NETLIST_DIR "$OUT_DIR/netlist"
file mkdir $RPT_DIR
file mkdir $NETLIST_DIR
file mkdir "$OUT_DIR/WORK"

set target_library [list $STD_DB $SRAM_DB]
set link_library [concat "*" $target_library]
set synthetic_library [list dw_foundation.sldb]
set search_path [list "$PROJECT_ROOT/rtl"]
set_app_var hdlin_enable_presto true
set hdlin_unresolved_modules black_box
catch {set_app_var sh_continue_on_error false}
define_design_lib WORK -path "$OUT_DIR/WORK"
set_svf "$NETLIST_DIR/${TOP}.svf"

# The behavioral 512 KiB shared SRAM is deliberately not analyzed. Its single
# instance remains a zero-area black box; the 264 reuse-buffer macros are real.
set rtl_files [list]
set flist [open "$PROJECT_ROOT/filelists/attention.f" r]
while {[gets $flist line] >= 0} {
    set line [string trim $line]
    if {$line eq "" || [string index $line 0] eq "#"} { continue }
    if {[string match "*shared_sram_512kbyte.v" $line]} { continue }
    lappend rtl_files "$PROJECT_ROOT/filelists/$line"
}
close $flist

set source_log [open "$RPT_DIR/sources.rpt" w]
puts $source_log "TOP=$TOP"
puts $source_log "SHARED_SRAM_BEHAVIORAL_SOURCE=EXCLUDED"
puts $source_log "SHARED_SRAM_INSTANCE=BLACK_BOX_ZERO_AREA"
puts $source_log "REUSE_BUFFER_SRAM=INCLUDED_AS_RAMSP128X16"
foreach source $rtl_files { puts $source_log $source }
close $source_log

analyze -format sverilog -define {USE_ACC MXFP8_USE_SMIC40_SRAM} $rtl_files
elaborate $TOP
current_design $TOP
link
uniquify

set shared_cells [get_cells -hierarchical -quiet *u_shared_sram*]
if {[sizeof_collection $shared_cells] > 0} {
    set_dont_touch $shared_cells true
}

proc emit_report {path script} {
    if {[catch {redirect -file $path $script} msg]} {
        set fp [open $path w]
        puts $fp "REPORT_FAILED: $msg"
        close $fp
    }
}

set cfg [open "$RPT_DIR/configuration.rpt" w]
puts $cfg "TOP=$TOP"
puts $cfg "ARCHITECTURE=DMA+NICE+quantizer+4x4lane_MXE+dual_128x128_activation_weight_reuse_buffers"
puts $cfg "PROCESS=SMIC40"
puts $cfg "STD_CELL=SCC40NLL_VHSC40_HVT TT 1.10V 25C basic"
puts $cfg "REUSE_SRAM=RAMSP128X16 TT 1.10V 25C"
puts $cfg "SHARED_SRAM_512KIB=BLACK_BOX_EXCLUDED_FROM_AREA"
puts $cfg "E203=NOT_INSTANTIATED_EXCLUDED_FROM_AREA"
puts $cfg "STD_DB=$STD_DB"
puts $cfg "SRAM_DB=$SRAM_DB"
puts $cfg "CLOCK_PERIOD_NS=6.667"
puts $cfg "CLOCK_UNCERTAINTY_NS=0.050"
puts $cfg "INPUT_DELAY_NS=0.100"
puts $cfg "OUTPUT_DELAY_NS=0.100"
puts $cfg "OUTPUT_LOAD_PF=0.010"
puts $cfg "INPUT_DRIVE=0.050"
puts $cfg "POWER_ACTIVITY=DC vectorless defaults; no SAIF"
puts $cfg "COMPILE=compile_ultra -no_autoungroup"
close $cfg

emit_report "$RPT_DIR/check_design_pre.rpt" {check_design}
create_clock -name clk -period 6.667 [get_ports clk]
set_clock_uncertainty 0.050 [get_clocks clk]
set_dont_touch_network [get_ports clk]
set active_inputs [remove_from_collection [all_inputs] [get_ports {clk rst_n}]]
set_input_delay 0.100 -clock clk $active_inputs
set_drive 0.050 $active_inputs
set_false_path -from [get_ports rst_n]
set_output_delay 0.100 -clock clk [all_outputs]
set_load 0.010 [all_outputs]

compile_ultra -no_autoungroup

set macro_cells [get_cells -hierarchical -quiet * -filter "ref_name == RAMSP128X16"]
set shared_after [get_cells -hierarchical -quiet *u_shared_sram*]
set check [open "$RPT_DIR/memory_accounting.rpt" w]
puts $check "RAMSP128X16_COUNT=[sizeof_collection $macro_cells]"
puts $check "EXPECTED_REUSE_BUFFER_MACRO_COUNT=264"
puts $check "EXPECTED_LAYOUT=2 buffer types x 2 banks x 66 macros"
puts $check "SHARED_SRAM_INSTANCE_COUNT=[sizeof_collection $shared_after]"
puts $check "SHARED_SRAM_AREA_ACCOUNTING=zero-area black box; excluded"
puts $check "E203_INSTANCE_COUNT=0"
close $check

emit_report "$RPT_DIR/qor.rpt" {report_qor -nosplit}
emit_report "$RPT_DIR/timing_max.rpt" {report_timing -delay_type max -max_paths 50 -input_pins -nets -transition_time -capacitance -nosplit}
emit_report "$RPT_DIR/timing_min.rpt" {report_timing -delay_type min -max_paths 20 -nosplit}
emit_report "$RPT_DIR/area.rpt" {report_area -nosplit}
emit_report "$RPT_DIR/area_hier.rpt" {report_area -hierarchy -nosplit}
emit_report "$RPT_DIR/power_groups.rpt" {report_power -groups {clock_network register combinational sequential io_pad black_box} -nosplit}
emit_report "$RPT_DIR/power_hier.rpt" {report_power -hierarchy -nosplit}
emit_report "$RPT_DIR/references.rpt" {report_reference -hierarchy -nosplit}
emit_report "$RPT_DIR/check_design.rpt" {check_design}
emit_report "$RPT_DIR/final_constraints.rpt" {report_constraint -all_violators -nosplit}
emit_report "$RPT_DIR/clocks.rpt" {report_clock -attributes -nosplit}

write -format verilog -hierarchy -output "$NETLIST_DIR/${TOP}_mapped.v"
write -format ddc -hierarchy -output "$NETLIST_DIR/${TOP}.ddc"
write_sdc -nosplit "$NETLIST_DIR/${TOP}.sdc"
exit
