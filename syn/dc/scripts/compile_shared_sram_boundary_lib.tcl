set LIB_FILE $::env(LIB_FILE)
set DB_FILE $::env(DB_FILE)
read_lib $LIB_FILE
write_lib shared_sram_512kbyte_boundary_tt_1p10v_25c -format db -output $DB_FILE
puts "SHARED_SRAM_BOUNDARY_DB_COMPLETE"
exit
