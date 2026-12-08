`timescale 1ns/1ps

// Board top level, Mode B: the FPGA learns the iris network by itself.
//
//   PC --UART--> uart_rx --> trainer_controller --> trainer_core
//   PC <--UART-- uart_tx <--/                        (random start, training, scoring)
//
// The 150 iris flowers are built into the design (train_data_rom). The PC tells the chip to
// train (TRAIN, with a random seed and a number of epochs), watches the progress (STATUS),
// reads the learned weights back (DUMP) and asks it about a flower (CLASSIFY).
// See trainer_controller.v for the packet format.
//
// LED[0] working, LED[1] last request succeeded, LED[2] last request failed.
// Same pins as inference_top, so the same constraints file is used.
module training_top #(
    parameter CLK_HZ = 100000000,
    parameter BAUD   = 115200
) (
    input  wire       CLK100MHZ,
    input  wire       CPU_RESETN,   // active low
    input  wire       UART_TXD_IN,  // from the PC (FPGA receive pin)
    output wire       UART_RXD_OUT, // to the PC (FPGA transmit pin)
    output wire [2:0] LED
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
        .busy(core_busy), .epoch_done(), .epoch(epoch),
        .train_finished(train_finished), .train_hits(train_hits), .test_hits(test_hits),
        .classify_done(classify_done), .class_scores(class_scores), .class_decision(class_decision),
        .w1_flat(w1_flat), .b1_flat(b1_flat), .w2_flat(w2_flat), .b2_flat(b2_flat)
    );

    trainer_controller #(.CLK_HZ(CLK_HZ)) controller (
        .clk(clk), .reset(reset),
        .rx_data(rx_data), .rx_valid(rx_valid), .rx_error(rx_error),
        .tx_busy(tx_busy), .tx_start(tx_start), .tx_data(tx_data),
        .core_start_train(start_train), .core_seed(seed), .core_epochs(epochs),
        .core_start_classify(start_classify), .core_classify_x(classify_x),
        .core_busy(core_busy), .core_epoch(epoch), .core_train_finished(train_finished),
        .core_train_hits(train_hits), .core_test_hits(test_hits),
        .core_classify_done(classify_done), .core_class_scores(class_scores),
        .core_class_decision(class_decision),
        .core_network({b2_flat, w2_flat, b1_flat, w1_flat}),
        .status(LED)
    );

endmodule
