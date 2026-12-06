# Cold RTL activity annotated onto the same-corner mapped native SoC.
proc k64_clock_path {name} {
    return [string map [list "\\" "" "." "/"] $name]
}

proc k64_activity {pin attribute} {
    set value [get_attribute -quiet $pin $attribute]
    if {$value eq ""} {
        set net [get_nets -quiet -of_objects $pin]
        if {[sizeof_collection $net] == 1} { set value [get_attribute -quiet $net $attribute] }
    }
    return $value
}

proc k64_power_inputs {} {
    global env
    set result [dict create]
    foreach {key variable} {ddc_sha256 K64_SOC_DDC saif_sha256 K64_TASK_SAIF icg_sha256 K64_ICG_ACTIVITY} {
        dict set result $key [lindex [exec sha256sum -- $env($variable)] 0]
    }
    return $result
}

proc k64_bind_gated_clocks {gates} {
    set names [dict create]
    foreach_in_collection gate $gates {
        set name [get_object_name $gate]
        if {[string match */u_gate/u_cell [k64_clock_path $name]]} {
            dict set names [k64_clock_path $name] $name
        }
    }
    if {[dict size $names] == 0} {
        if {[info exists ::env(K64_ICG_ACTIVITY)]} { error "No mapped K64 gates for the supplied activity" }
        return
    }
    if {![info exists ::env(K64_ICG_ACTIVITY)]} { error "Measured K64 gate activity is required" }
    set bindings [open $::env(K64_ICG_ACTIVITY) r]
    set audit [open gated_activity.rpt w]
    set observed [dict create]
    set probes {}
    while {[gets $bindings line] >= 0} {
        lassign $line name er ep qr qp
        set path [k64_clock_path $name]
        if {![dict exists $names $path] || [dict exists $observed $path]} {
            error "Unexpected K64 gate activity $name"
        }
        dict set observed $path true
        foreach {pin_name rate probability} [list E $er $ep Q $qr $qp] {
            set pin [get_pins -quiet [list [dict get $names $path]/$pin_name]]
            if {[sizeof_collection $pin] != 1} { error "Missing K64 gate pin $name/$pin_name" }
            set before [k64_activity $pin switching_activity]
            set source [get_attribute -quiet $pin saif_toggle_rate_flag]
            set_switching_activity -period 1.0 -toggle_rate $rate -static_probability $probability $pin
            lappend probes [list $pin $rate $probability $before $source]
        }
    }
    close $bindings
    if {[dict size $observed] != [dict size $names]} { error "Incomplete mapped K64 gate activity" }
    propagate_switching_activity
    foreach probe $probes {
        lassign $probe pin expected_rate expected_probability before source
        set rate [k64_activity $pin switching_activity]
        set probability [k64_activity $pin static_probability]
        if {$rate eq "" || $probability eq "" || abs($rate-$expected_rate) > 0.000002 ||
            abs($probability-$expected_probability) > 0.000002} {
            error "K64 gate activity readback mismatch at [get_object_name $pin]"
        }
        puts $audit [list [get_object_name $pin] $before $source $rate $probability]
    }
    close $audit
    report_saif -hierarchy > saif_coverage.rpt
}

if {[catch {
    set_app_var target_library [list $env(K64_STD_DB)]
    set_app_var synthetic_library [list dw_foundation.sldb]
    set_app_var link_library [concat "*" $target_library $synthetic_library $env(K64_MEMORY_DBS)]
    source [file join [file dirname [info script]] platform_libraries.tcl]
    set_host_options -max_cores 4
    set_app_var power_enable_clock_scaling false
    set_app_var high_fanout_net_threshold 0
    saif_map -start
    set measured_gates [info exists env(K64_ICG_ACTIVITY)]
    if {$measured_gates} { set inputs [k64_power_inputs] }
    read_ddc $env(K64_SOC_DDC)
    current_design e203_soc_top
    if {![link]} { error "Could not link K64 SoC DDC for power" }
    reset_switching_activity
    if {![read_saif -input $env(K64_TASK_SAIF) -instance_name e203_soc_top -auto_map_names -verbose]} {
        error "Could not annotate the cold SAIF"
    }
    propagate_switching_activity
    set audit [open activity.rpt w]
    foreach {port expected} {hfextclk 0.3 u_k64_bridge/clk 0.3 io_pads_jtag_TCK_i_ival 0.0} {
        set pin [get_ports -quiet $port]
        if {![sizeof_collection $pin]} { set pin [get_pins $port] }
        set net [get_nets -quiet -of_objects $pin]
        if {[sizeof_collection $net] != 1} { error "Ambiguous SAIF clock $port" }
        set rate [get_attribute $net switching_activity]
        set probability [get_attribute $net static_probability]
        if {abs($rate - $expected) > 0.00001} { error "Incorrect SAIF clock activity at $port" }
        puts $audit [list $port [get_object_name $net] $rate $probability]
    }
    close $audit
    set gates [get_cells -hierarchical -filter {is_hierarchical == false && (ref_name =~ CLKL* || ref_name =~ CKLN*)}]
    set ai_gates [filter_collection $gates {full_name =~ u_k64_bridge/*}]
    puts "K64_ICG_CELLS soc=[sizeof_collection $gates] engine=[sizeof_collection $ai_gates]"
    k64_bind_gated_clocks $ai_gates

    set registers [get_cells -hierarchical -filter {is_hierarchical == false && is_sequential == true && full_name =~ u_k64_bridge/engine/u_kse/u_mm/u_arr/*llmt/*}]
    foreach label {prod_q sum4_q sum16_q block_q accumulated out_acc} {
        set cells [filter_collection $registers "full_name =~ */${label}_reg*"]
        set pins [get_pins -of_objects $cells -filter {direction == out}]
        set nets [get_nets -of_objects $pins]
        if {![sizeof_collection $nets]} { error "No connected LLMT data output nets for $label" }
        report_saif -only $nets -hierarchy > "${label}_coverage.rpt"
        puts "K64_LLMT_DATA_COVERAGE stage=$label cells=[sizeof_collection $cells] outputs=[sizeof_collection $pins] nets=[sizeof_collection $nets]"
    }
    if {$measured_gates && $inputs ne [k64_power_inputs]} { error "Coverage inputs changed" }
    puts K64_LLMT_COVERAGE_PASS
} failure]} {
    puts stderr "K64_LLMT_COVERAGE_FAIL $failure"
    exit 1
}
exit
