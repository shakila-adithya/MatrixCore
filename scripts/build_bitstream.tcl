# Build the bitstream for a project made by create_project.tcl.
#
#   vivado -mode batch -source scripts/build_bitstream.tcl -tclargs <project folder name>
#   e.g.   vivado -mode batch -source scripts/build_bitstream.tcl -tclargs inference_all
#
# Folder names: inference_all, inference_sequential, inference_parallel, inference_systolic, training.
# Runs synthesis, implementation and bitstream generation, writes reports next to the
# project and copies the finished file to build/<folder name>/<top>.bit.
set root [file normalize [file join [file dirname [info script]] ..]]
if {![info exists argv] || [llength $argv] < 1} {error "Give the project folder name, e.g. inference_all"}
set name [lindex $argv 0]
set dir [file join $root build $name]
if {![file exists [file join $dir MatrixCore.xpr]]} {error "No project in $dir. Run create_project.tcl first."}
open_project [file join $dir MatrixCore.xpr]

launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {error "Synthesis failed. See $dir/MatrixCore.runs/synth_1/runme.log"}

launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {error "Implementation failed. See $dir/MatrixCore.runs/impl_1/runme.log"}

open_run impl_1
set out [file join $dir reports]
file mkdir $out
report_utilization -file [file join $out impl_utilization.rpt]
report_timing_summary -file [file join $out timing_summary.rpt]
report_drc -file [file join $out drc.rpt]

set top [get_property TOP [current_fileset]]
set bit [file join $dir MatrixCore.runs impl_1 $top.bit]
if {![file exists $bit]} {error "Bitstream not found: $bit"}
file copy -force $bit [file join $dir $top.bit]

set wns [get_property STATS.WNS [get_runs impl_1]]
puts "Worst negative slack: $wns ns (must be 0 or positive)"
if {$wns < 0} {puts "WARNING: timing is NOT met. Do not trust the board result. See $out/timing_summary.rpt"}
puts "Bitstream: [file join $dir $top.bit]"
puts "Reports:   $out"
