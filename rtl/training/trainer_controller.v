`timescale 1ns/1ps

// Talks to the PC over the serial cable and tells the trainer what to do.
// Request from the PC:  A5 7C | command | 4 argument bytes | checksum (XOR of command and arguments)
// Reply to the PC:      7C A5 | command | data bytes | checksum
module trainer_controller #(parameter CLK_HZ = 100000000) (
    input  wire clk, reset,
    input  wire [7:0] rx_data, input wire rx_valid, rx_error,                // bytes coming from the PC
    input  wire tx_busy, output reg tx_start, output reg [7:0] tx_data,      // bytes going to the PC
    output reg  core_start_train, output wire [15:0] core_seed, core_epochs,  // trainer control
    output reg  core_start_classify, output wire [31:0] core_classify_x,
    input  wire core_busy, core_train_finished, core_train_started, core_classify_done,
    input  wire [15:0] core_epoch, input wire [7:0] core_train_hits, core_test_hits,
    input  wire [95:0] core_class_scores, input wire [1:0] core_class_decision, input wire [671:0] core_network,
    // matrix engine and panel connections: not used in this simple version
    input  wire [127:0] panel_state, nn_hidden_raw, input wire [95:0] nn_scores, input wire nn_done,
    input  wire [1:0] nn_decision, nn_engine_used, input wire [15:0] nn_cycles_total, nn_cycles_l1, nn_cycles_l2,
    output wire nn_loaded, nn_wr_en, nn_start, output wire [3:0] nn_wr_index, output wire [1:0] nn_engine,
    output wire [31:0] nn_wr_data, nn_inputs, output wire [2:0] status
);

    localparam CMD_TRAIN = 8'h01, CMD_STATUS = 8'h02, CMD_CLASSIFY = 8'h03, CMD_DUMP = 8'h04;
    localparam WAIT_HEADER = 2'd0, GET_BODY = 2'd1, RUN = 2'd2, SEND = 2'd3;

    reg [1:0]   state;
    reg [7:0]   last_byte;   // the previous byte, to spot the start bytes A5 7C
    reg [2:0]   count;       // how many request bytes have arrived
    reg [39:0]  body;        // the command (lowest byte) and the 4 argument bytes
    reg [7:0]   check;       // checksum: XOR of the bytes
    reg [695:0] reply;       // the reply bytes, sent lowest byte first
    reg [6:0]   left;        // how many reply bytes are still to send
    reg         trained;     // training has finished

    wire [7:0]  command   = body[7:0];
    wire [31:0] arguments = body[39:8];
    assign core_seed = arguments[15:0];  assign core_epochs = arguments[31:16];  assign core_classify_x = arguments;
    assign status = {2'b00, core_busy};
    assign {nn_loaded, nn_wr_en, nn_start, nn_wr_index, nn_engine, nn_wr_data, nn_inputs} = 0;

    always @(posedge clk) begin
        tx_start <= 1'b0;  core_start_train <= 1'b0;  core_start_classify <= 1'b0;   // one-clock pulses
        if (core_train_finished) trained <= 1'b1;
        if (core_train_started)  trained <= 1'b0;

        if (reset) begin
            state <= WAIT_HEADER;  last_byte <= 8'd0;  trained <= 1'b0;
        end else case (state)
            // wait for the two start bytes A5 then 7C
            WAIT_HEADER: if (rx_valid) begin
                last_byte <= rx_data;
                if (last_byte == 8'hA5 && rx_data == 8'h7C) begin
                    count <= 3'd0;  check <= 8'd0;  last_byte <= 8'd0;  state <= GET_BODY;
                end
            end

            // 5 bytes go into the body (and the checksum), the 6th byte must equal the checksum
            GET_BODY: if (rx_valid) begin
                if (count < 3'd5) begin
                    body <= {rx_data, body[39:8]};  check <= check ^ rx_data;  count <= count + 3'd1;
                end else if (rx_data == check) begin
                    if (command == CMD_CLASSIFY) core_start_classify <= 1'b1;
                    state <= RUN;
                end else
                    state <= WAIT_HEADER;
            end

            // run the command and build the reply (7C A5 sit in the lowest bytes so they go first).
            // check starts at 7C^A5 so the two start bytes cancel out of the checksum.
            RUN: begin
                check <= 8'h7C ^ 8'hA5;  state <= SEND;
                case (command)
                    CMD_TRAIN: begin core_start_train <= 1'b1;  reply <= {8'h00, command, 16'hA57C};  left <= 7'd4; end
                    CMD_STATUS: begin
                        reply <= {core_test_hits, core_train_hits, core_epoch, 6'd0, trained, core_busy, command, 16'hA57C};
                        left  <= 7'd8;
                    end
                    CMD_CLASSIFY: if (core_classify_done) begin
                        reply <= {6'd0, core_class_decision, core_class_scores, command, 16'hA57C};  left <= 7'd16;
                    end else state <= RUN;                // keep waiting for the trainer's answer
                    CMD_DUMP: begin reply <= {core_network, command, 16'hA57C};  left <= 7'd87; end
                    default: state <= WAIT_HEADER;        // unknown command: no reply
                endcase
            end

            // send one byte each time the sender is free, then the checksum last
            SEND: if (!tx_busy && !tx_start) begin
                tx_start <= 1'b1;
                if (left != 7'd0) begin
                    tx_data <= reply[7:0];  check <= check ^ reply[7:0];  reply <= reply >> 8;  left <= left - 7'd1;
                end else begin
                    tx_data <= check;  state <= WAIT_HEADER;
                end
            end
        endcase
    end

endmodule
