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
//
// The board itself is a front panel too (see board_panel.v): BTNL/BTNR pick a measurement,
// BTNU/BTND change it, BTNC classifies, SW[1:0] pick the engine, SW14 shows the species number.
// The PC and the buttons can both ask; core_arbiter lets them take turns.
// LED[2:0] species, LED[3] busy, LED[4] last request failed, LED[5] last request succeeded,
// LED[7:6] engine used, LED[11:8] selected measurement. The 7-segment display shows the flower
// and the answer.
module inference_top #(
    parameter CLK_HZ = 100000000,
    parameter BAUD   = 115200,
    parameter ENGINE = 3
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

    // Neural network
    wire         core_busy;
    wire         core_done;
    wire [127:0] core_hidden_raw;
    wire [95:0]  core_scores;
    wire [1:0]   core_decision;
    wire [1:0]   core_engine_used;
    wire [15:0]  core_cycles_total, core_cycles_l1, core_cycles_l2;

    // The core is shared by the PC (controller) and the panel.
    wire         pc_req, pc_done;
    wire [31:0]  pc_inputs;
    wire [1:0]   pc_engine;
    wire         core_start;
    wire [31:0]  core_inputs;
    wire [1:0]   core_engine;

    wire         panel_run;
    wire [31:0]  panel_x;
    wire [1:0]   panel_engine;
    wire [87:0]  panel_state;
    wire         panel_done;
    wire [2:0]   ctl_status;     // {error, success, busy}

    core_arbiter arbiter (
        .clk(clk), .reset(reset),
        .a_req(pc_req), .a_inputs(pc_inputs), .a_engine(pc_engine), .a_done(pc_done),
        .b_req(panel_run), .b_inputs(panel_x), .b_engine(panel_engine), .b_done(panel_done),
        .core_busy(core_busy), .core_done(core_done),
        .core_start(core_start), .core_inputs(core_inputs), .core_engine(core_engine)
    );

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
        .core_start(pc_req), .core_inputs(pc_inputs), .core_done(pc_done),
        .core_engine(pc_engine), .core_engine_used(core_engine_used),
        .core_cycles_total(core_cycles_total), .core_cycles_l1(core_cycles_l1),
        .core_cycles_l2(core_cycles_l2),
        .core_hidden_raw(core_hidden_raw), .core_scores(core_scores),
        .core_decision(core_decision),
        .panel_state(panel_state),
        .status(ctl_status)
    );

    // The panel: buttons, switches, LEDs and the 7-segment display
    board_panel #(.CLK_HZ(CLK_HZ), .MODE(0)) panel (
        .clk(clk), .reset(reset),
        .btn_c(BTNC), .btn_u(BTNU), .btn_d(BTND), .btn_l(BTNL), .btn_r(BTNR), .sw(SW),
        .x(panel_x), .engine(panel_engine), .run_req(panel_run),
        .train_req(), .train_seed(), .train_epochs(), .use_engines(),
        .result_valid(core_done), .result_decision(core_decision),
        .result_has_cycles(1'b1), .result_cycles(core_cycles_total), .result_engine(core_engine_used),
        .train_busy(1'b0), .train_done(1'b0), .epoch(16'd0), .epochs_total(16'd0),
        .engines_loaded(1'b0),
        .busy(ctl_status[0] || core_busy), .error(ctl_status[2]), .success(ctl_status[1]),
        .state_out(panel_state),
        .seg_n(SEG), .dp_n(DP), .an_n(AN), .led(LED)
    );

endmodule
