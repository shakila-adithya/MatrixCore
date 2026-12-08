`timescale 1ns/1ps

// Speaks the neural network UART protocol and drives the inference core.
//
// Request  (7 bytes):   A5 6B | x0 x1 x2 x3 | xor
//   x0..x3  signed 8-bit inputs
//   xor     XOR of the four input bytes
//
// Response (32 bytes):  6B A5 | payload (29 bytes) | xor
//   payload bytes  0..15  4 hidden values, signed 32-bit little-endian, before ReLU
//   payload bytes 16..27  3 scores, signed 32-bit little-endian
//   payload byte  28      predicted class (0, 1 or 2)
//   xor            XOR of the 29 payload bytes
//
// Bad input is dropped and flagged on the error LED:
//   - a wrong checksum
//   - a UART framing error
//   - a pause longer than CLK_HZ/10 clock cycles (0.1 s) inside a request
// After any of these the controller goes back to waiting for a header.
module nn_packet_controller #(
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

    // Inference core
    output reg          core_start,
    output wire [31:0]  core_inputs,
    input  wire         core_done,
    input  wire [127:0] core_hidden_raw,
    input  wire [95:0]  core_scores,
    input  wire [1:0]   core_decision,

    // Status: {error, success, busy}
    output wire [2:0]   status
);

    // ------------------------------------------------------------------
    // Protocol constants
    // ------------------------------------------------------------------
    localparam [7:0] REQUEST_HEADER_0  = 8'hA5;
    localparam [7:0] REQUEST_HEADER_1  = 8'h6B;
    localparam [7:0] RESPONSE_HEADER_0 = 8'h6B;
    localparam [7:0] RESPONSE_HEADER_1 = 8'hA5;

    localparam INPUT_BYTES      = 4;
    localparam PAYLOAD_BYTES    = 29;                  // 16 + 12 + 1
    localparam RESPONSE_BYTES   = PAYLOAD_BYTES + 3;   // headers + checksum
    localparam LAST_BYTE_INDEX  = RESPONSE_BYTES - 1;  // the checksum byte

    localparam TIMEOUT_CYCLES = CLK_HZ / 10;

    // ------------------------------------------------------------------
    // State machine
    // ------------------------------------------------------------------
    localparam WAIT_HEADER_0 = 3'd0;  // looking for A5
    localparam WAIT_HEADER_1 = 3'd1;  // looking for 6B
    localparam LOAD_INPUTS   = 3'd2;  // receiving the 4 input bytes
    localparam CHECK_SUM     = 3'd3;  // receiving the checksum byte
    localparam WAIT_CORE     = 3'd4;  // the network is running
    localparam SEND_BYTE     = 3'd5;  // hand the next response byte to the UART
    localparam TX_ACCEPT     = 3'd6;  // wait until the UART has taken it
    localparam TX_FINISH     = 3'd7;  // wait until the UART has sent it

    reg [2:0]  state;
    reg [1:0]  load_index;
    reg [4:0]  send_index;
    reg [31:0] input_buffer;
    reg [7:0]  request_xor;
    reg [7:0]  response_xor;
    reg [31:0] idle_count;
    reg        success;
    reg        error;

    // The response payload, captured when the network finishes so that it
    // cannot change while it is being sent.
    reg [8*PAYLOAD_BYTES-1:0] payload;

    assign core_inputs = input_buffer;
    assign status      = {error, success, (state != WAIT_HEADER_0 && state != WAIT_HEADER_1)};

    // Response byte number n (0 = first header byte).
    wire [7:0] payload_byte = payload[8*(send_index-2) +: 8];

    always @(posedge clk) begin
        if (reset) begin
            state        <= WAIT_HEADER_0;
            load_index   <= 2'd0;
            send_index   <= 5'd0;
            input_buffer <= 32'd0;
            request_xor  <= 8'd0;
            response_xor <= 8'd0;
            idle_count   <= 32'd0;
            payload      <= {8*PAYLOAD_BYTES{1'b0}};
            tx_start     <= 1'b0;
            tx_data      <= 8'd0;
            core_start   <= 1'b0;
            success      <= 1'b0;
            error        <= 1'b0;
        end else begin
            tx_start   <= 1'b0;
            core_start <= 1'b0;

            // Time spent waiting for the next byte of a request.
            if (state == LOAD_INPUTS || state == CHECK_SUM) begin
                if (rx_valid)
                    idle_count <= 32'd0;
                else
                    idle_count <= idle_count + 1'b1;
            end else begin
                idle_count <= 32'd0;
            end

            if ((state == WAIT_HEADER_1 || state == LOAD_INPUTS || state == CHECK_SUM) && rx_error) begin
                state <= WAIT_HEADER_0;
                error <= 1'b1;
            end else if ((state == LOAD_INPUTS || state == CHECK_SUM) && idle_count >= TIMEOUT_CYCLES) begin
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
                                load_index  <= 2'd0;
                                request_xor <= 8'd0;
                                success     <= 1'b0;
                                error       <= 1'b0;
                                state       <= LOAD_INPUTS;
                            end else if (rx_data != REQUEST_HEADER_0) begin
                                state <= WAIT_HEADER_0;
                            end
                        end
                    end

                    LOAD_INPUTS: begin
                        if (rx_valid) begin
                            input_buffer[8*load_index +: 8] <= rx_data;
                            request_xor <= request_xor ^ rx_data;
                            if (load_index == INPUT_BYTES - 1)
                                state <= CHECK_SUM;
                            else
                                load_index <= load_index + 1'b1;
                        end
                    end

                    CHECK_SUM: begin
                        if (rx_valid) begin
                            if (rx_data == request_xor) begin
                                core_start <= 1'b1;
                                state      <= WAIT_CORE;
                            end else begin
                                error <= 1'b1;
                                state <= WAIT_HEADER_0;
                            end
                        end
                    end

                    WAIT_CORE: begin
                        if (core_done) begin
                            payload      <= {6'd0, core_decision, core_scores, core_hidden_raw};
                            send_index   <= 5'd0;
                            response_xor <= 8'd0;
                            state        <= SEND_BYTE;
                        end
                    end

                    SEND_BYTE: begin
                        if (!tx_busy) begin
                            if (send_index == 0) begin
                                tx_data <= RESPONSE_HEADER_0;
                            end else if (send_index == 1) begin
                                tx_data <= RESPONSE_HEADER_1;
                            end else if (send_index == LAST_BYTE_INDEX) begin
                                tx_data <= response_xor;
                            end else begin
                                tx_data      <= payload_byte;
                                response_xor <= response_xor ^ payload_byte;
                            end
                            tx_start <= 1'b1;
                            state    <= TX_ACCEPT;
                        end
                    end

                    TX_ACCEPT: begin
                        if (tx_busy)
                            state <= TX_FINISH;
                    end

                    TX_FINISH: begin
                        if (!tx_busy) begin
                            if (send_index == LAST_BYTE_INDEX) begin
                                success <= 1'b1;
                                state   <= WAIT_HEADER_0;
                            end else begin
                                send_index <= send_index + 1'b1;
                                state      <= SEND_BYTE;
                            end
                        end
                    end

                    default: state <= WAIT_HEADER_0;
                endcase
            end
        end
    end

endmodule
