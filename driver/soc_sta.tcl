# Qualify a freshly mapped SoC or reopen its DDC in a standalone run.
proc k64_soc_slacks {} {
    foreach delay {max min} {
        set paths [get_timing_paths -delay_type $delay -max_paths 1]
        if {[sizeof_collection $paths] == 0} { error "No $delay path" }
        set worst Inf
        foreach_in_collection path $paths {
            set worst [expr {min($worst, [get_attribute $path slack])}]
        }
        puts "K64_SOC_TIMING $delay $worst"
    }
}

if {[info exists env(K64_STANDALONE_STA)] && $env(K64_STANDALONE_STA) eq "1"} {
    if {[catch {
        set_app_var target_library [list $env(K64_STD_DB)]
        set_app_var synthetic_library [list dw_foundation.sldb]
        set_app_var link_library [concat "*" $target_library $synthetic_library $env(K64_MEMORY_DBS)]
        source [file join [file dirname [info script]] platform_libraries.tcl]
        set_host_options -max_cores 4
        read_ddc $env(K64_SOC_DDC)
        current_design e203_soc_top
        if {![link]} { error "Could not link the mapped K64 SoC" }
        if {[sizeof_collection [get_clocks {hf_input hf_ai lf_input jtag_input}]] != 4} {
            error "Frozen SoC clock constraints were not restored"
        }
        report_timing -delay_type max -max_paths 8 -significant_digits 8 > setup_reopened.rpt
        report_timing -delay_type min -max_paths 8 -significant_digits 8 > hold_reopened.rpt
        k64_soc_slacks
        puts K64_SOC_MAP_PASS
    } failure]} {
        puts stderr "K64_SOC_REOPEN_FAIL $failure"
        exit 1
    }
    exit
}
