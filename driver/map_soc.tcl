# Reuse the frozen mapped E203 and shared SRAM, then link the K64 hierarchy.
if {[catch {
    set_app_var target_library [list $env(K64_STD_DB)]
    set_app_var synthetic_library [list dw_foundation.sldb]
    set_app_var link_library [concat "*" $target_library $synthetic_library $env(K64_MEMORY_DBS)]
    source [file join [file dirname [info script]] platform_libraries.tcl]
    set_app_var search_path [concat [get_app_var search_path] [list $env(K64_PLATFORM_RTL)]]
    set_host_options -max_cores 6
    file mkdir WORK netlist
    define_design_lib WORK -path WORK
    read_ddc $env(K64_PLATFORM_DDC)
    current_design e203_soc_top
    if {![link]} { error "Link frozen platform" }
    foreach {instance module} {u_e203_subsys_top e203_subsys_top u_kwt_shared kwt_shared_sram32} {
        set cell [get_cells $instance]
        if {[sizeof_collection $cell] != 1} { error "Missing preserved platform instance $instance" }
        set old [get_attribute $cell ref_name]
        if {$old ne $module} { rename_design $old $module }
    }
    # The arbiter broadcasts its error to every requester. The frozen mapped
    # platform kept the CPU copy and pruned its original external copies.
    current_design e203_subsys_top
    set main [get_attribute [get_cells u_e203_subsys_main] ref_name]
    current_design $main
    set response_error [get_nets -quiet mem_icb_rsp_err]
    if {[sizeof_collection $response_error] != 1} { error "Missing shared arbiter error net" }
    create_port -direction out k64_native_rsp_error
    connect_net $response_error [get_ports k64_native_rsp_error]
    current_design e203_subsys_top
    create_port -direction out k64_native_rsp_error
    create_net k64_native_rsp_error
    connect_net [get_nets k64_native_rsp_error] [get_pins u_e203_subsys_main/k64_native_rsp_error]
    connect_net [get_nets k64_native_rsp_error] [get_ports k64_native_rsp_error]
    current_design e203_soc_top
    remove_design e203_soc_top
    read_ddc $env(K64_AI_DDC)
    set input_file [open native_top_input.v w]
    puts $input_file "`include \"[file join $env(K64_PLATFORM_RTL) e203_defines.v]\""
    puts $input_file "`include \"$env(K64_NATIVE_TOP)\""
    close $input_file
    if {![analyze -format sverilog -define {SYNTHESIS ARM_UD_MODEL KWT_EXTERNAL_NICE KWT_PLATFORM_LOADER} native_top_input.v]} {
        error "Analyze native top"
    }
    if {![elaborate e203_soc_top]} { error "Elaborate native top" }
    current_design e203_soc_top
    if {![link]} { error "Link native top" }
    reset_design
    if {[sizeof_collection [all_clocks]]} { remove_clock [all_clocks] }
    create_clock -name hf_input -period 6.666667 [get_ports hfextclk]
    create_clock -name lf_input -period 30517.578125 [get_ports lfextclk]
    create_clock -name jtag_input -period 100.0 [get_ports io_pads_jtag_TCK_i_ival]
    create_generated_clock -name hf_ai -source [get_ports hfextclk] -divide_by 1 [get_pins u_k64_bridge/clk]
    set_clock_groups -asynchronous -group [get_clocks {hf_input hf_ai}] -group [get_clocks lf_input] -group [get_clocks jtag_input]
    set_clock_uncertainty 0.050 [all_clocks]
    set_clock_transition 0.080 [all_clocks]
    set_dont_touch_network [get_ports {lfextclk io_pads_jtag_TCK_i_ival}]
    set_case_analysis 0 [get_ports io_pads_bootrom_n_i_ival]
    foreach n {io_pads_dbgmode0_n_i_ival io_pads_dbgmode1_n_i_ival io_pads_dbgmode2_n_i_ival} {
        set_case_analysis 1 [get_ports $n]
    }
    set mode_nets [get_nets -hierarchical -filter {full_name =~ *pllbypass || full_name =~ *plloutdivby1}]
    if {[sizeof_collection $mode_nets]} {
        foreach_in_collection pin [get_pins -of_objects $mode_nets -filter {direction == out}] { set_case_analysis 1 $pin }
    }
    set inputs [remove_from_collection [all_inputs] [get_ports {hfextclk lfextclk io_pads_jtag_TCK_i_ival}]]
    foreach clock {hf_input lf_input jtag_input} {
        set_input_delay 1.000 -clock $clock -add_delay $inputs
        set_output_delay 1.000 -clock $clock -add_delay [all_outputs]
    }
    set_driving_cell -lib_cell BUFV4RD_12TR40 $inputs
    set_load 0.010 [all_outputs]
    set_fix_multiple_port_nets -all -buffer_constants
    set_fix_hold [all_clocks]
    set_dont_touch [get_cells {u_e203_subsys_top u_kwt_shared u_k64_bridge}] true
    compile_ultra -no_autoungroup
    compile -incremental_mapping -only_hold_time
    foreach {macro expected} {RAMSP4KX64 24 RAMSP8KX32 4 ROM1KX32 1} {
        set actual [sizeof_collection [get_cells -hierarchical -filter "ref_name == $macro"]]
        if {$actual != $expected} { error "Platform macro $macro count is $actual, expected $expected" }
    }
    report_area -hierarchy -nosplit > area.rpt
    report_qor > qor.rpt
    report_timing -delay_type max -max_paths 15 > setup.rpt
    report_timing -delay_type min -max_paths 15 > hold.rpt
    report_clock -nosplit > clocks.rpt
    check_design > check_design.rpt
    report_reference -hierarchy -nosplit > references.rpt
    write -format ddc -hierarchy -output netlist/e203_soc_top.ddc
    write -format verilog -hierarchy -output netlist/e203_soc_top_mapped.v
    source [file join [file dirname [info script]] soc_sta.tcl]
    k64_soc_slacks
    puts K64_SOC_MAP_PASS
} failure]} {
    puts stderr "K64_SOC_MAP_FAIL $failure"
    exit 1
}
exit
