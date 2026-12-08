`timescale 1ns/1ps

module tb_inference_dual_snapshot;
    localparam integer CLK_HZ = 160000, BAUD = 10000, CPB = CLK_HZ / BAUD;
    `include "simulation/inference_dual/snapshot_vectors.svh"
    localparam [31:0] MODEL_INPUTS = BOARD_EXAMPLE[120 +: 32];
    localparam [4:0] UP = 1, SAVE = 4, RUN = 8;

    reg clk = 0;
    always #5 clk = ~clk;
    reg resetn = 0, uart_in = 1;
    reg [15:0] sw = 0;
    reg [4:0] buttons = 0;
    wire uart_out;
    wire [15:0] led;
    inference_dual_top #(.CLK_HZ(CLK_HZ), .BAUD(BAUD), .SWITCH_CYCLES(7),
                         .BUTTON_CYCLES(3), .DIGIT_ON_CYCLES(3)) dut (
        .CLK100MHZ(clk), .CPU_RESETN(resetn), .UART_TXD_IN(uart_in), .UART_RXD_OUT(uart_out),
        .SW(sw), .BTNU(buttons[0]), .BTND(buttons[1]), .BTNL(buttons[2]),
        .BTNC(buttons[3]), .BTNR(buttons[4]), .LED(led), .AN(),
        .CA(), .CB(), .CC(), .CD(), .CE(), .CF(), .CG(), .DP()
    );

    task automatic tick(input integer n);
        repeat (n) @(negedge clk);
    endtask

    task automatic push(input [4:0] button);
        buttons = button; tick(10);
        buttons = 0; tick(8);
    endtask

    task automatic uart_byte(input [7:0] value, input bit stop_high = 1);
        integer b;
        uart_in = 0; tick(CPB);
        for (b = 0; b < 8; b++) begin
            uart_in = value[b]; tick(CPB);
        end
        uart_in = stop_high; tick(CPB);
        uart_in = 1;
    endtask

    task automatic read_uart(output reg [7:0] value);
        integer b;
        @(negedge uart_out);
        tick(CPB/2);
        if (uart_out !== 0) $fatal(1, "Response start bit");
        for (b = 0; b < 8; b++) begin
            tick(CPB);
            value[b] = uart_out;
        end
        tick(CPB);
        if (uart_out !== 1) $fatal(1, "Response stop bit");
    endtask

    function automatic [15:0] update_crc(input [15:0] prior, input [7:0] value);
        reg [15:0] next;
        integer b;
        next = prior;
        for (b = 7; b >= 0; b--)
            if (value[b] != next[15]) next = (next << 1) ^ 16'h1021;
            else next = next << 1;
        return next;
    endfunction

    task automatic query(input [15:0] seq_id, input [7:0] version = 1,
                         input [7:0] opcode = 1, input bit has_body = 0,
                         input bit corrupt = 0, input bit run_before_crc = 0,
                         input bit handoff_after_prefix = 0);
        reg [15:0] crc;
        crc = update_crc(16'hFFFF, version);
        crc = update_crc(crc, opcode);
        crc = update_crc(crc, seq_id[7:0]);
        crc = update_crc(crc, seq_id[15:8]);
        crc = update_crc(crc, {7'b0, has_body});
        uart_byte(8'hA5);
        if (handoff_after_prefix) begin
            sw[15] = 1; tick(18);
            if (led[15] !== 0 || !dut.handoff_pending)
                $fatal(1, "Handoff dropped an already admitted RX frame");
        end
        uart_byte(8'h6D);
        uart_byte(version); uart_byte(opcode);
        uart_byte(seq_id[7:0]); uart_byte(seq_id[15:8]);
        uart_byte({7'b0, has_body});
        if (has_body) begin
            uart_byte(8'hA5);
            crc = update_crc(crc, 8'hA5);
        end
        uart_byte(crc[7:0] ^ {7'b0, corrupt});
        if (run_before_crc) buttons = RUN;
        uart_byte(crc[15:8]);
        if (run_before_crc) buttons = 0;
    endtask

    reg [551:0] frame;
    reg [479:0] payload;
    task automatic read_reply(input [15:0] seq_id, input [7:0] opcode = 1,
                              input integer keep_source = -1);
        integer i;
        reg [15:0] crc;
        reg [7:0] value;
        crc = 16'hFFFF;
        for (i = 0; i < 69; i++) begin
            read_uart(value);
            frame[8*i +: 8] = value;
            if (i >= 2 && i <= 66) crc = update_crc(crc, value);
            if (keep_source >= 0 && led[15] !== (keep_source != 0))
                $fatal(1, "Source changed before final stop bit");
        end
        if (frame[55:0] !== {8'd60, seq_id, opcode, 8'd1, 8'hA5, 8'h6D} ||
            frame[551:536] !== crc)
            $fatal(1, "Snapshot envelope or CRC mismatch for seq %h", seq_id);
        payload = frame[56 +: 480];
    endtask

    task automatic poll(input [15:0] seq_id, input [7:0] error_expected = 0);
        fork
            query(seq_id);
            read_reply(seq_id);
        join
        if (payload[7:0] !== 0 || payload[23:16] !== error_expected)
            $fatal(1, "Status/error for %h was %h/%h expected 00/%h",
                   seq_id, payload[7:0], payload[23:16], error_expected);
        // Match a host starting the next request at the end of this stop bit.
        tick(CPB/2);
    endtask

    task automatic error_reply(input [7:0] version, input [7:0] opcode,
                               input bit with_body, input [7:0] status);
        fork
            query(16'hACFE, version, opcode, with_body);
            read_reply(16'hACFE, opcode);
        join
        if (payload !== {472'd0, status})
            $fatal(1, "Status reply leaked state or used wrong status");
        tick(CPB/2);
    endtask

    task automatic quiet(input integer n);
        repeat (n) begin
            tick(1);
            if (uart_out !== 1) $fatal(1, "Unexpected unsolicited or rejected-command reply");
        end
    endtask

    task automatic reset_and_poll;
        resetn = 0; sw = 0; uart_in = 1; buttons = 0;
        tick(12);
        if (uart_out !== 1) $fatal(1, "UART did not reset to idle");
        resetn = 1; tick(25);
        poll(16'h1234);
        if (frame !== GOLDEN_RESET_REPLY) $fatal(1, "Reset golden bytes did not match");
    endtask

    function automatic [47:0] cycles(input [1:0] engine);
        case (engine)
            0: return {16'd98, 16'd98, 16'd198};
            1: return {16'd8, 16'd8, 16'd18};
            2: return {16'd14, 16'd14, 16'd30};
            default: return 0;
        endcase
    endfunction

    task automatic legacy_request(input bit extended, input [7:0] engine,
                                  input bit corrupt = 0, input bit handoff_after_prefix = 0);
        reg [7:0] xor_value;
        integer i;
        xor_value = extended ? engine : 0;
        uart_byte(8'hA5);
        if (handoff_after_prefix) begin
            sw[15] = 1; tick(18);
        end
        uart_byte(extended ? 8'h6C : 8'h6B);
        if (extended) uart_byte(engine);
        for (i = 0; i < 4; i++) begin
            uart_byte(MODEL_INPUTS[8*i +: 8]);
            xor_value = xor_value ^ MODEL_INPUTS[8*i +: 8];
        end
        uart_byte(xor_value ^ {7'b0, corrupt});
    endtask

    task automatic legacy_reply(input bit extended, input [1:0] engine);
        reg [287:0] expected;
        reg [7:0] value, xor_value;
        integer i, n;
        expected = {cycles(engine), 6'b0, engine, BOARD_EXAMPLE[200 +: 232]};
        n = extended ? 36 : 29;
        read_uart(value);
        if (value !== (extended ? 8'h6C : 8'h6B)) $fatal(1, "Legacy response type");
        read_uart(value);
        if (value !== 8'hA5) $fatal(1, "Legacy response prefix");
        xor_value = 0;
        for (i = 0; i < n; i++) begin
            read_uart(value);
            if (value !== expected[8*i +: 8]) $fatal(1, "Legacy response payload byte %0d", i);
            xor_value = xor_value ^ value;
        end
        read_uart(value);
        if (value !== xor_value) $fatal(1, "Legacy response XOR");
        tick(CPB/2);
    endtask

    integer i;
    reg [479:0] previous;
    initial begin
        reset_and_poll();
        // A literal Python-generated request, followed immediately by another poll.
        fork
            begin
                for (i = 0; i < 9; i++) uart_byte(GOLDEN_REQUEST[8*i +: 8]);
            end
            read_reply(16'h1234);
        join
        if (frame !== GOLDEN_RESET_REPLY) $fatal(1, "Literal golden frame mismatch");
        tick(CPB/2);
        error_reply(2, 1, 0, 1);
        error_reply(1, 8'hF2, 0, 2);
        error_reply(1, 1, 1, 3);
        error_reply(1, 2, 0, 3);

        // One outbound transaction at a time, even if a host sends a request early.
        fork
            begin
                query(16'h0020);
                tick(3*CPB);
                legacy_request(0, 2);
            end
            read_reply(16'h0020);
        join
        tick(CPB/2); quiet(40);
        if (dut.state.result_id !== 0) $fatal(1, "Overlapped legacy request ran");

        fork
            legacy_request(0, 2);
            legacy_reply(0, 2);
        join
        poll(16'h0021);
        if (payload[15:8] !== 8'h18 || payload[88 +: 32] !== 1 ||
            payload[120 +: 32] !== MODEL_INPUTS || payload[152 +: 8] !== 2 ||
            payload[160 +: 32] !== MODEL_INPUTS ||
            payload[192 +: 240] !== {BOARD_EXAMPLE[200 +: 232], 8'd2} ||
            payload[432 +: 48] !== cycles(2))
            $fatal(1, "PC result did not appear in snapshot");
        fork
            legacy_request(1, 1, 0, 1);
            legacy_reply(1, 1);
        join
        tick(10);
        poll(16'h0022);
        if (payload[15:8] !== 8'h29 || payload[152 +: 8] !== 0 ||
            payload[192 +: 8] !== 1 || payload[432 +: 48] !== cycles(1))
            $fatal(1, "Admitted PC run or RX handoff lost its frozen engine");
        legacy_request(0, 2); quiet(80); poll(16'h0023, 6);
        if (payload[88 +: 32] !== 2) $fatal(1, "Board mode accepted a legacy write");

        reset_and_poll();
        fork
            query(16'h0130, 1, 1, 0, 0, 0, 1);
            read_reply(16'h0130, 1, 0);
        join
        if (payload[15:8] !== 8'h22) $fatal(1, "Snapshot lost requested/pending source flags");
        tick(CPB/2 + 10);
        // Four commits with no polling, then reconnect for a complete state view.
        for (i = 0; i < 4; i++) begin
            sw[7:0] = MODEL_INPUTS[8*i +: 8]; tick(15); push(SAVE);
            if (i != 3) push(UP);
        end
        poll(16'h0131);
        if (payload[15:8] !== 8'h21 || payload[24 +: 32] !== 6 ||
            payload[56 +: 32] !== 5 || payload[88 +: 32] !== 0 ||
            payload[120 +: 32] !== MODEL_INPUTS)
            $fatal(1, "Committed signed inputs or revisions were lost while disconnected");

        fork
            query(16'h0132, 1, 1, 0, 0, 1);
            read_reply(16'h0132);
        join
        if (payload[15:8] !== 8'h25 || payload[88 +: 32] !== 0 || payload[479:160] !== 0)
            $fatal(1, "Busy snapshot included a result completed during its transmission");
        tick(CPB/2);
        poll(16'h0133);
        if (payload !== BOARD_EXAMPLE) $fatal(1, "Complete real run disagrees with Python fixture");
        previous = payload;

        // Changes during TX must not tear the accepted/previous input and result fields.
        fork
            query(16'h0134);
            read_reply(16'h0134);
            begin
                @(negedge uart_out); tick(CPB*10);
                sw[9:8] = 1; sw[7:0] = 8'h80; tick(15); push(SAVE); push(RUN); tick(40);
                sw[9:8] = 2; tick(15); push(RUN);
            end
        join
        if (payload !== previous || dut.state.result_id !== 3)
            $fatal(1, "Torn response or polling blocked two physical runs");
        tick(CPB/2);
        poll(16'h0135);
        if (payload[88 +: 32] !== 3 || payload[15:8] !== 8'h39 ||
            payload[120 +: 32] !== {8'h80, MODEL_INPUTS[23:0]} ||
            payload[160 +: 32] !== payload[120 +: 32] ||
            payload[152 +: 8] !== 2 || payload[192 +: 8] !== 2 ||
            payload[432 +: 48] !== cycles(2))
            $fatal(1, "Polling did not recover the newest board run");

        previous = payload;
        sw[7:0] = 1; tick(15); push(SAVE);
        poll(16'h0136);
        if (payload[15:8] !== 8'h29 || payload[120 +: 32] !== MODEL_INPUTS ||
            payload[479:160] !== previous[479:160] || payload[88 +: 32] !== 3)
            $fatal(1, "Input change did not stale the associated previous result");
        sw[9:8] = 1; tick(15); push(RUN); tick(40);
        poll(16'h0137);
        if (payload[15:8] !== 8'h39 || payload[192 +: 8] !== 1 ||
            payload[200 +: 232] !== BOARD_EXAMPLE[200 +: 232] ||
            payload[432 +: 48] !== cycles(1))
            $fatal(1, "Parallel FPGA result disagrees with Python fixture");
        sw[9:8] = 2; tick(15);
        poll(16'h0138);
        if (payload[15:8] !== 8'h29 || payload[152 +: 8] !== 2 || payload[192 +: 8] !== 1)
            $fatal(1, "Engine edit did not stale the last run");

        // These endpoints are injected only at the latched register for a wire-width test.
        force dut.state.result_scores = {32'hFFFFFFFF, 32'h7FFFFFFF, 32'h80000000};
        poll(16'h0139);
        if (payload[328 +: 96] !== {32'hFFFFFFFF, 32'h7FFFFFFF, 32'h80000000})
            $fatal(1, "Signed score boundary was truncated");
        release dut.state.result_scores;

        fork
            query(16'h013A);
            read_reply(16'h013A, 1, 1);
            begin
                @(negedge uart_out); tick(20); sw[15] = 0;
            end
        join
        tick(CPB/2 + 10);
        if (led[15] !== 0 || payload[15:8] !== 8'h29)
            $fatal(1, "TX handoff changed a frozen reply or failed to apply");

        // Errors recover to the same command search without launching a run.
        uart_byte(8'hA5); uart_byte(8'h70); quiet(30); poll(16'h013B, 11);
        fork
            query(16'hCBAD, 1, 1, 0, 1);
            begin tick(9*10*CPB); quiet(80); end
        join
        poll(16'h013C, 9);
        legacy_request(1, 0, 1); quiet(80); poll(16'h013D, 9);
        legacy_request(1, 3); quiet(80); poll(16'h013E, 1);
        uart_byte(8'hA5); uart_byte(8'h6D, 0); quiet(3*CPB);
        poll(16'h013F, 8);
        uart_byte(8'hA5); quiet(CLK_HZ/10 + 20); poll(16'h0140, 10);
        uart_byte(8'hA5); uart_byte(8'h6D); uart_byte(1); uart_byte(1);
        uart_byte(8'hED); uart_byte(8'hFE); uart_byte(8'd4); uart_byte(8'hA5);
        quiet(CLK_HZ/10 + 20); poll(16'h0141, 10);
        if (payload[88 +: 32] !== 4 || payload[120 +: 32] !== MODEL_INPUTS)
            $fatal(1, "Malformed frames modified accepted state");

        // Repeated prefixes arrive faster than the gap timeout. The absolute deadline wins.
        uart_byte(8'hA5); sw[15] = 1; tick(20);
        repeat (3) begin tick(9700); uart_byte(8'hA5); end
        if (!dut.handoff_pending || led[15]) $fatal(1, "Absolute deadline ended too early");
        quiet(11000);
        if (!led[15] || dut.handoff_pending) $fatal(1, "Continuous RX delayed handoff past deadline");
        poll(16'h0142, 10);

        // Leave the UART idle across two different physical edits and completed runs.
        sw[7:0] = 8'h77; tick(15); push(SAVE); push(RUN); tick(50);
        sw[7:0] = 1; tick(15); push(SAVE); push(RUN); tick(50);
        poll(16'h0143);
        if (payload[15:8] !== 8'h39 || payload[88 +: 32] !== 6 ||
            payload[120 +: 32] !== MODEL_INPUTS || payload[160 +: 32] !== MODEL_INPUTS ||
            payload[200 +: 232] !== BOARD_EXAMPLE[200 +: 232])
            $fatal(1, "Reconnect did not recover the most recent standalone result");

        uart_byte(8'hA5); uart_byte(8'h6D); uart_byte(1);
        uart_in = 0; tick(2*CPB);  // Reset while the next physical byte is in progress.
        reset_and_poll();
        query(16'h0144); tick(20);
        if (!dut.tx_busy) $fatal(1, "Expected ongoing transmission before reset");
        reset_and_poll();
        check_updates();
        $display("DUAL UART SNAPSHOT TESTS PASSED");
        $finish;
    end

    task automatic send_update(input [15:0] sequence_id, input [31:0] revision,
                               input [7:0] engine, input [31:0] inputs,
                               input bit handoff = 0, input bit corrupt = 0);
        reg [111:0] body;
        reg [15:0] crc;
        integer b;
        body = {inputs, engine, revision, 8'd9, sequence_id, 8'd2, 8'd1};
        crc = 16'hFFFF;
        uart_byte(8'hA5);
        if (handoff) begin
            sw[15] = 1;
            tick(18);
        end
        uart_byte(8'h6D);
        for (b = 0; b < 14; b++) begin
            uart_byte(body[8*b +: 8]);
            crc = update_crc(crc, body[8*b +: 8]);
        end
        uart_byte(crc[7:0] ^ {7'd0, corrupt});
        uart_byte(crc[15:8]);
    endtask

    task automatic update_config(input [31:0] revision, input [7:0] engine,
                                 input [31:0] inputs, input [7:0] status,
                                 input bit handoff = 0);
        fork
            send_update(16'h34BC, revision, engine, inputs, handoff);
            read_reply(16'h34BC, 2);
        join
        if (payload[7:0] !== status || (status != 0 && payload[479:8] !== 0))
            $fatal(1, "Configuration update status %h, expected %h", payload[7:0], status);
        tick(CPB/2 + 10);
    endtask

    task automatic check_updates;
        reg [479:0] original;
        fork
            legacy_request(0, 2);
            legacy_reply(0, 2);
        join
        poll(16'h0200);
        original = payload;
        update_config(1, 2, MODEL_INPUTS, 0);
        if (payload !== original) $fatal(1, "No-op update changed revision or freshness");
        update_config(0, 1, 0, 6);
        update_config(1, 8'hFF, 0, 7);

        update_config(1, 1, 32'hFF007F80, 0);
        if (payload[15:8] !== 8'h08 || payload[56 +: 32] !== 2 ||
            payload[88 +: 32] !== original[88 +: 32] ||
            payload[120 +: 32] !== 32'hFF007F80 || payload[152 +: 8] !== 1 ||
            payload[479:160] !== original[479:160] || dut.busy)
            $fatal(1, "Update was not atomic or disturbed the previous result");

        // Ignore the reply as a timed-out host would, then reconcile by reading.
        send_update(16'h34BD, 2, 0, 32'h807F00FF);
        tick(70*12*CPB);
        poll(16'h0201);
        if (payload[56 +: 32] !== 3 || payload[120 +: 32] !== 32'h807F00FF ||
            payload[88 +: 32] !== 1)
            $fatal(1, "Fresh snapshot did not recover the lost update reply");
        send_update(16'h34BE, 3, 1, 0, 0, 1);
        quiet(80);
        poll(16'h0202, 9);
        if (payload[56 +: 32] !== 3 || payload[120 +: 32] !== 32'h807F00FF ||
            payload[88 +: 32] !== 1)
            $fatal(1, "Bad CRC changed configuration or launched inference");

        // A normal PC run owns UART until completion. Inject the otherwise
        // unreachable PC-busy condition to exercise the framed rejection branch.
        force dut.state.run_state = 2'd2;
        update_config(3, 2, 0, 5);
        release dut.state.run_state;
        reset_and_poll();
        update_config(0, 2, MODEL_INPUTS, 4, 1);
        if (!led[15]) $fatal(1, "Handoff did not complete after rejection");
        update_config(1, 2, MODEL_INPUTS, 4);
        poll(16'h0203);
        if (payload[120 +: 32] !== 0 || payload[88 +: 32] !== 0)
            $fatal(1, "Board/handoff rejection modified state");
    endtask

    initial begin
        #12000000;
        $fatal(1, "UART snapshot watchdog");
    end
endmodule
