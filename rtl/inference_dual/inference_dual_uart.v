`timescale 1ns/1ps

// One transaction owns RX, the inference command (if any), and the entire reply.
module inference_dual_uart #(
    parameter integer CLK_HZ = 100000000
) (
    input wire clk, reset,
    input wire admit_frame, allow_legacy,
    input wire [7:0] rx_data,
    input wire rx_valid, rx_error,
    input wire tx_busy,
    output reg tx_start,
    output reg [7:0] tx_data,
    output wire idle,
    output reg [7:0] error_code,

    output reg pc_request,
    output reg [31:0] pc_inputs,
    output reg [1:0] pc_engine,
    input wire pc_result_done,
    output wire update_request,
    output reg [71:0] update_payload,
    input wire [7:0] update_status,
    input wire [287:0] legacy_payload,
    input wire [471:0] snapshot_fields  // Payload offsets 1 through 59.
);
    localparam [7:0] PREFIX = 8'hA5, CLASSIC = 8'h6B, ENGINE = 8'h6C, SNAPSHOT = 8'h6D;
    localparam [7:0] VERSION = 1, READ_STATE = 1, UPDATE_CONFIG = 2, SNAPSHOT_BYTES = 60;
    localparam [7:0] UNSUPPORTED_VERSION = 1, UNSUPPORTED_OPCODE = 2, INVALID_LENGTH = 3;
    localparam [7:0] INVALID_ENGINE = 1, WRONG_SOURCE = 6, FRAMING = 8,
                     CHECKSUM = 9, TIMEOUT = 10, MALFORMED = 11;
    localparam [3:0] HUNT = 0, COMMAND = 1, LEGACY_ENGINE = 2, LEGACY_INPUTS = 3,
                     LEGACY_XOR = 4, SNAPSHOT_META = 5, SNAPSHOT_BODY = 6,
                     SNAPSHOT_CRC_LOW = 7, SNAPSHOT_CRC_HIGH = 8, WAIT_RESULT = 9,
                     SEND = 10, TX_ACCEPT = 11, TX_FINISH = 12, APPLY_UPDATE = 13, ACK_UPDATE = 14;

    localparam integer INTERBYTE_CYCLES = CLK_HZ / 10;
    localparam integer FRAME_CYCLES = CLK_HZ / 4;
    localparam integer INTERBYTE_BITS = $clog2(INTERBYTE_CYCLES + 1);
    localparam integer FRAME_BITS = $clog2(FRAME_CYCLES + 1);

    function [15:0] crc_byte;
        input [15:0] previous;
        input [7:0] value;
        reg [15:0] crc;
        integer bit_index;
        begin
            crc = previous ^ {value, 8'b0};
            for (bit_index = 0; bit_index < 8; bit_index = bit_index + 1)
                crc = crc[15] ? (crc << 1) ^ 16'h1021 : crc << 1;
            crc_byte = crc;
        end
    endfunction

    reg [3:0] state;
    reg [7:0] kind;
    reg legacy_allowed, engine_invalid;
    reg [1:0] input_index;
    reg [7:0] xor_sum;
    reg [15:0] crc;
    reg [7:0] received_crc_low;

    reg [2:0] meta_index;
    reg [7:0] request_version, opcode, length, remaining;
    reg [15:0] seq_id;
    reg [INTERBYTE_BITS-1:0] interbyte_age;
    reg [FRAME_BITS-1:0] frame_age;

    reg [519:0] reply;
    reg [6:0] send_index;
    wire [6:0] last_payload = kind == SNAPSHOT ? 7'd66 :
                              kind == ENGINE ? 7'd37 : 7'd30;
    wire [6:0] last_byte = last_payload + (kind == SNAPSHOT ? 7'd2 : 7'd1);
    wire [7:0] body_byte = reply[8*(send_index - 7'd2) +: 8];
    wire receiving = state >= COMMAND && state <= SNAPSHOT_CRC_HIGH;
    wire expired = frame_age == FRAME_CYCLES - 1 ||
                   (!rx_valid && interbyte_age == INTERBYTE_CYCLES - 1);
    wire [7:0] snapshot_status = request_version != VERSION ? UNSUPPORTED_VERSION :
                                 opcode != READ_STATE && opcode != UPDATE_CONFIG ? UNSUPPORTED_OPCODE :
                                 length != (opcode == UPDATE_CONFIG ? 8'd9 : 8'd0) ? INVALID_LENGTH : 8'd0;
    assign idle = state == HUNT && !tx_busy;
    assign update_request = state == APPLY_UPDATE;

    task capture_snapshot;
        input [7:0] status;
        begin
            reply <= {(status == 0 ? snapshot_fields : 472'd0),
                      status, SNAPSHOT_BYTES, seq_id, opcode, VERSION};
            crc <= 16'hFFFF;
            send_index <= 0;
            state <= SEND;
        end
    endtask

    always @(posedge clk) begin
        if (reset) begin
            state <= HUNT;
            interbyte_age <= 0;
            frame_age <= 0;
            kind <= 0;
            legacy_allowed <= 0;
            engine_invalid <= 0;
            input_index <= 0;
            xor_sum <= 0;
            crc <= 16'hFFFF;
            received_crc_low <= 0;
            meta_index <= 0;
            request_version <= 0;
            opcode <= 0;
            length <= 0;
            remaining <= 0;
            seq_id <= 0;
            reply <= 0;
            send_index <= 0;
            pc_request <= 0;
            pc_inputs <= 0;
            pc_engine <= 2;
            update_payload <= 0;
            tx_start <= 0;
            tx_data <= 0;
            error_code <= 0;
        end else begin
            pc_request <= 0;
            tx_start <= 0;
            error_code <= 0;

            if (receiving) begin
                frame_age <= frame_age + 1'b1;
                interbyte_age <= rx_valid ? 0 : interbyte_age + 1'b1;
            end else begin
                frame_age <= 0;
                interbyte_age <= 0;
            end

            if (receiving && (rx_error || expired)) begin
                state <= HUNT;
                error_code <= rx_error ? FRAMING : TIMEOUT;
            end else begin
                case (state)
                    HUNT: if (admit_frame) begin
                        if (rx_error)
                            error_code <= FRAMING;
                        else if (rx_valid && rx_data == PREFIX) begin
                            legacy_allowed <= allow_legacy;
                            state <= COMMAND;
                        end
                    end

                    COMMAND: if (rx_valid) begin
                        case (rx_data)
                            CLASSIC, ENGINE: begin
                                kind <= rx_data;
                                xor_sum <= 0;
                                input_index <= 0;
                                pc_engine <= 2;
                                engine_invalid <= 0;
                                state <= rx_data == ENGINE ? LEGACY_ENGINE : LEGACY_INPUTS;
                            end
                            SNAPSHOT: begin
                                kind <= SNAPSHOT;
                                crc <= 16'hFFFF;
                                meta_index <= 0;
                                state <= SNAPSHOT_META;
                            end
                            PREFIX: begin end  // Keep searching, with the original deadline.
                            default: begin
                                state <= HUNT;
                                error_code <= MALFORMED;
                            end
                        endcase
                    end

                    LEGACY_ENGINE: if (rx_valid) begin
                        engine_invalid <= rx_data > 8'd2;
                        pc_engine <= rx_data[1:0];
                        xor_sum <= rx_data;
                        state <= LEGACY_INPUTS;
                    end

                    LEGACY_INPUTS: if (rx_valid) begin
                        pc_inputs[8*input_index +: 8] <= rx_data;
                        xor_sum <= xor_sum ^ rx_data;
                        input_index <= input_index + 1'b1;
                        if (input_index == 3)
                            state <= LEGACY_XOR;
                    end

                    LEGACY_XOR: if (rx_valid) begin
                        state <= HUNT;
                        if (xor_sum != rx_data)
                            error_code <= CHECKSUM;
                        else if (!legacy_allowed)
                            error_code <= WRONG_SOURCE;
                        else if (engine_invalid)
                            error_code <= INVALID_ENGINE;
                        else begin
                            pc_request <= 1;
                            state <= WAIT_RESULT;
                        end
                    end

                    SNAPSHOT_META: if (rx_valid) begin
                        crc <= crc_byte(crc, rx_data);
                        meta_index <= meta_index + 1'b1;
                        case (meta_index)
                            0: request_version <= rx_data;
                            1: opcode <= rx_data;
                            2: seq_id[7:0] <= rx_data;
                            3: seq_id[15:8] <= rx_data;
                            4: begin
                                length <= rx_data;
                                remaining <= rx_data;
                                state <= rx_data == 0 ? SNAPSHOT_CRC_LOW : SNAPSHOT_BODY;
                            end
                            default: state <= HUNT;
                        endcase
                    end

                    SNAPSHOT_BODY: if (rx_valid) begin
                        // Consume the whole bounded envelope, even for an unknown opcode.
                        if (opcode == UPDATE_CONFIG && length == 9)
                            update_payload[8*(9-remaining) +: 8] <= rx_data;
                        crc <= crc_byte(crc, rx_data);
                        remaining <= remaining - 1'b1;
                        if (remaining == 1)
                            state <= SNAPSHOT_CRC_LOW;
                    end

                    SNAPSHOT_CRC_LOW: if (rx_valid) begin
                        received_crc_low <= rx_data;
                        state <= SNAPSHOT_CRC_HIGH;
                    end

                    SNAPSHOT_CRC_HIGH: if (rx_valid) begin
                        if ({rx_data, received_crc_low} != crc) begin
                            error_code <= CHECKSUM;
                            state <= HUNT;
                        end else if (snapshot_status == 0 && opcode == UPDATE_CONFIG)
                            state <= APPLY_UPDATE;
                        else
                            capture_snapshot(snapshot_status);
                    end

                    APPLY_UPDATE: state <= ACK_UPDATE;
                    ACK_UPDATE: capture_snapshot(update_status);

                    WAIT_RESULT: if (pc_result_done) begin
                        reply <= {232'd0, legacy_payload};
                        xor_sum <= 0;
                        send_index <= 0;
                        state <= SEND;
                    end

                    SEND: if (!tx_busy) begin
                        if (send_index == 0)
                            tx_data <= kind;
                        else if (send_index == 1)
                            tx_data <= PREFIX;
                        else if (send_index <= last_payload) begin
                            tx_data <= body_byte;
                            if (kind == SNAPSHOT)
                                crc <= crc_byte(crc, body_byte);
                            else
                                xor_sum <= xor_sum ^ body_byte;
                        end else if (kind == SNAPSHOT)
                            tx_data <= send_index == last_byte ? crc[15:8] : crc[7:0];
                        else
                            tx_data <= xor_sum;
                        tx_start <= 1;
                        state <= TX_ACCEPT;
                    end

                    TX_ACCEPT: if (tx_busy)
                        state <= TX_FINISH;

                    TX_FINISH: if (!tx_busy) begin
                        send_index <= send_index + 1'b1;
                        state <= send_index == last_byte ? HUNT : SEND;
                    end

                    default: state <= HUNT;
                endcase
            end
        end
    end
endmodule
