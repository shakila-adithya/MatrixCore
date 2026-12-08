# Program the Nexys A7 over USB (JTAG) with a bitstream.
#
#   vivado -mode batch -source scripts/program_board.tcl -tclargs build/inference_systolic/inference_top.bit
#
# Then press the board's CPU RESET button once.
if {![info exists argv] || [llength $argv] < 1} {error "Give the .bit file"}
set bit [file normalize [lindex $argv 0]]
if {![file exists $bit]} {error "No such file: $bit"}
open_hw_manager
connect_hw_server
open_hw_target
set device [lindex [get_hw_devices xc7a100t*] 0]
if {$device eq ""} {error "No xc7a100t found. Is the board switched on and connected?"}
current_hw_device $device
set_property PROGRAM.FILE $bit $device
program_hw_devices $device
puts "Programmed $device with $bit. Press CPU RESET, then run the host script."
close_hw_target
disconnect_hw_server
close_hw_manager
