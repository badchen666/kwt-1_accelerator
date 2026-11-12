set TOP dma_parallel_top
set_host_options -max_cores 4
set PROJECT_ROOT $::env(PROJECT_ROOT)
set MXE_ROOT $::env(MXE_ROOT)
set SOFTMAX_ROOT $::env(SOFTMAX_ROOT)
set OUT_DIR $::env(OUT_DIR)
set STD_DB "/home/user005/asic_lib/SMIC40/S40/smic/SCC40NLL_VHSC40_HVT_V0.1/SCC40NLL_VHSC40_HVT_V0p1/liberty/1.1v/scc40nll_vhsc40_hvt_tt_v1p1_25c_basic.db"
set RAMSP_DB "$MXE_ROOT/syn/smic40_macro/RAMSP128X16_tt_1p10v_1p10v_25c.db"
set RAMTP_DB "$SOFTMAX_ROOT/syn/smic40_macro/RAMTP128X16_tt_1p10v_1p10v_25c.db"
set RPT_DIR "$OUT_DIR/reports"
set NETLIST_DIR "$OUT_DIR/netlist"
file mkdir $RPT_DIR
file mkdir $NETLIST_DIR
file mkdir "$OUT_DIR/WORK"

set target_library [list $STD_DB $RAMSP_DB $RAMTP_DB]
set link_library [concat "*" $target_library dw_foundation.sldb]
set synthetic_library [list dw_foundation.sldb]
set search_path [list "$PROJECT_ROOT/rtl" "$PROJECT_ROOT/rtl/gelu" "$PROJECT_ROOT/attention_top/rtl"]
set_app_var hdlin_enable_presto true
set hdlin_unresolved_modules black_box
catch {set_app_var sh_continue_on_error false}
define_design_lib WORK -path "$OUT_DIR/WORK"
set_svf "$NETLIST_DIR/${TOP}.svf"

# The behavioral 512 KiB shared SRAM is deliberately excluded and retained as
# one zero-area black box. Reuse-buffer and Softmax data macros are real.
# FFN1 Q8.8 spill uses this existing shared SRAM and adds no private macro.
set rtl_files [list]
set flist [open "$PROJECT_ROOT/filelists/encoder_full.f" r]
while {[gets $flist line] >= 0} {
    set line [string trim $line]
    if {$line eq "" || [string index $line 0] eq "#"} { continue }
    if {[string match "*shared_sram_512kbyte.v" $line]} { continue }
    lappend rtl_files "$PROJECT_ROOT/filelists/$line"
}
close $flist

set source_log [open "$RPT_DIR/sources.rpt" w]
puts $source_log "TOP=$TOP"
puts $source_log "FLIST=filelists/encoder_full.f"
puts $source_log "DEFINES=SYNTHESIS USE_ACC ENCODER_N6 ENCODER_FULL ENCODER_GELU_RTL MXFP8_USE_SMIC40_SRAM SOFTMAX_USE_SMIC40_SRAM"
puts $source_log "SHARED_SRAM_BEHAVIORAL_SOURCE=EXCLUDED"
puts $source_log "SHARED_SRAM_INSTANCE=BLACK_BOX_ZERO_AREA"
puts $source_log "FFN1_SPILL=SHARED_SRAM_Q8.8_LOW_2X2KIB_HIGH_9X2KIB_G_HI_72X512B_NO_PRIVATE_MACRO"
puts $source_log "REUSE_BUFFER_SRAM=132_RAMSP128X16_INCLUDED"
puts $source_log "SOFTMAX_SRAM=8_RAMTP128X16_INCLUDED"
foreach source $rtl_files { puts $source_log $source }
close $source_log

if {![analyze -format sverilog -define {SYNTHESIS USE_ACC ENCODER_N6 ENCODER_FULL ENCODER_GELU_RTL MXFP8_USE_SMIC40_SRAM SOFTMAX_USE_SMIC40_SRAM} $rtl_files]} {
    puts "FATAL: RTL analysis failed"
    exit 2
}
if {![elaborate $TOP]} {
    puts "FATAL: Top-level elaboration failed"
    exit 3
}
current_design $TOP
# link returns false for the intentional shared_sram_512kbyte black box.
# Instance and post-compile checks reject accidental integration omissions.
set link_status [link]
puts "INFO: link_status=$link_status; shared SRAM is the sole permitted unresolved reference"
uniquify

