# Builds the project from create_project.tcl: synthesis, implementation, bitstream.
# Prints the worst negative slack (WNS); it must be 0 or positive for timing to be met.
# The bitstream is copied to build/training/training_top.bit.
#
#   vivado -mode batch -source scripts/vivado/build_bitstream.tcl
set root [file normalize [file join [file dirname [info script]] .. ..]]
set name training
set dir [file join $root build $name]
if {![file exists [file join $dir MatrixCore.xpr]]} {error "No project in $dir. Run create_project.tcl first."}
open_project [file join $dir MatrixCore.xpr]

# synthesis
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {error "Synthesis failed. See $dir/MatrixCore.runs/synth_1/runme.log"}

# implementation and bitstream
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

# timing result
set wns [get_property STATS.WNS [get_runs impl_1]]
puts "Worst negative slack: $wns ns (must be 0 or positive)"
if {$wns < 0} {puts "WARNING: timing is NOT met. Do not trust the board result. See $out/timing_summary.rpt"}
puts "Bitstream: [file join $dir $top.bit]"
puts "Reports:   $out"
