# Run from any working directory: vivado -mode batch -source scripts/create_project.tcl
# Optional Tcl argument: sequential | parallel | systolic (matrix engine inside the network)
set root [file normalize [file join [file dirname [info script]] ..]]
set arch systolic
if {[info exists argv] && [llength $argv] > 0} {set arch [lindex $argv 0]}
set engines [dict create sequential 0 parallel 1 systolic 2]
if {![dict exists $engines $arch]} {error "Select sequential, parallel, or systolic"}
set out [file join $root build $arch]
if {[file exists [file join $out MatrixCore.xpr]]} {error "Project exists: $out. Open it or rename the build folder."}
if {[llength [get_parts -quiet xc7a100tcsg324-1]] == 0} {error "Install Artix-7 device support first."}
create_project MatrixCore $out -part xc7a100tcsg324-1
set_property target_language Verilog [current_project]
# rtl/ is split into subfolders by role. Collect every .v file below it.
proc rtl_files {dir} {
    set files [glob -nocomplain -directory $dir *.v]
    foreach sub [glob -nocomplain -type d -directory $dir *] {
        lappend files {*}[rtl_files $sub]
    }
    return $files
}
add_files -fileset sources_1 [rtl_files [file join $root rtl]]
add_files -fileset constrs_1 [file join $root constraints nexys_a7_100t.xdc]
add_files -fileset sim_1 [glob [file join $root simulation *.sv]]
set_property top neuralcore_top [get_filesets sources_1]
set_property generic "ENGINE=[dict get $engines $arch]" [get_filesets sources_1]
set_property top tb_nn_inference_core [get_filesets sim_1]
set_property xsim.simulate.runtime 0ns [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
puts "Created $out/MatrixCore.xpr (no simulation or synthesis launched)"
