`timescale 1ns/1ps

// Board top level, Mode B: the FPGA learns the iris network by itself.
//
//   PC --UART--> uart_rx --> trainer_controller --> trainer_core
//   PC <--UART-- uart_tx <--/                        (random start, training, scoring)
//
// The 150 iris flowers are built into the design (train_data_rom). The PC tells the chip to
// train (TRAIN, with a random seed and a number of epochs), watches the progress (STATUS),
// reads the learned weights back (DUMP) and asks it about a flower (CLASSIFY). It can also load
// the 8-bit version of the learned network (LOADW) and run it on the matrix engines (INFER).
// See trainer_controller.v for the packet format.
//
// The board is a front panel too (see board_panel.v): BTNL/BTNR pick a measurement, BTNU/BTND
// change it, BTNC classifies (SW15 up: trains), every flip of SW0 picks the next matrix engine.
// After training, Play runs on the matrix engines once the PC has loaded the 8-bit weights.
// The PC and the buttons share the chip through trainer_arbiter and core_arbiter.
// LED[2:0] show the species (0, 1, 2); the 7-segment display shows the flower and the answer.
// Same pins as inference_top, so the same constraints file is used.
module training_top #(
    parameter CLK_HZ = 100000000,
    parameter BAUD   = 115200
) (
    input  wire       CLK100MHZ,
    input  wire       CPU_RESETN,   // active low
    input  wire       UART_TXD_IN,  // from the PC (FPGA receive pin)
    output wire       UART_RXD_OUT, // to the PC (FPGA transmit pin)
    input  wire       BTNC, BTNU, BTND, BTNL, BTNR,
    input  wire [15:0] SW,
    output wire [15:0] LED,
    output wire [6:0] SEG,          // 7-segment display, active low: {g,f,e,d,c,b,a}
    output wire       DP,
    output wire [7:0] AN
);

    wire clk = CLK100MHZ;

    // Reset: asserted immediately, released in step with the clock.
    (* ASYNC_REG = "TRUE" *) reg [1:0] reset_pipe = 2'b11;
    always @(posedge clk or negedge CPU_RESETN) begin
        if (!CPU_RESETN)
            reset_pipe <= 2'b11;
        else
            reset_pipe <= {reset_pipe[0], 1'b0};
    end
    wire reset = reset_pipe[1];

    // UART
    wire [7:0] rx_data;
    wire       rx_valid;
    wire       rx_error;
    wire       tx_busy;
    wire       tx_start;
    wire [7:0] tx_data;

    uart_rx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) receiver (
        .clk(clk), .reset(reset), .rx(UART_TXD_IN),
        .data(rx_data), .valid(rx_valid), .frame_error(rx_error)
    );

    uart_tx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) transmitter (
        .clk(clk), .reset(reset), .start(tx_start), .data(tx_data),
        .tx(UART_RXD_OUT), .busy(tx_busy)
    );

    // Trainer
    wire         start_train;
    wire [15:0]  seed;
    wire [15:0]  epochs;
    wire         start_classify;
    wire [31:0]  classify_x;
    wire         pc_train, pc_classify, pc_classify_done, train_started;
    wire [15:0]  pc_seed, pc_epochs;
    wire [31:0]  pc_x;
    wire         panel_train, panel_classify, panel_classify_done;
    wire [15:0]  panel_seed, panel_epochs;
    wire [31:0]  panel_x;
    wire [1:0]   panel_engine;
    wire         panel_use_engines, panel_run;
    wire [127:0] panel_state;
    wire [15:0]  epochs_total;
    wire         training_active;
    wire [2:0]   ctl_status;     // {error, success, busy}
    wire         nn_loaded;
    wire         core_busy;
    wire [15:0]  epoch;
    wire         train_finished;
    wire [7:0]   train_hits;
    wire [7:0]   test_hits;
    wire         classify_done;
    wire [95:0]  class_scores;
    wire [1:0]   class_decision;
    wire [255:0] w1_flat;
    wire [127:0] b1_flat;
    wire [191:0] w2_flat;
    wire [95:0]  b2_flat;

    trainer_core learner (
        .clk(clk), .reset(reset),
        .start_train(start_train), .seed(seed), .epochs(epochs),
        .start_classify(start_classify), .classify_x(classify_x),
        .busy(core_busy), .epoch_done(), .epoch(epoch), .epochs_total(epochs_total), .training_active(training_active),
        .train_finished(train_finished), .train_hits(train_hits), .test_hits(test_hits),
        .classify_done(classify_done), .class_scores(class_scores), .class_decision(class_decision),
        .w1_flat(w1_flat), .b1_flat(b1_flat), .w2_flat(w2_flat), .b2_flat(b2_flat)
    );

    // The 8-bit version of the learned network, run on the matrix engines (as in Mode A).
    // Its weights are written by the PC after training (LOADW), so nothing is reloaded.
    wire         nn_wr_en, nn_req, nn_done_raw, nn_done, nn_start, nn_panel_done;
    wire         nn_busy;
    wire [3:0]   nn_wr_index;
    wire [31:0]  nn_wr_data, nn_inputs;
    wire [1:0]   nn_engine, nn_engine_used, nn_decision;
    wire [15:0]  nn_cycles_total, nn_cycles_l1, nn_cycles_l2;
    wire [127:0] nn_hidden_raw;
    wire [95:0]  nn_scores;

    wire [31:0]  nn_core_inputs;
    wire [1:0]   nn_core_engine;
    core_arbiter nn_arbiter (
        .clk(clk), .reset(reset),
        .a_req(nn_req), .a_inputs(nn_inputs), .a_engine(nn_engine), .a_done(nn_done),
        .b_req(panel_run && panel_use_engines), .b_inputs(panel_x), .b_engine(panel_engine), .b_done(nn_panel_done),
        .core_busy(nn_busy), .core_done(nn_done_raw),
        .core_start(nn_start), .core_inputs(nn_core_inputs), .core_engine(nn_core_engine)
    );

    nn_inference_core #(.ENGINE(3)) matrix_network (
        .clk(clk), .reset(reset),
        .start(nn_start), .inputs(nn_core_inputs), .engine_select(nn_core_engine),
        .wr_en(nn_wr_en), .wr_index(nn_wr_index), .wr_data(nn_wr_data),
        .engine_used(nn_engine_used),
        .cycles_total(nn_cycles_total), .cycles_l1(nn_cycles_l1), .cycles_l2(nn_cycles_l2),
        .busy(nn_busy), .done(nn_done_raw),
        .hidden_raw(nn_hidden_raw), .scores(nn_scores), .decision(nn_decision)
    );

    trainer_controller #(.CLK_HZ(CLK_HZ)) controller (
        .clk(clk), .reset(reset),
        .rx_data(rx_data), .rx_valid(rx_valid), .rx_error(rx_error),
        .tx_busy(tx_busy), .tx_start(tx_start), .tx_data(tx_data),
        .core_start_train(pc_train), .core_seed(pc_seed), .core_epochs(pc_epochs),
        .core_start_classify(pc_classify), .core_classify_x(pc_x),
        .core_busy(core_busy), .core_epoch(epoch), .core_train_finished(train_finished),
        .core_train_hits(train_hits), .core_test_hits(test_hits),
        .core_classify_done(pc_classify_done), .core_class_scores(class_scores),
        .core_class_decision(class_decision),
        .core_network({b2_flat, w2_flat, b1_flat, w1_flat}),
        .nn_wr_en(nn_wr_en), .nn_wr_index(nn_wr_index), .nn_wr_data(nn_wr_data),
        .nn_start(nn_req), .nn_engine(nn_engine), .nn_inputs(nn_inputs),
        .nn_done(nn_done), .nn_hidden_raw(nn_hidden_raw), .nn_scores(nn_scores),
        .nn_decision(nn_decision), .nn_engine_used(nn_engine_used),
        .nn_cycles_total(nn_cycles_total), .nn_cycles_l1(nn_cycles_l1), .nn_cycles_l2(nn_cycles_l2),
        .core_train_started(train_started), .panel_state(panel_state), .nn_loaded(nn_loaded),
        .status(ctl_status)
    );

    trainer_arbiter trainer_share (
        .clk(clk), .reset(reset),
        .a_train(pc_train), .a_seed(pc_seed), .a_epochs(pc_epochs),
        .a_classify(pc_classify), .a_x(pc_x), .a_classify_done(pc_classify_done),
        .b_train(panel_train), .b_seed(panel_seed), .b_epochs(panel_epochs),
        .b_classify(panel_run && !panel_use_engines), .b_x(panel_x), .b_classify_done(panel_classify_done),
        .core_busy(core_busy), .core_classify_done(classify_done),
        .core_start_train(start_train), .core_seed(seed), .core_epochs(epochs),
        .core_start_classify(start_classify), .core_x(classify_x),
        .train_started(train_started)
    );

    // The panel: buttons, switches, LEDs and the 7-segment display
    // The panel only takes the answers to its own requests (the arbiters route each answer to the
    // source that asked). A run the PC asked for must not change the display, the answer count or
    // what the page sees as "Play pressed on the board".
    wire        shown_valid = panel_classify_done | nn_panel_done;
    wire [1:0]  shown_decision = nn_panel_done ? nn_decision : class_decision;
    board_panel #(.CLK_HZ(CLK_HZ), .MODE(1)) panel (
        .clk(clk), .reset(reset),
        .btn_c(BTNC), .btn_u(BTNU), .btn_d(BTND), .btn_l(BTNL), .btn_r(BTNR), .sw(SW),
        .x(panel_x), .engine(panel_engine), .run_req(panel_run),
        .train_req(panel_train), .train_seed(panel_seed), .train_epochs(panel_epochs),
        .use_engines(panel_use_engines),
        .result_valid(shown_valid), .result_decision(shown_decision),
        .result_has_cycles(nn_panel_done), .result_cycles(nn_cycles_total), .result_engine(nn_engine_used),
        .train_busy(training_active), .train_done(train_finished), .engines_loaded(nn_loaded),
        .state_out(panel_state),
        .seg_n(SEG), .dp_n(DP), .an_n(AN), .led(LED)
    );

endmodule
