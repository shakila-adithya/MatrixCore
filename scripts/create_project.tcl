# Run from any working directory:
#   vivado -mode batch -source scripts/create_project.tcl -tclargs <mode> <engine>
#
#   mode    inference  Mode A: the pretrained network (default)
#           training   Mode B: the network that trains itself on the chip
#   engine  all | sequential | parallel | systolic   (matrix engine of Mode A; default all)
#           all = the three engines in one bitstream, chosen per request by the PC, with the
#           clock cycles counted by the hardware. The other three build just that one engine.
#
# Example: vivado -mode batch -source scripts/create_project.tcl -tclargs inference all
set root [file normalize [file join [file dirname [info script]] ..]]
set engines [dict create sequential 0 parallel 1 systolic 2 all 3]
set tops [dict create inference inference_top training training_top]
set mode inference
set arch all
set args {}
if {[info exists argv]} {set args $argv}
foreach a $args {
    if {[dict exists $tops $a]} {set mode $a} elseif {[dict exists $engines $a]} {set arch $a} else {
        error "Unknown argument '$a'. Use inference|training and all|sequential|parallel|systolic"
    }
}
set name $mode
if {$mode eq "inference"} {set name inference_$arch}
set out [file join $root build $name]
if {[file exists [file join $out MatrixCore.xpr]]} {error "Project exists: $out. Open it or rename the build folder."}
if {[llength [get_parts -quiet xc7a100tcsg324-1]] == 0} {error "Install Artix-7 device support first."}
create_project MatrixCore $out -part xc7a100tcsg324-1
set_property target_language Verilog [current_project]
# Collect every .v file below a folder.
proc files_below {dir pattern} {
    set files [glob -nocomplain -directory $dir $pattern]
    foreach sub [glob -nocomplain -type d -directory $dir *] {
        lappend files {*}[files_below $sub $pattern]
    }
    return $files
}
# Training also uses the writable version of the inference core.
add_files -fileset sources_1 [files_below [file join $root rtl shared] *.v]
add_files -fileset sources_1 [files_below [file join $root rtl $mode] *.v]
if {$mode eq "training"} {
    add_files -fileset sources_1 [files_below [file join $root rtl inference] *.v]
}
add_files -fileset constrs_1 [list [file join $root constraints nexys_a7_100t.xdc]]
add_files -fileset sim_1 [files_below [file join $root simulation] *.sv]
set_property top [dict get $tops $mode] [get_filesets sources_1]
if {$mode eq "inference"} {
    set_property generic "ENGINE=[dict get $engines $arch]" [get_filesets sources_1]
    set_property top tb_nn_inference_core [get_filesets sim_1]
} else {
    set_property top tb_training_uart [get_filesets sim_1]
}
set_property xsim.simulate.runtime 0ns [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
puts "Created $out/MatrixCore.xpr (no simulation or synthesis launched)"
