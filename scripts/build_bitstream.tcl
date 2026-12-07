# Source only AFTER behavioral tests pass and exact board is verified.
# Run from an open MatrixCore project; review timing and DRC before programming.
launch_runs synth_1 -jobs 2
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {error "Synthesis incomplete"}
open_run synth_1
set out [file join [get_property DIRECTORY [current_project]] reports]
file mkdir $out
report_utilization -file [file join $out synth_utilization.rpt]
close_design
launch_runs impl_1 -to_step route_design -jobs 2
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {error "Implementation incomplete"}
open_run impl_1
report_utilization -file [file join $out impl_utilization.rpt]
report_timing_summary -file [file join $out timing_summary.rpt]
report_drc -file [file join $out drc.rpt]
report_cdc -file [file join $out cdc.rpt]
puts "Review reports, including WNS/TNS, unconstrained paths, DRC and CDC."
puts "Bitstream generation deliberately left manual after review."