set shared_cells [get_cells -hierarchical -quiet *u_shared_sram*]
if {[sizeof_collection $shared_cells] != 1} {
    puts "FATAL: Expected one shared SRAM black box, found [sizeof_collection $shared_cells]"
    exit 5
}
set_dont_touch $shared_cells true
foreach required_instance {u_softmax u_n6_stream u_n6_ln u_ffn1_gelu} {
    set instance_cells [get_cells -hierarchical -quiet $required_instance]
    if {[sizeof_collection $instance_cells] != 1} {
        puts "FATAL: Required instance $required_instance missing or duplicated"
        exit 6
    }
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
puts $cfg "ARCHITECTURE=DMA+NICE+quantizer+2MXE_2lane+full_Softmax+two_LN_sessions+FFN1_Q88_spill+bias+GELU_RTL+shared_MXFP8+FFN2_reuse"
puts $cfg "LN_CONFIG=4lane_single_LUT_rsqrt_II1"
puts $cfg "GELU_CONFIG=Q8.8_LUT512_Q20_4lane_II1"
puts $cfg "FFN1_SPILL=shared SRAM Q8.8 low 2x2KiB + high 9x2KiB + G_hi 72x512B; no private spill SRAM macro"
puts $cfg "PROCESS=SMIC40"
puts $cfg "STD_CELL=SCC40NLL_VHSC40_HVT TT 1.10V 25C basic"
puts $cfg "REUSE_SRAM=RAMSP128X16 TT 1.10V 25C"
puts $cfg "SOFTMAX_SRAM=RAMTP128X16 TT 1.10V 25C"
puts $cfg "EXPECTED_RAMSP128X16_COUNT=132"
puts $cfg "EXPECTED_RAMTP128X16_COUNT=8; shared S Vector 4 + Exp FIFO 4"
puts $cfg "SHARED_SRAM_512KIB=BLACK_BOX_EXCLUDED_FROM_AREA"
puts $cfg "E203=NOT_INSTANTIATED_EXCLUDED_FROM_AREA"
puts $cfg "STD_DB=$STD_DB"
puts $cfg "RAMSP_DB=$RAMSP_DB"
puts $cfg "RAMTP_DB=$RAMTP_DB"
puts $cfg "CLOCK_PERIOD_NS=6.667"
puts $cfg "CLOCK_UNCERTAINTY_NS=0.050"
puts $cfg "INPUT_DELAY_NS=0.100"
puts $cfg "OUTPUT_DELAY_NS=0.100"
puts $cfg "OUTPUT_LOAD_PF=0.010"
puts $cfg "INPUT_DRIVE=0.050"
puts $cfg "POWER_ACTIVITY=DC vectorless defaults; no SAIF"
puts $cfg "COMPILE=compile_ultra -no_autoungroup"
puts $cfg "LAYOUT_STAGE=prelayout"
close $cfg

emit_report "$RPT_DIR/check_design_pre.rpt" {check_design}
emit_report "$RPT_DIR/references_pre.rpt" {report_reference -hierarchy -nosplit}
create_clock -name clk -period 6.667 [get_ports clk]
set_clock_uncertainty 0.050 [get_clocks clk]
set_dont_touch_network [get_ports clk]
set tp_write_pins [get_pins -hierarchical -quiet * -filter "full_name =~ *CLKB"]
if {[sizeof_collection $tp_write_pins] != 8} {
    puts "FATAL: Expected 8 RAMTP CLKB pins, found [sizeof_collection $tp_write_pins]"
    exit 7
}
create_generated_clock -name softmax_sram_write -source [get_ports clk] -divide_by 1 -invert $tp_write_pins
# Explicit module-level gated clocks.  Their enables are latched only while
# the source clock is low; all five domains retain the 6.667 ns source period.
create_generated_clock -name mxe_gated_clk -source [get_ports clk] -divide_by 1 \
    [get_pins u_mxe_clk_gate/gclk]
create_generated_clock -name softmax_compute_gated_clk -source [get_ports clk] -divide_by 1 \
    [get_pins u_softmax/u_softmax_compute_clk_gate/gclk]
create_generated_clock -name ln_core_gated_clk -source [get_ports clk] -divide_by 1 \
    [get_pins u_n6_ln/u_ln_core_clk_gate/gclk]
create_generated_clock -name shared_quant_gated_clk -source [get_ports clk] -divide_by 1 \
    [get_pins u_n6_ln/u_shared_quant_clk_gate/gclk]
create_generated_clock -name ffn1_gelu_gated_clk -source [get_ports clk] -divide_by 1 \
    [get_pins u_ffn1_clk_gate/gclk]
# Additional hand-gated compute, SRAM-bank and valid-qualified stage clocks.
set added_clock_count 0
foreach_in_collection pin [get_pins -hierarchical -quiet * -filter "full_name =~ *clk_gate/gclk"] {
    set pin_name [get_object_name $pin]
    if {[lsearch -exact {u_mxe_clk_gate/gclk u_softmax/u_softmax_compute_clk_gate/gclk u_n6_ln/u_ln_core_clk_gate/gclk u_n6_ln/u_shared_quant_clk_gate/gclk u_ffn1_clk_gate/gclk} $pin_name] >= 0} {continue}
    incr added_clock_count
    create_generated_clock -name fine_gated_$added_clock_count -source [get_ports clk] -divide_by 1 $pin
}
puts "ADDED_MANUAL_CLOCKS=$added_clock_count"
# The library's integrated cells have pre/post test-control attributes.
# Manual gates bind to CLKLANAQ with TE=0; inferred banks use latch+AND so
# no new, unconnected test-mode port is introduced by Power Compiler.
set_clock_gating_style -sequential_cell latch -positive_edge_logic {and} -control_point none -minimum_bitwidth 8 -max_fanout 64
set active_inputs [remove_from_collection [all_inputs] [get_ports {clk rst_n}]]
set_input_delay 0.100 -clock clk $active_inputs
set_drive 0.050 $active_inputs
set_false_path -from [get_ports rst_n]
set_output_delay 0.100 -clock clk [all_outputs]
set_load 0.010 [all_outputs]

write -format ddc -hierarchy -output "$NETLIST_DIR/elaborated.ddc"
compile_ultra -gate_clock -no_autoungroup
set_max_area 1038089.280126
compile_ultra -incremental -no_autoungroup
emit_report "$RPT_DIR/clock_gating.rpt" {report_clock_gating -nosplit}

set ramsp_cells [get_cells -hierarchical -quiet * -filter "ref_name == RAMSP128X16"]
set ramtp_cells [get_cells -hierarchical -quiet * -filter "ref_name == RAMTP128X16"]
set ramsp_count [sizeof_collection $ramsp_cells]
set ramtp_count [sizeof_collection $ramtp_cells]
set shared_after [get_cells -hierarchical -quiet *u_shared_sram*]
set check [open "$RPT_DIR/memory_accounting.rpt" w]
puts $check "RAMSP128X16_COUNT=$ramsp_count"
puts $check "EXPECTED_RAMSP128X16_COUNT=132"
puts $check "REUSE_BUFFER_LAYOUT=2 buffer types x 2 banks x 33 macros"
puts $check "RAMTP128X16_COUNT=$ramtp_count"
puts $check "EXPECTED_RAMTP128X16_COUNT=8"
puts $check "SOFTMAX_LAYOUT=shared S Vector Buffer 4 + Exp FIFO 4; no second LN/GELU S Vector copy"
puts $check "FFN1_SPILL_PRIVATE_MACRO_COUNT=0; uses shared_sram_512kbyte address space"
puts $check "SHARED_SRAM_INSTANCE_COUNT=[sizeof_collection $shared_after]"
puts $check "SHARED_SRAM_AREA_ACCOUNTING=zero-area black box; excluded"
puts $check "E203_INSTANCE_COUNT=0"
close $check
if {$ramsp_count != 132 || $ramtp_count != 8} {
    puts "FATAL: Macro count mismatch: RAMSP=$ramsp_count RAMTP=$ramtp_count"
    exit 8
}

set integration [open "$RPT_DIR/integration_accounting.rpt" w]
foreach required_instance {u_mxe u_softmax u_n6_stream u_n6_ln u_ffn1_gelu u_shared_sram} {
    set instance_cells [get_cells -hierarchical -quiet $required_instance]
    puts $integration "$required_instance=[sizeof_collection $instance_cells]"
}
puts $integration "FULL_ENCODER_PATH=INCLUDED_BY_ENCODER_FULL"
puts $integration "GELU_RTL_PATH=INCLUDED_BY_ENCODER_GELU_RTL"
puts $integration "FFN1_Q88_SHARED_SRAM_SPILL=INCLUDED"
puts $integration "LN_CONFIG=4_LANES_SINGLE_LUT_II1"
close $integration

emit_report "$RPT_DIR/qor.rpt" {report_qor -nosplit}
emit_report "$RPT_DIR/timing_max.rpt" {report_timing -delay_type max -max_paths 50 -input_pins -nets -transition_time -capacitance -nosplit}
emit_report "$RPT_DIR/timing_min.rpt" {report_timing -delay_type min -max_paths 20 -nosplit}
emit_report "$RPT_DIR/area.rpt" {report_area -nosplit}
emit_report "$RPT_DIR/area_hier.rpt" {report_area -hierarchy -nosplit}
emit_report "$RPT_DIR/resources.rpt" {report_resources -hierarchy -nosplit}
emit_report "$RPT_DIR/power_groups.rpt" {report_power -groups {clock_network register combinational sequential io_pad black_box} -nosplit}
emit_report "$RPT_DIR/power_hier.rpt" {report_power -hierarchy -nosplit}
emit_report "$RPT_DIR/references.rpt" {report_reference -hierarchy -nosplit}
emit_report "$RPT_DIR/registers.rpt" {report_register -nosplit}
emit_report "$RPT_DIR/check_design.rpt" {check_design}
emit_report "$RPT_DIR/final_constraints.rpt" {report_constraint -all_violators -nosplit}
emit_report "$RPT_DIR/clocks.rpt" {report_clock -attributes -nosplit}

write -format verilog -hierarchy -output "$NETLIST_DIR/${TOP}_mapped.v"
write -format ddc -hierarchy -output "$NETLIST_DIR/${TOP}.ddc"
write_sdc -nosplit "$NETLIST_DIR/${TOP}.sdc"
puts "OPTIMIZED_SYNTHESIS_PASS"
exit
