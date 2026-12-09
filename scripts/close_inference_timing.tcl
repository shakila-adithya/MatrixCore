# Run after build_bitstream.tcl if the routed design misses timing.
# With no argument, optimize inference_all. Use -tclargs training for Mode 2.
set root [file normalize [file join [file dirname [info script]] ..]]
set project inference_all
if {[info exists argv] && [llength $argv] > 0} {set project [lindex $argv 0]}
set tops [dict create inference_all inference_top training training_top]
if {![dict exists $tops $project]} {error "Expected inference_all or training"}
set top [dict get $tops $project]
set dir [file join $root build $project]
set routed [file join $dir MatrixCore.runs impl_1 ${top}_routed.dcp]
set out [file join $dir timing_retry]
file mkdir $out

open_checkpoint $routed
phys_opt_design -directive AggressiveExplore
report_timing_summary -file [file join $out timing_summary.rpt]
set setup [get_property SLACK [get_timing_paths -delay_type max -max_paths 1]]
set hold [get_property SLACK [get_timing_paths -delay_type min -max_paths 1]]
puts "Timing after optimization: setup $setup ns, hold $hold ns"
if {$setup < 0 || $hold < 0} {
    error "Timing optimization did not meet constraints. See $out/timing_summary.rpt"
}

set bit [file join $out ${top}.bit]
write_bitstream -force $bit
puts "Bitstream: $bit"
