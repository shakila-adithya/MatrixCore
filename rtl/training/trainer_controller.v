`timescale 1ns/1ps

// Speaks the UART protocol with the PC and drives the trainer and the network core.
//
// Request:  A5 7C | cmd | 4 argument bytes | xor        (9 bytes)
// Response: 7C A5 | cmd | payload | xor
//
//   01 TRAIN     seed (2 bytes), epochs (2 bytes): start training
//   02 STATUS    working flag, epoch, train hits, test hits
//   03 CLASSIFY  4 int8 measurements: answer from the trained chip
//   04 DUMP      the learned weights (84 bytes)
//   05 PANEL     what the board's buttons did
//   10..1E LOADW  one 32-bit word of the 8-bit network for the matrix engines
//   20..22 INFER  4 int8 measurements: run on engine 0, 1 or 2, answer with cycle counts
//   FF NACK      the command was refused (busy, not trained, not loaded)
//
// A wrong checksum, unknown command, framing error or a long pause lights the error flag.
module trainer_controller #(
    parameter CLK_HZ = 100000000
) (
    input  wire         clk,
    input  wire         reset,

    input  wire [7:0]   rx_data,
    input  wire         rx_valid,
    input  wire         rx_error,

    input  wire         tx_busy,
    output reg          tx_start,
    output reg  [7:0]   tx_data,

    output reg          core_start_train,
    output wire [15:0]  core_seed,
    output wire [15:0]  core_epochs,
    output reg          core_start_classify,
    output wire [31:0]  core_classify_x,
    input  wire         core_busy,
    input  wire [15:0]  core_epoch,
    input  wire         core_train_finished,
    input  wire [7:0]   core_train_hits,
    input  wire [7:0]   core_test_hits,
    input  wire         core_classify_done,
    input  wire [95:0]  core_class_scores,
    input  wire [1:0]   core_class_decision,
    input  wire [671:0] core_network,
    input  wire         core_train_started,
    input  wire [127:0] panel_state,
    output wire         nn_loaded,

    output reg          nn_wr_en,
    output reg  [3:0]   nn_wr_index,
    output wire [31:0]  nn_wr_data,
    output reg          nn_start,
    output reg  [1:0]   nn_engine,
    output wire [31:0]  nn_inputs,
    input  wire         nn_done,
    input  wire [127:0] nn_hidden_raw,
    input  wire [95:0]  nn_scores,
    input  wire [1:0]   nn_decision,
    input  wire [1:0]   nn_engine_used,
    input  wire [15:0]  nn_cycles_total,
    input  wire [15:0]  nn_cycles_l1,
    input  wire [15:0]  nn_cycles_l2,

    output wire [2:0]   status
);

    // packet headers and command codes
    localparam [7:0] REQUEST_HEADER_0  = 8'hA5;
    localparam [7:0] REQUEST_HEADER_1  = 8'h7C;
    localparam [7:0] RESPONSE_HEADER_0 = 8'h7C;
    localparam [7:0] RESPONSE_HEADER_1 = 8'hA5;

    localparam [7:0] CMD_TRAIN    = 8'h01;
    localparam [7:0] CMD_STATUS   = 8'h02;
    localparam [7:0] CMD_CLASSIFY = 8'h03;
    localparam [7:0] CMD_DUMP     = 8'h04;
    localparam [7:0] CMD_PANEL    = 8'h05;
    localparam [7:0] CMD_NACK     = 8'hFF;

    localparam [7:0] REASON_BUSY        = 8'h01;
    localparam [7:0] REASON_NOT_TRAINED = 8'h02;
    localparam [7:0] REASON_NOT_LOADED  = 8'h03;
    localparam [7:0] CMD_LOAD_FIRST = 8'h10;
    localparam [7:0] CMD_LOAD_LAST  = 8'h1E;
    localparam [7:0] CMD_INFER_0    = 8'h20;
    localparam [7:0] CMD_INFER_2    = 8'h22;
    localparam [14:0] ALL_WORDS = 15'h7FFF;

    localparam REQUEST_BODY_BYTES = 5;
    localparam TIMEOUT_CYCLES = CLK_HZ / 10;

    // states: receive the request, run it, send the answer
    localparam [3:0] WAIT_HEADER_0 = 4'd0;
    localparam [3:0] WAIT_HEADER_1 = 4'd1;
    localparam [3:0] LOAD_BODY     = 4'd2;
    localparam [3:0] CHECK_SUM     = 4'd3;
    localparam [3:0] EXECUTE       = 4'd4;
    localparam [3:0] WAIT_CLASSIFY = 4'd5;
    localparam [3:0] SEND_BYTE     = 4'd6;
    localparam [3:0] TX_ACCEPT     = 4'd7;
    localparam [3:0] TX_FINISH     = 4'd8;
    localparam [3:0] WAIT_INFER    = 4'd9;

    reg [3:0]   state;
    reg [2:0]   load_index;
    reg [6:0]   send_index;
    reg [6:0]   payload_length;
    reg [7:0]   command;
    reg [31:0]  arguments;
    reg [7:0]   request_xor;
    reg [7:0]   response_command;
    reg [7:0]   response_xor;
    reg [31:0]  idle_count;
    reg [14:0]  loaded_words;
    reg         trained;
    reg         success;
    reg         error;
    reg [671:0] payload;

    assign core_seed       = arguments[15:0];
    assign core_epochs     = arguments[31:16];
    assign core_classify_x = arguments;
    assign nn_wr_data      = arguments;
    assign nn_loaded       = (loaded_words == ALL_WORDS);
    assign nn_inputs       = arguments;
    assign status = {error, success, (core_busy || (state != WAIT_HEADER_0 && state != WAIT_HEADER_1))};

    wire [6:0] last_index   = payload_length + 7'd3;
    wire [7:0] payload_byte = payload[8*(send_index - 7'd3) +: 8];

    always @(posedge clk) begin
        if (reset) begin
            state <= WAIT_HEADER_0;
            load_index <= 3'd0;  send_index <= 7'd0;  payload_length <= 7'd0;
            command <= 8'd0;  arguments <= 32'd0;  request_xor <= 8'd0;
            response_command <= 8'd0;  response_xor <= 8'd0;  idle_count <= 32'd0;
            trained <= 1'b0;  success <= 1'b0;  error <= 1'b0;  loaded_words <= 15'd0;
            nn_wr_en <= 1'b0;  nn_wr_index <= 4'd0;  nn_start <= 1'b0;  nn_engine <= 2'd0;
            payload <= 672'd0;
            tx_start <= 1'b0;  tx_data <= 8'd0;
            core_start_train <= 1'b0;  core_start_classify <= 1'b0;
        end else begin
            tx_start <= 1'b0;
            core_start_train <= 1'b0;
            core_start_classify <= 1'b0;
            nn_wr_en <= 1'b0;
            nn_start <= 1'b0;
            // a new training forgets the old weights
            if (core_train_finished) trained <= 1'b1;
            if (core_train_started) begin
                trained <= 1'b0;
                loaded_words <= 15'd0;
            end

            // give up on a request that stalls
            if (state == LOAD_BODY || state == CHECK_SUM) begin
                if (rx_valid) idle_count <= 32'd0;
                else          idle_count <= idle_count + 1'b1;
            end else begin
                idle_count <= 32'd0;
            end

            if ((state == WAIT_HEADER_1 || state == LOAD_BODY || state == CHECK_SUM) && rx_error) begin
                state <= WAIT_HEADER_0;
                error <= 1'b1;
            end else if ((state == LOAD_BODY || state == CHECK_SUM) && idle_count >= TIMEOUT_CYCLES) begin
                state <= WAIT_HEADER_0;
                error <= 1'b1;
            end else begin
                case (state)
                    // receive: two header bytes, command and arguments, then the checksum
                    WAIT_HEADER_0: begin
                        if (rx_valid && rx_data == REQUEST_HEADER_0)
                            state <= WAIT_HEADER_1;
                    end

                    WAIT_HEADER_1: begin
                        if (rx_valid) begin
                            if (rx_data == REQUEST_HEADER_1) begin
                                load_index <= 3'd0;
                                request_xor <= 8'd0;
                                success <= 1'b0;
                                error <= 1'b0;
                                state <= LOAD_BODY;
                            end else if (rx_data != REQUEST_HEADER_0) begin
                                state <= WAIT_HEADER_0;
                            end
                        end
                    end

                    LOAD_BODY: begin
                        if (rx_valid) begin
                            request_xor <= request_xor ^ rx_data;
                            if (load_index == 3'd0)
                                command <= rx_data;
                            else
                                arguments[8*(load_index - 3'd1) +: 8] <= rx_data;
                            if (load_index == REQUEST_BODY_BYTES - 1)
                                state <= CHECK_SUM;
                            else
                                load_index <= load_index + 1'b1;
                        end
                    end

                    CHECK_SUM: begin
                        if (rx_valid) begin
                            if (rx_data == request_xor &&
                                (command == CMD_TRAIN || command == CMD_STATUS || command == CMD_PANEL ||
                                 command == CMD_CLASSIFY || command == CMD_DUMP ||
                                 (command >= CMD_LOAD_FIRST && command <= CMD_LOAD_LAST) ||
                                 (command >= CMD_INFER_0 && command <= CMD_INFER_2)))
                                state <= EXECUTE;
                            else begin
                                error <= 1'b1;
                                state <= WAIT_HEADER_0;
                            end
                        end
                    end

                    // run the command and prepare the answer
                    EXECUTE: begin
                        send_index <= 7'd0;
                        response_xor <= 8'd0;
                        response_command <= command;
                        case (command)
                            CMD_STATUS: begin
                                payload <= {632'd0, core_test_hits, core_train_hits, core_epoch,
                                            6'd0, trained, core_busy};
                                payload_length <= 7'd5;
                                state <= SEND_BYTE;
                            end
                            CMD_PANEL: begin
                                payload <= {544'd0, panel_state};
                                payload_length <= 7'd16;
                                state <= SEND_BYTE;
                            end
                            CMD_TRAIN: begin
                                if (core_busy) begin
                                    response_command <= CMD_NACK;
                                    payload <= {656'd0, REASON_BUSY, command};
                                    payload_length <= 7'd2;
                                end else begin
                                    core_start_train <= 1'b1;
                                    trained <= 1'b0;
                                    loaded_words <= 15'd0;
                                    payload <= 672'd0;
                                    payload_length <= 7'd1;
                                end
                                state <= SEND_BYTE;
                            end
                            CMD_CLASSIFY: begin
                                if (core_busy || !trained) begin
                                    response_command <= CMD_NACK;
                                    payload <= {656'd0, core_busy ? REASON_BUSY : REASON_NOT_TRAINED, command};
                                    payload_length <= 7'd2;
                                    state <= SEND_BYTE;
                                end else begin
                                    core_start_classify <= 1'b1;
                                    state <= WAIT_CLASSIFY;
                                end
                            end
                            CMD_INFER_0, CMD_INFER_0 + 8'd1, CMD_INFER_2: begin
                                if (loaded_words != ALL_WORDS) begin
                                    response_command <= CMD_NACK;
                                    payload <= {656'd0, REASON_NOT_LOADED, command};
                                    payload_length <= 7'd2;
                                    state <= SEND_BYTE;
                                end else begin
                                    nn_start <= 1'b1;
                                    nn_engine <= command[1:0];
                                    state <= WAIT_INFER;
                                end
                            end
                            default: begin
                                if (core_busy) begin
                                    response_command <= CMD_NACK;
                                    payload <= {656'd0, REASON_BUSY, command};
                                    payload_length <= 7'd2;
                                end else if (command >= CMD_LOAD_FIRST) begin
                                    nn_wr_en <= 1'b1;
                                    nn_wr_index <= command[3:0];
                                    loaded_words[command[3:0]] <= 1'b1;
                                    payload <= 672'd0;
                                    payload_length <= 7'd1;
                                end else begin
                                    payload <= core_network;
                                    payload_length <= 7'd84;
                                end
                                state <= SEND_BYTE;
                            end
                        endcase
                    end

                    WAIT_CLASSIFY: begin
                        if (core_classify_done) begin
                            payload <= {568'd0, 6'd0, core_class_decision, core_class_scores};
                            payload_length <= 7'd13;
                            state <= SEND_BYTE;
                        end
                    end

                    WAIT_INFER: begin
                        if (nn_done) begin
                            payload <= {384'd0, nn_cycles_l2, nn_cycles_l1, nn_cycles_total,
                                        6'd0, nn_engine_used, 6'd0, nn_decision, nn_scores, nn_hidden_raw};
                            payload_length <= 7'd36;
                            state <= SEND_BYTE;
                        end
                    end

                    // send the answer one byte at a time
                    SEND_BYTE: begin
                        if (!tx_busy) begin
                            if (send_index == 7'd0) begin
                                tx_data <= RESPONSE_HEADER_0;
                            end else if (send_index == 7'd1) begin
                                tx_data <= RESPONSE_HEADER_1;
                            end else if (send_index == 7'd2) begin
                                tx_data <= response_command;
                                response_xor <= response_xor ^ response_command;
                            end else if (send_index == last_index) begin
                                tx_data <= response_xor;
                            end else begin
                                tx_data <= payload_byte;
                                response_xor <= response_xor ^ payload_byte;
                            end
                            tx_start <= 1'b1;
                            state <= TX_ACCEPT;
                        end
                    end

                    TX_ACCEPT: begin
                        if (tx_busy) state <= TX_FINISH;
                    end

                    TX_FINISH: begin
                        if (!tx_busy) begin
                            if (send_index == last_index) begin
                                success <= 1'b1;
                                state <= WAIT_HEADER_0;
                            end else begin
                                send_index <= send_index + 1'b1;
                                state <= SEND_BYTE;
                            end
                        end
                    end

                    default: state <= WAIT_HEADER_0;
                endcase
            end
        end
    end

endmodule
