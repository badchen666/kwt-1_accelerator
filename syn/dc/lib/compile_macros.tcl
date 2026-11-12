set lib_path "/home/user005/lib2db/libs/libs/TP1024X16/"
set db_path "/home/user005/lib2db/db/dbs/TP1024X16/"
file mkdir $db_path
foreach libfile [glob -nocomplain -directory $lib_path *.lib]{
	read_lib $libfile
	set libname [get_object_name [get_libs *]]
	set filename [file rootname [file tail $libfile]]
	write_lib $libname -format db -output "${db_path}/${filename}.db"

}