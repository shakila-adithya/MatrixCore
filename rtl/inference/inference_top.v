`timescale 1ns/1ps

// Board top level: a small neural network on the FPGA, reached over USB-UART.
//
//   PC --UART--> uart_rx --> nn_packet_controller --> nn_inference_core
//   PC <--UART-- uart_tx <--/                          (matrix engine + ReLU)
//
// The PC sends 4 input values (the measurements of an iris flower) and gets back the
// hidden values, the three scores and the predicted species. See nn_packet_controller.v
// for the packet format.
//
// ENGINE picks the matrix architecture: 0 sequential, 1 parallel, 2 systolic, or 3 for all
// three in one bitstream (the PC then chooses per request and gets the cycle counts back).
// LED[0] busy, LED[1] last request succeeded, LED[2] last request failed.
module inference_top #(
    parameter CLK_HZ = 100000000,
    parameter BAUD   = 115200,
    parameter ENGINE = 3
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

    // Neural network
    wire         core_start;
    wire [31:0]  core_inputs;
    wire         core_busy;
    wire         core_done;
    wire [127:0] core_hidden_raw;
    wire [95:0]  core_scores;
    wire [1:0]   core_decision;
    wire [1:0]   core_engine;
    wire [1:0]   core_engine_used;
    wire [15:0]  core_cycles_total, core_cycles_l1, core_cycles_l2;

    nn_inference_core #(.ENGINE(ENGINE)) network (
        .clk(clk), .reset(reset),
        .start(core_start), .inputs(core_inputs), .engine_select(core_engine),
        .wr_en(1'b0), .wr_index(4'd0), .wr_data(32'd0),   // fixed weights: nothing to write
        .engine_used(core_engine_used),
        .cycles_total(core_cycles_total), .cycles_l1(core_cycles_l1), .cycles_l2(core_cycles_l2),
        .busy(core_busy), .done(core_done),
        .hidden_raw(core_hidden_raw), .scores(core_scores), .decision(core_decision)
    );

    nn_packet_controller #(.CLK_HZ(CLK_HZ)) controller (
        .clk(clk), .reset(reset),
        .rx_data(rx_data), .rx_valid(rx_valid), .rx_error(rx_error),
        .tx_busy(tx_busy), .tx_start(tx_start), .tx_data(tx_data),
        .core_start(core_start), .core_inputs(core_inputs), .core_done(core_done),
        .core_engine(core_engine), .core_engine_used(core_engine_used),
        .core_cycles_total(core_cycles_total), .core_cycles_l1(core_cycles_l1),
        .core_cycles_l2(core_cycles_l2),
        .core_hidden_raw(core_hidden_raw), .core_scores(core_scores),
        .core_decision(core_decision),
        .status(LED)
    );

endmodule
