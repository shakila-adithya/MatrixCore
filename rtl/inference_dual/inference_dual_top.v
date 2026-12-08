`timescale 1ns/1ps

module inference_dual_top #(
    parameter integer CLK_HZ = 100000000,
    parameter integer BAUD = 115200,
    parameter integer SWITCH_CYCLES = CLK_HZ / 200,
    parameter integer BUTTON_CYCLES = CLK_HZ / 100,
    parameter integer DIGIT_ON_CYCLES = CLK_HZ / 2000,
    parameter integer ENGINE = 3
) (
    input wire CLK100MHZ,
    input wire CPU_RESETN,
    input wire UART_TXD_IN,
    output wire UART_RXD_OUT,
    input wire [15:0] SW,
    input wire BTNU, BTND, BTNL, BTNC, BTNR,
    output wire [15:0] LED,
    output wire [7:0] AN,
    output wire CA, CB, CC, CD, CE, CF, CG, DP
);
    wire clk = CLK100MHZ;
    (* ASYNC_REG = "TRUE" *) reg [1:0] reset_pipe = 2'b11;
    always @(posedge clk or negedge CPU_RESETN) begin
        if (!CPU_RESETN)
            reset_pipe <= 2'b11;
        else
            reset_pipe <= {reset_pipe[0], 1'b0};
    end
    wire reset = reset_pipe[1];

    wire [11:0] switches;
    wire switches_ready, switches_settled;
    wire [4:0] press;
    board_controls #(.SWITCH_CYCLES(SWITCH_CYCLES), .BUTTON_CYCLES(BUTTON_CYCLES)) controls (
        .clk(clk), .reset(reset), .switch_pins({SW[15], SW[10:0]}),
        .button_pins({BTNR, BTNC, BTNL, BTND, BTNU}), .switches(switches),
        .switches_ready(switches_ready), .switches_settled(switches_settled), .press(press)
    );

    wire example_valid;
    wire [31:0] example_inputs;
    iris_examples_rom examples (
        .index(switches[7:0]), .inputs(example_inputs), .valid(example_valid)
    );

    wire board_active, board_requested, handoff_pending, busy;
    wire result_present, result_current;
    wire [1:0] selected_engine;
    wire [7:0] error_code;
    wire [31:0] state_revision, config_revision, result_id, result_inputs;
    wire [31:0] accepted_inputs;
    wire [95:0] result_scores;
    wire [1:0] result_decision;
    wire [2:0] page;
    wire low_page, preview, has_low_page;
    inference_display #(.DIGIT_ON_CYCLES(DIGIT_ON_CYCLES)) display (
        .clk(clk), .reset(reset), .page(page), .low_page(low_page), .preview(preview),
        .example_mode(switches[10]), .preview_value(switches[7:0]),
        .accepted_inputs(accepted_inputs), .result_visible(result_current && !busy),
        .scores(result_scores), .decision(result_decision), .has_low_page(has_low_page),
        .anodes(AN), .cathodes({DP, CA, CB, CC, CD, CE, CF, CG})
    );

    wire pc_request, pc_result_done;
    wire update_request;
    wire [71:0] update_payload;
    wire [7:0] update_status;
    wire [31:0] pc_inputs;
    wire [1:0] pc_engine, result_engine;
    wire [127:0] result_hidden;
    wire [15:0] result_cycles_total, result_cycles_l1, result_cycles_l2;

    wire rx_valid, rx_error, tx_busy, tx_start;
    wire [7:0] rx_data, tx_data;
    wire [7:0] uart_error;
    wire uart_idle;
    wire [7:0] snapshot_flags = {2'b0, board_requested, result_current,
                                 result_present, busy, handoff_pending, board_active};
    wire [287:0] legacy_payload = {result_cycles_l2, result_cycles_l1, result_cycles_total,
                                   6'b0, result_engine, 6'b0, result_decision,
                                   result_scores, result_hidden};
    // LSB-first offsets 1–59. The transport inserts status at offset zero.
    wire [471:0] snapshot_fields = {result_cycles_l2, result_cycles_l1, result_cycles_total,
        6'b0, result_decision, result_scores, result_hidden, 6'b0, result_engine, result_inputs,
        6'b0, selected_engine, accepted_inputs, result_id, config_revision, state_revision,
        error_code, snapshot_flags};

    uart_rx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) receiver (
        .clk(clk), .reset(reset), .rx(UART_TXD_IN), .data(rx_data),
        .valid(rx_valid), .frame_error(rx_error)
    );
    uart_tx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) transmitter (
        .clk(clk), .reset(reset), .start(tx_start), .data(tx_data),
        .tx(UART_RXD_OUT), .busy(tx_busy)
    );
    inference_dual_uart #(.CLK_HZ(CLK_HZ)) transport (
        .clk(clk), .reset(reset), .admit_frame(!handoff_pending),
        .allow_legacy(switches_ready && !board_active),
        .rx_data(rx_data), .rx_valid(rx_valid), .rx_error(rx_error),
        .tx_busy(tx_busy), .tx_start(tx_start), .tx_data(tx_data),
        .idle(uart_idle), .error_code(uart_error),
        .pc_request(pc_request), .pc_inputs(pc_inputs), .pc_engine(pc_engine),
        .pc_result_done(pc_result_done), .legacy_payload(legacy_payload),
        .update_request(update_request), .update_payload(update_payload), .update_status(update_status),
        .snapshot_fields(snapshot_fields)
    );

    wire core_start, core_done;
    wire [31:0] run_inputs;
    wire [1:0] run_engine, core_decision, core_engine_used;
    wire [127:0] core_hidden;
    wire [95:0] core_scores;
    wire [15:0] core_cycles_total, core_cycles_l1, core_cycles_l2;
    nn_inference_core #(.ENGINE(ENGINE)) network (
        .clk(clk), .reset(reset), .start(core_start), .inputs(run_inputs),
        .engine_select(run_engine), .engine_used(core_engine_used), .busy(), .done(core_done),
        .hidden_raw(core_hidden), .scores(core_scores), .decision(core_decision),
        .cycles_total(core_cycles_total), .cycles_l1(core_cycles_l1), .cycles_l2(core_cycles_l2)
    );

    inference_control state (
        .clk(clk), .reset(reset), .switches(switches), .switches_ready(switches_ready),
        .switches_settled(switches_settled), .press(press),
        .example_valid(example_valid), .example_inputs(example_inputs),
        .uart_idle(uart_idle), .uart_error(uart_error), .pc_request(pc_request),
        .pc_inputs(pc_inputs), .pc_engine(pc_engine), .pc_accept(), .pc_result_done(pc_result_done),
        .update_request(update_request), .update_revision(update_payload[31:0]),
        .update_engine(update_payload[39:32]), .update_inputs(update_payload[71:40]),
        .update_status(update_status),
        .core_start(core_start), .run_inputs(run_inputs), .run_engine(run_engine), .core_done(core_done),
        .core_hidden(core_hidden), .core_scores(core_scores), .core_decision(core_decision),
        .core_engine_used(core_engine_used), .core_cycles_total(core_cycles_total),
        .core_cycles_l1(core_cycles_l1), .core_cycles_l2(core_cycles_l2),
        .accepted_inputs(accepted_inputs), .selected_engine(selected_engine), .board_active(board_active),
        .board_requested(board_requested), .handoff_pending(handoff_pending), .busy(busy),
        .result_present(result_present), .result_current(result_current), .error_code(error_code),
        .state_revision(state_revision), .config_revision(config_revision), .result_id(result_id),
        .result_inputs(result_inputs), .result_hidden(result_hidden), .result_scores(result_scores),
        .result_decision(result_decision), .result_engine(result_engine),
        .result_cycles_total(result_cycles_total), .result_cycles_l1(result_cycles_l1),
        .result_cycles_l2(result_cycles_l2), .display_has_low_page(has_low_page),
        .feature(), .page(page), .low_page(low_page), .preview(preview), .leds(LED)
    );
endmodule
