`timescale 1ns/1ps

// Speaks the Mode B UART protocol and drives trainer_core.
//
// Request  (9 bytes):  A5 7C | cmd | p0 p1 p2 p3 | xor        xor = cmd ^ p0 ^ p1 ^ p2 ^ p3
// Response (N+4 bytes): 7C A5 | cmd | payload (N bytes) | xor   xor = cmd ^ all payload bytes
//
//   cmd 01 TRAIN     p0,p1 = random seed, p2,p3 = epochs (little-endian). Starts training from
//                    scratch, then scoring. Answer payload (1 byte): 00 = started.
//   cmd 02 STATUS    answer payload (5 bytes): flags, epoch (2 bytes), train hits, test hits.
//                    flags bit0 = working (training or scoring), bit1 = a training has finished.
//                    Allowed at any time, so a PC can watch the progress.
//   cmd 03 CLASSIFY  p0..p3 = four int8 measurements (as in Mode A). Runs the trained network.
//                    Answer payload (13 bytes): 3 sums (int32 little-endian), species (0, 1, 2).
//   cmd 04 DUMP      answer payload (84 bytes): the network, little-endian:
//                    W1 (16 x int16), b1 (4 x int32), W2 (12 x int16), b2 (3 x int32).
//   cmd FF NACK      sent instead of an answer when a command cannot run. Payload (2 bytes):
//                    the cmd that was refused, then the reason: 01 = busy, 02 = not trained yet.
//
// Bad input is dropped and flagged on the error LED, like in Mode A: a wrong checksum, an
// unknown command, a UART framing error, or a pause longer than CLK_HZ/10 clocks inside a request.
module trainer_controller #(
    parameter CLK_HZ = 100000000
) (
    input  wire         clk,
    input  wire         reset,

    // UART receiver
    input  wire [7:0]   rx_data,
    input  wire         rx_valid,
    input  wire         rx_error,

    // UART transmitter
    input  wire         tx_busy,
    output reg          tx_start,
    output reg  [7:0]   tx_data,

    // trainer_core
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
    input  wire [671:0] core_network,       // {b2, w2, b1, w1}

    // Status: {error, success, busy}
    output wire [2:0]   status
);

    localparam [7:0] REQUEST_HEADER_0  = 8'hA5;
    localparam [7:0] REQUEST_HEADER_1  = 8'h7C;
    localparam [7:0] RESPONSE_HEADER_0 = 8'h7C;
    localparam [7:0] RESPONSE_HEADER_1 = 8'hA5;

    localparam [7:0] CMD_TRAIN    = 8'h01;
    localparam [7:0] CMD_STATUS   = 8'h02;
    localparam [7:0] CMD_CLASSIFY = 8'h03;
    localparam [7:0] CMD_DUMP     = 8'h04;
    localparam [7:0] CMD_NACK     = 8'hFF;

    localparam [7:0] REASON_BUSY        = 8'h01;
    localparam [7:0] REASON_NOT_TRAINED = 8'h02;

    localparam REQUEST_BODY_BYTES = 5;   // cmd + 4 payload bytes
    localparam TIMEOUT_CYCLES = CLK_HZ / 10;

    localparam [3:0] WAIT_HEADER_0 = 4'd0;
    localparam [3:0] WAIT_HEADER_1 = 4'd1;
    localparam [3:0] LOAD_BODY     = 4'd2;
    localparam [3:0] CHECK_SUM     = 4'd3;
    localparam [3:0] EXECUTE       = 4'd4;
    localparam [3:0] WAIT_CLASSIFY = 4'd5;
    localparam [3:0] SEND_BYTE     = 4'd6;
    localparam [3:0] TX_ACCEPT     = 4'd7;
    localparam [3:0] TX_FINISH     = 4'd8;

    reg [3:0]   state;
    reg [2:0]   load_index;
    reg [6:0]   send_index;
    reg [6:0]   payload_length;
    reg [7:0]   command;           // the request
    reg [31:0]  arguments;         // p0..p3
    reg [7:0]   request_xor;
    reg [7:0]   response_command;
    reg [7:0]   response_xor;
    reg [31:0]  idle_count;
    reg         trained;           // a training has finished since the last TRAIN
    reg         success;
    reg         error;
    reg [671:0] payload;           // up to 84 bytes, captured before sending

    assign core_seed       = arguments[15:0];
    assign core_epochs     = arguments[31:16];
    assign core_classify_x = arguments;
    assign status = {error, success, (core_busy || (state != WAIT_HEADER_0 && state != WAIT_HEADER_1))};

    wire [6:0] last_index   = payload_length + 7'd3;                  // the checksum byte
    wire [7:0] payload_byte = payload[8*(send_index - 7'd3) +: 8];

    always @(posedge clk) begin
        if (reset) begin
            state <= WAIT_HEADER_0;
            load_index <= 3'd0;  send_index <= 7'd0;  payload_length <= 7'd0;
            command <= 8'd0;  arguments <= 32'd0;  request_xor <= 8'd0;
            response_command <= 8'd0;  response_xor <= 8'd0;  idle_count <= 32'd0;
            trained <= 1'b0;  success <= 1'b0;  error <= 1'b0;
            payload <= 672'd0;
            tx_start <= 1'b0;  tx_data <= 8'd0;
            core_start_train <= 1'b0;  core_start_classify <= 1'b0;
        end else begin
            tx_start <= 1'b0;
            core_start_train <= 1'b0;
            core_start_classify <= 1'b0;
            if (core_train_finished) trained <= 1'b1;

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
                                (command == CMD_TRAIN || command == CMD_STATUS ||
                                 command == CMD_CLASSIFY || command == CMD_DUMP))
                                state <= EXECUTE;
                            else begin
                                error <= 1'b1;
                                state <= WAIT_HEADER_0;
                            end
                        end
                    end

                    // decide what to do with a good request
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
                            CMD_TRAIN: begin
                                if (core_busy) begin
                                    response_command <= CMD_NACK;
                                    payload <= {656'd0, REASON_BUSY, command};
                                    payload_length <= 7'd2;
                                end else begin
                                    core_start_train <= 1'b1;
                                    trained <= 1'b0;
                                    payload <= 672'd0;     // 00 = started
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
                            default: begin   // CMD_DUMP
                                if (core_busy) begin
                                    response_command <= CMD_NACK;
                                    payload <= {656'd0, REASON_BUSY, command};
                                    payload_length <= 7'd2;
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
