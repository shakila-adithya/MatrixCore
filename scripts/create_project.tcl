# Run from any working directory:
#   vivado -mode batch -source scripts/create_project.tcl -tclargs <mode> <engine>
#
#   mode    inference  Mode A: the pretrained network (default)
#           inference_dual  Mode A with board and legacy PC controls (all engines)
#           training   Mode B: the network that trains itself on the chip
#   engine  all | sequential | parallel | systolic   (matrix engine of Mode A; default all)
#           all = the three engines in one bitstream, chosen per request by the PC, with the
#           clock cycles counted by the hardware. The other three build just that one engine.
#
# Example: vivado -mode batch -source scripts/create_project.tcl -tclargs inference all
set root [file normalize [file join [file dirname [info script]] ..]]
set engines [dict create sequential 0 parallel 1 systolic 2 all 3]
set tops [dict create inference inference_top inference_dual inference_dual_top training training_top]
set mode inference
set arch all
set args {}
if {[info exists argv]} {set args $argv}
foreach a $args {
    if {[dict exists $tops $a]} {set mode $a} elseif {[dict exists $engines $a]} {set arch $a} else {
        error "Unknown argument '$a'. Use inference|inference_dual|training and all|sequential|parallel|systolic"
    }
}
set name $mode
if {$mode eq "inference"} {set name inference_$arch}
if {$mode eq "inference_dual" && $arch ne "all"} {error "inference_dual requires all three engines"}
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
# rtl/shared is used by both modes; the chosen mode adds its own folder.
add_files -fileset sources_1 [files_below [file join $root rtl shared] *.v]
add_files -fileset sources_1 [files_below [file join $root rtl $mode] *.v]
set_property top [dict get $tops $mode] [get_filesets sources_1]
set sim_files [files_below [file join $root simulation] *.sv]
if {$mode eq "inference_dual"} {
    add_files -fileset sources_1 [files_below [file join $root rtl inference] *.v]
    add_files -fileset constrs_1 [file join $root constraints nexys_a7_100t_dual.xdc]
    set_property include_dirs [list $root] [get_filesets sim_1]
} else {
    if {$mode eq "training"} {
        foreach source {nn_inference_core.v bias_shift.v relu_clamp.v nn_weights_rom.v} {
            add_files -fileset sources_1 [file join $root rtl inference $source]
        }
    }
    add_files -fileset constrs_1 [file join $root constraints nexys_a7_100t.xdc]
    set sim_files [lsearch -all -inline -not -glob $sim_files */simulation/inference_dual/*]
}
add_files -fileset sim_1 $sim_files
if {$mode eq "inference"} {
    set_property generic "ENGINE=[dict get $engines $arch]" [get_filesets sources_1]
    set_property top tb_nn_inference_core [get_filesets sim_1]
} elseif {$mode eq "inference_dual"} {
    set_property generic "ENGINE=3" [get_filesets sources_1]
    set_property top tb_inference_dual_top [get_filesets sim_1]
} else {
    set_property top tb_training_uart [get_filesets sim_1]
}
set_property xsim.simulate.runtime 0ns [get_filesets sim_1]
update_compile_order -fileset sources_1
update_compile_order -fileset sim_1
puts "Created $out/MatrixCore.xpr (no simulation or synthesis launched)"
