# Keep the same in-memory platform macro models as the selected four-core DDC.
set original_liberty_handles {}
set platform_memory /home/user005/asic_lib/platform_hbirdv2_original/rtl/e203/mem_gen
if {[info exists env(K64_PLATFORM_LIBERTY)]} { set platform_memory $env(K64_PLATFORM_LIBERTY) }
foreach macro {RAMSP8KX32 ROM1KX32} {
    set lib ${macro}_ss_0p99v_0p99v_125c
    set path [file join $platform_memory $macro lib $lib.lib]
    if {![read_lib $path]} { error "Could not read original Liberty $path" }
    set model [get_lib_cells -quiet */$macro]
    if {[sizeof_collection $model] != 1 || [get_object_name $model] ne "$lib/$macro"} {
        error "Ambiguous macro model $macro"
    }
    set handle [get_attribute [get_libs $lib] source_file_name]
    if {[file exists $handle]} { error "Unexpected on-disk platform DB $handle" }
    lappend original_liberty_handles $handle
}
set_app_var link_library [concat $link_library $original_liberty_handles]
