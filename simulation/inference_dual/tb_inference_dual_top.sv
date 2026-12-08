`timescale 1ns/1ps

module tb_inference_dual_top;
    localparam integer CLOCK_HZ = 160000, BAUD = 10000, CPB = CLOCK_HZ / BAUD;
    localparam [4:0] UP = 1, DOWN = 2, SAVE = 4, RUN = 8, RIGHT = 16;
    reg clk = 0;
    always #5 clk = ~clk;

    reg resetn = 0, uart_in = 1;
    reg [15:0] sw = 16'h8000;
    reg [4:0] buttons = UP;
    wire uart_out;
    wire [15:0] led;
    wire [7:0] an, segment;
    inference_dual_top #(.CLK_HZ(CLOCK_HZ), .BAUD(BAUD), .SWITCH_CYCLES(7),
                         .BUTTON_CYCLES(3), .DIGIT_ON_CYCLES(3)) dut (
        .CLK100MHZ(clk), .CPU_RESETN(resetn), .UART_TXD_IN(uart_in), .UART_RXD_OUT(uart_out),
        .SW(sw), .BTNU(buttons[0]), .BTND(buttons[1]), .BTNL(buttons[2]),
        .BTNC(buttons[3]), .BTNR(buttons[4]), .LED(led), .AN(an),
        .CA(segment[6]), .CB(segment[5]), .CC(segment[4]), .CD(segment[3]), .CE(segment[2]),
        .CF(segment[1]), .CG(segment[0]), .DP(segment[7])
    );

    task automatic tick(input integer cycles);
        repeat (cycles) @(negedge clk);
    endtask

    task automatic push(input [4:0] button);
        buttons = button;
        tick(10);
        buttons = 0;
        tick(8);
    endtask

    task automatic expect_inputs(input [31:0] inputs);
        if (dut.accepted_inputs !== inputs)
            $fatal(1, "Accepted inputs %h, expected %h", dut.accepted_inputs, inputs);
    endtask

    integer launches = 0;
    always @(posedge clk)
        if (dut.core_start)
            launches <= launches + 1;

    always @(negedge clk)
        if (resetn && (led[0] || !dut.state.result_current) && {led[5:3], led[1]} !== 0)
            $fatal(1, "Stale or busy prediction is visible");

    function automatic [47:0] cycle_fields(input [1:0] engine);
        case (engine)
            0: cycle_fields = {16'd98, 16'd98, 16'd198};
            1: cycle_fields = {16'd8, 16'd8, 16'd18};
            2: cycle_fields = {16'd14, 16'd14, 16'd30};
            default: cycle_fields = 0;
        endcase
    endfunction

    task automatic check_example(input [7:0] index, input [31:0] inputs,
                                 input [127:0] hidden, input [95:0] scores,
                                 input [1:0] decision);
        integer engine;
        reg [31:0] before_id;
        begin
            sw[10] = 1;
            sw[7:0] = index;
            tick(14);
            if (!dut.preview) $fatal(1, "Example must preview before acceptance");
            push(SAVE);
            expect_inputs(inputs);
            if (dut.preview) $fatal(1, "Example remained a preview after saving");
            for (engine = 0; engine < 3; engine = engine + 1) begin
                sw[9:8] = engine[1:0];
                tick(14);
                if (led[1]) $fatal(1, "Old result survived changed configuration");
                before_id = dut.state.result_id;
                push(RUN);
                tick(225);
                if (dut.state.result_id != before_id + 1 || dut.state.result_inputs !== inputs ||
                    dut.result_hidden !== hidden || dut.result_scores !== scores ||
                    dut.result_decision !== decision || dut.result_engine !== engine[1:0] ||
                    {dut.result_cycles_l2, dut.result_cycles_l1, dut.result_cycles_total}
                        !== cycle_fields(engine[1:0]))
                    $fatal(1, "Reference mismatch example %0d engine %0d", index, engine);
                if (!led[1] || led[5:3] !== (3'b001 << decision) || dut.page !== 7)
                    $fatal(1, "Wrong completion display or prediction LEDs");
            end
        end
    endtask

    task automatic send_byte(input [7:0] data);
        integer bit_index;
        begin
            uart_in = 0;
            tick(CPB);
            for (bit_index = 0; bit_index < 8; bit_index = bit_index + 1) begin
                uart_in = data[bit_index];
                tick(CPB);
            end
            uart_in = 1;
            tick(CPB);
        end
    endtask

    task automatic read_byte(output reg [7:0] data);
        integer bit_index;
        begin
            @(negedge uart_out);
            tick(CPB/2);
            if (uart_out !== 0) $fatal(1, "Bad response start bit");
            for (bit_index = 0; bit_index < 8; bit_index = bit_index + 1) begin
                tick(CPB);
                data[bit_index] = uart_out;
            end
            tick(CPB);
            if (uart_out !== 1) $fatal(1, "Bad response stop bit");
        end
    endtask

    task automatic check_legacy(input bit extended, input bit switch_during_response);
        localparam [31:0] INPUTS = 32'hD6D719DF;
        localparam [127:0] HIDDEN = {32'd45, -32'sd94, 32'd17, 32'd37};
        localparam [95:0] SCORES = {-32'sd2736, -32'sd1324, 32'd4118};
        reg [7:0] command, checksum, received;
        reg [287:0] payload;
        reg [1:0] engine;
        integer i, payload_size;
        begin
            command = extended ? 8'h6C : 8'h6B;
            engine = extended ? 0 : 2;
            payload_size = extended ? 36 : 29;
            payload = {cycle_fields(engine), 6'b0, engine, 8'd0, SCORES, HIDDEN};
            fork
                begin : send_request
                    reg [7:0] request_xor;
                    integer byte_index;
                    send_byte(8'hA5);
                    send_byte(command);
                    request_xor = 0;
                    if (extended) begin
                        send_byte({6'b0, engine});
                        request_xor = {6'b0, engine};
                    end
                    for (byte_index = 0; byte_index < 4; byte_index = byte_index + 1) begin
                        send_byte(INPUTS[8*byte_index +: 8]);
                        request_xor = request_xor ^ INPUTS[8*byte_index +: 8];
                    end
                    send_byte(request_xor);
                end
                begin : read_response
                    read_byte(received);
                    if (received !== command) $fatal(1, "Wrong legacy header");
                    if (switch_during_response) begin
                        sw[15] = 1;
                        tick(1);
                    end
                    read_byte(received);
                    if (received !== 8'hA5) $fatal(1, "Wrong second legacy header byte");
                    checksum = 0;
                    for (i = 0; i < payload_size; i = i + 1) begin
                        read_byte(received);
                        if (led[15] || received !== payload[8*i +: 8])
                            $fatal(1, "Wrong legacy payload or early handoff at byte %0d", i);
                        checksum = checksum ^ received;
                    end
                    read_byte(received);
                    if (led[15] || received !== checksum)
                        $fatal(1, "Legacy response checksum or final stop bit handoff");
                end
            join
            tick(20);
            expect_inputs(INPUTS);
            if (dut.result_scores !== SCORES || dut.page !== 7 || led[15] != switch_during_response)
                $fatal(1, "Legacy run did not update shared display state");
        end
    endtask

    integer i;
    reg [31:0] revision, state_revision, previous_id, frozen;
    initial begin
        tick(5);
        resetn = 1;
        tick(25);
        if (!led[15] || dut.state.feature !== 0 || !dut.switches_settled)
            $fatal(1, "Board source, held-button release, or switch-ready reset failure");
        buttons = 0;
        tick(10);

        buttons = UP; tick(1);
        buttons = 0; tick(1);
        buttons = UP; tick(2);
        buttons = 0; tick(8);
        if (dut.state.feature !== 0) $fatal(1, "Button bounce registered a false press");
        buttons = UP; tick(35);
        if (dut.state.feature !== 1) $fatal(1, "One held press must move one feature");
        buttons = 0; tick(8);
        push(DOWN);

        sw[7:0] = 8'h80;
        tick(3);
        if (dut.switches_settled || dut.switches[7:0] != 0)
            $fatal(1, "Switch bus qualified a transient change");
        tick(12);
        expect_inputs(0);
        if (!dut.preview || dut.switches[7:0] != 8'h80)
            $fatal(1, "Manual signed preview missing");
        push(SAVE);
        expect_inputs(32'h80);
        if (dut.preview) $fatal(1, "Manual save retained preview");

        push(UP);
        sw[7:0] = 8'h7F; tick(14); push(SAVE);
        expect_inputs(32'h7F80);
        push(UP);
        sw[7:0] = 8'hFF; tick(14); push(SAVE);
        expect_inputs(32'hFF7F80);
        push(UP);
        sw[7:0] = 8'h10; tick(14); push(SAVE);
        expect_inputs(32'h10FF7F80);
        if (dut.page !== 3) $fatal(1, "Display should show saved feature 4");
        for (i = 4; i < 12; i = i + 1) begin
            push(RIGHT);
            if (dut.page !== i[2:0]) $fatal(1, "Page navigation failed at %0d", i);
        end
        push(UP);
        if (dut.state.feature !== 0) $fatal(1, "Feature index must wrap");

        sw[7:0] = 8'h16;
        push(SAVE);
        if (dut.state.error_code != 3) $fatal(1, "Save accepted before switches settled");
        expect_inputs(32'h10FF7F80);
        push(SAVE | RUN);
        if (dut.state.error_code != 5 || launches != 0) $fatal(1, "Conflicting actions launched");

        sw[9:8] = 3; tick(14); push(RUN);
        if (!led[2] || dut.state.error_code != 1 || launches != 0)
            $fatal(1, "Reserved architecture started a run");
        sw[9:8] = 0; tick(14);
        push(RUN);
        if (!led[0]) $fatal(1, "Sequential run never became busy");
        frozen = dut.run_inputs;
        sw[7:0] = 8'h04; tick(14);
        push(SAVE);
        if (dut.state.error_code != 4 || dut.run_inputs !== frozen)
            $fatal(1, "Busy save corrupted frozen inputs");
        push(RUN);
        if (launches != 1) $fatal(1, "Busy run launched again");
        sw[9:8] = 1; tick(14);
        if (dut.run_engine !== 0 || dut.state.selected_engine !== 0)
            $fatal(1, "Selected engine updated while busy");
        tick(230);
        if (!dut.state.result_present || dut.state.result_current || dut.result_engine !== 0 ||
            dut.state.selected_engine !== 1 || dut.state.result_inputs !== frozen)
            $fatal(1, "Changed architecture should stale the completed frozen run");

        sw[10] = 1; sw[7:0] = 255; tick(14);
        push(SAVE);
        expect_inputs(32'h10FF7F80);
        if (dut.state.error_code != 2) $fatal(1, "Invalid example did not raise an error");

        `include "simulation/inference_dual/iris_examples_vectors.svh"

        force dut.result_scores = {64'd0, 32'h80000000};
        push(RIGHT); // C -> F1
        repeat (4) push(RIGHT); // F1 -> o1 high
        if (dut.page !== 4 || dut.low_page || !dut.has_low_page)
            $fatal(1, "Missing first wide score page");
        push(RIGHT);
        if (dut.page !== 4 || !dut.low_page) $fatal(1, "Missing low score page");
        push(RIGHT);
        if (dut.page !== 5 || dut.low_page) $fatal(1, "Wide score did not advance to o2");
        release dut.result_scores;

        revision = dut.state.config_revision;
        state_revision = dut.state.state_revision;
        push(SAVE);
        if (dut.state.config_revision !== revision || dut.state.state_revision !== state_revision || !led[1])
            $fatal(1, "Identical save changed configuration or result freshness");
        sw[10] = 0; sw[7:0] = 9; tick(14);
        if (!led[1] || dut.state.state_revision !== state_revision)
            $fatal(1, "A preview changed observable state");
        push(SAVE);
        if (led[1] || dut.state.result_current || !dut.state.result_present || led[5:3] ||
            dut.state.config_revision !== revision + 1 || dut.state.state_revision === state_revision)
            $fatal(1, "Input save did not stale the old result");
        sw[7:0] = 24; tick(14); push(SAVE);
        if (dut.state.result_current) $fatal(1, "Restoring an old input revived a stale result");

        sw[7:0] = 42; tick(14);
        resetn = 0; tick(8); resetn = 1; tick(25);
        expect_inputs(0);
        if (dut.page || dut.preview || dut.state.result_present)
            $fatal(1, "Reset during editing did not clear display and result");
        sw[9:8] = 0; tick(14);
        buttons = RUN; tick(15);
        if (!led[0]) $fatal(1, "Missing active inference before reset");
        resetn = 0; tick(8); resetn = 1; tick(250);
        if (dut.state.result_id || dut.state.result_present || led[0] || led[1] || led[5:3])
            $fatal(1, "Aborted inference produced a result or restarted on held button");
        buttons = 0; tick(8);

        push(RUN);
        sw[15] = 0; tick(14);
        if (!led[0] || !led[15] || !dut.handoff_pending || dut.state.board_requested)
            $fatal(1, "Board-to-PC handoff did not wait for the admitted run");
        tick(225);
        if (led[15] || dut.handoff_pending || !led[1] || dut.state.result_id != 1)
            $fatal(1, "Board-to-PC handoff lost the board result");
        sw[15] = 1; tick(14);

        previous_id = dut.state.result_id;
        send_byte(8'hA5); send_byte(8'h6B);
        repeat (5) send_byte(0);
        if (dut.state.result_id != previous_id || uart_out !== 1)
            $fatal(1, "Board Control accepted a legacy write");
        sw[15] = 0; tick(14);
        check_legacy(0, 0);
        check_legacy(1, 1);

        sw[15] = 0; tick(14);
        send_byte(8'hA5); send_byte(8'h6B); send_byte(8'hA5);
        if (dut.uart_idle) $fatal(1, "Partial legacy frame was not received");
        previous_id = dut.state.result_id;
        sw[15] = 1; tick(14);
        if (!dut.handoff_pending || led[15]) $fatal(1, "Partial frame must finish or expire before handoff");
        repeat (110) send_byte(8'h55);
        if (!led[15] || dut.handoff_pending || dut.state.result_id != previous_id)
            $fatal(1, "Noise stream starved the requested handoff");
        sw[15] = 0; tick(14); send_byte(8'hA5);
        sw[15] = 1; tick(20);
        if (led[15]) $fatal(1, "A partial header released its transaction early");
        tick(CLOCK_HZ/10 + 20);
        if (!led[15]) $fatal(1, "A lone UART header blocked control handoff");

        $display("DUAL BOARD CONTROL AND LEGACY UART TESTS PASSED");
        $finish;
    end

    initial begin
        #1000000;
        $fatal(1, "Board control timeout");
    end
endmodule
