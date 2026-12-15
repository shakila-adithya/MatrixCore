# Makes the Vivado project in build/training (chip, sources, constraints, top module).
# It does not build anything.
#
#   vivado -mode batch -source scripts/vivado/create_project.tcl
set root [file normalize [file join [file dirname [info script]] .. ..]]
set name training
set out [file join $root build $name]
if {[file exists [file join $out MatrixCore.xpr]]} {error "Project exists: $out. Open it or rename the build folder."}
if {[llength [get_parts -quiet xc7a100tcsg324-1]] == 0} {error "Install Artix-7 device support first."}
create_project MatrixCore $out -part xc7a100tcsg324-1
set_property target_language Verilog [current_project]
# find every .v file below a folder
proc files_below {dir pattern} {
    set files [glob -nocomplain -directory $dir $pattern]
    foreach sub [glob -nocomplain -type d -directory $dir *] {
        lappend files {*}[files_below $sub $pattern]
    }
    return $files
}
# rtl/shared is the common blocks, rtl/training is the top and the trainer
add_files -fileset sources_1 [files_below [file join $root rtl shared] *.v]
add_files -fileset sources_1 [files_below [file join $root rtl training] *.v]
add_files -fileset constrs_1 [file join $root constraints nexys_a7_100t.xdc]
add_files -fileset sim_1 [files_below [file join $root simulation] *.sv]
set_property top training_top [get_filesets sources_1]
set_property top tb_training_uart [get_filesets sim_1]
set_property xsim.simulate.runtime 0ns [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
puts "Created $out/MatrixCore.xpr (no simulation or synthesis launched)"
