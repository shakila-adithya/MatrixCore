# Source in the Vivado Tcl Console after opening MatrixCore.xpr.
# Each test has assertions and a timeout. Review transcript for explicit PASS.
foreach tb {tb_mac_pe tb_matrix_engines tb_relu_clamp tb_bias_shift tb_nn_inference_core tb_inference_uart tb_board_panel tb_new_sample_demo tb_trainer_core tb_training_uart} {
    set_property top $tb [get_filesets sim_1]
    update_compile_order -fileset sim_1
    launch_simulation -simset sim_1 -mode behavioral
    run all
    close_sim
}
