# Runs every testbench one after another in the Vivado GUI (open the project, then source this in the Tcl console).
# Each testbench prints PASS when it succeeds.
foreach tb {tb_mac_pe tb_matrix_engines tb_relu_clamp tb_bias_shift tb_nn_inference_core tb_board_panel tb_trainer_core tb_training_uart} {
    set_property top $tb [get_filesets sim_1]
    update_compile_order -fileset sim_1
    launch_simulation -simset sim_1 -mode behavioral
    run all
    close_sim
}
