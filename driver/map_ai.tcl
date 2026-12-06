# SS engine mapping. The native SoC is qualified separately.
if {[catch {
    set src $env(K64_ENGINE)
    set_app_var target_library [list $env(K64_STD_DB)]
    set_app_var synthetic_library [list dw_foundation.sldb]
    set_app_var link_library [concat "*" $target_library $synthetic_library $env(K64_MEMORY_DBS)]
    set_host_options -max_cores 6
    file mkdir WORK netlist
    define_design_lib WORK -path WORK
    set sources {}
    foreach name {kse_pkg kse_arith kse_exp_rom kse_gelu_rom kse_post kse_softmax kse_ln
                  kse_rowstore kse_pfifo kse_loader k64_dot k64_array kse_mm kse_pass kse_top} {
        lappend sources $src/rtl/kse/$name.sv
    }
    lappend sources $src/rtl/kse_soc/kse_soc_fifo.sv $src/rtl/kse_soc/kse_eng_icb.sv $env(K64_BRIDGE)
    foreach f $sources {
        if {![analyze -format sverilog -define {ARM_UD_MODEL SYNTHESIS} $f]} { error "analyze $f" }
    }
    if {![elaborate k64_nice_bridge]} { error "elaborate K64" }
    if {![link]} { error "link K64" }
    set stage_gates [get_cells -hierarchical -filter {ref_name == k64_icg}]
    if {[sizeof_collection $stage_gates] != 57} { error "Incomplete K64 clock-gate binding" }
    # Keep the two weight-clock branches separate during mapping.
    set_dont_touch $stage_gates true
    create_clock -name core_clk -period 6.666667 [get_ports clk]
    set_clock_uncertainty 0.050 [all_clocks]
    set_clock_transition 0.080 [all_clocks]
    set_false_path -from [get_ports rst_n]
    set inputs [remove_from_collection [all_inputs] [get_ports {clk rst_n}]]
    set_input_delay 0.25 -clock core_clk $inputs
    set_output_delay 0.25 -clock core_clk [all_outputs]
    set_driving_cell -lib_cell BUFV4RD_12TR40 $inputs
    set_load 0.010 [all_outputs]
    set_max_fanout 32 [current_design]
    set_fix_multiple_port_nets -all -buffer_constants
    set_fix_hold [all_clocks]
    set_clock_gating_style -sequential_cell latch -positive_edge_logic {integrated:CLKLANAQV4_12TR40} -control_point after -minimum_bitwidth 4 -max_fanout 64
    compile_ultra -gate_clock -no_autoungroup
    compile -incremental_mapping -only_hold_time
    report_area -hierarchy -nosplit > area.rpt
    report_qor > qor.rpt
    report_timing -delay_type max -max_paths 10 > setup.rpt
    report_timing -delay_type min -max_paths 10 > hold.rpt
    write -format ddc -hierarchy -output netlist/k64_nice_bridge.ddc
    write -format verilog -hierarchy -output netlist/k64_nice_bridge.v
    foreach delay {max min} {
        set path [get_timing_paths -delay_type $delay -max_paths 1]
        if {[sizeof_collection $path] != 1} { error "No $delay path" }
        puts "K64_AI_TIMING $delay [get_attribute $path slack]"
    }
    puts K64_AI_MAP_PASS
} failure]} {
    puts stderr "K64_AI_MAP_FAIL $failure"
    exit 1
}
exit
