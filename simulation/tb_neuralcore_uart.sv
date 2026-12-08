`timescale 1ns/1ps

// End-to-end test of neuralcore_top through its UART pins.
//
// A scaled-down clock keeps the timeout short: 1 MHz clock, 10 kbaud (100
// clocks per bit), timeout = CLK_HZ/10 = 100 000 clocks.
module tb_neuralcore_uart;
    import nn_reference_pkg::*;

    localparam CLK_HZ = 1000000;
    localparam BAUD   = 10000;
    localparam CPB    = CLK_HZ / BAUD;
    localparam TIMEOUT_CYCLES = CLK_HZ / 10;

    reg clk = 1'b0;
    always #500 clk = ~clk;

    reg  resetn = 1'b0;
    reg  rx = 1'b1;
    wire tx;
    wire [2:0] led;

    neuralcore_top #(.CLK_HZ(CLK_HZ), .BAUD(BAUD), .ENGINE(2)) dut (
        .CLK100MHZ(clk), .CPU_RESETN(resetn),
        .UART_TXD_IN(rx), .UART_RXD_OUT(tx), .LED(led)
    );

    wire [127:0] w1, w2;
    nn_weights_rom rom (.layer1_weights(w1), .layer2_weights(w2));

    // ---- Monitor: collects every byte the board transmits -------------
    reg  [7:0] observed [0:63];
    integer    received = 0;
    wire [7:0] mon_data;
    wire       mon_valid, mon_error;

    uart_rx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) monitor (
        .clk(clk), .reset(!resetn), .rx(tx),
        .data(mon_data), .valid(mon_valid), .frame_error(mon_error)
    );

    always @(posedge clk) begin
        if (!resetn) begin
            received <= 0;
        end else begin
            if (mon_error) $fatal(1, "TX framing error");
            if (mon_valid) begin
                if (received >= 28) $fatal(1, "Extra TX byte");
                observed[received] <= mon_data;
                received <= received + 1;
            end
        end
    end

    // ---- Sending --------------------------------------------------------
    task automatic send_byte(input [7:0] data);
        integer bitno;
        begin
            @(negedge clk); rx = 1'b0;
            repeat (CPB) @(negedge clk);
            for (bitno = 0; bitno < 8; bitno = bitno + 1) begin
                rx = data[bitno];
                repeat (CPB) @(negedge clk);
            end
            rx = 1'b1;
            repeat (CPB) @(negedge clk);
        end
    endtask

    task automatic send_request(input [31:0] x, input bit corrupt);
        reg [7:0] sum;
        integer i;
        begin
            sum = 8'd0;
            send_byte(8'hA5);
            send_byte(8'h6B);
            for (i = 0; i < 4; i = i + 1) begin
                send_byte(x[8*i +: 8]);
                sum = sum ^ x[8*i +: 8];
            end
            send_byte(corrupt ? (sum ^ 8'h01) : sum);
        end
    endtask

    // ---- Checking -------------------------------------------------------
    integer requests = 0;

    task automatic check_response(input [31:0] x);
        logic [199:0] expected;
        reg   [7:0]   sum;
        integer       i;
        begin
            expected = expected_payload(x, w1, w2);
            wait (received == 28);
            repeat (50) @(negedge clk);
            if (observed[0] !== 8'h6B || observed[1] !== 8'hA5)
                $fatal(1, "Response header wrong for x=%h", x);
            sum = 8'd0;
            for (i = 0; i < 25; i = i + 1) begin
                if (observed[2+i] !== expected[8*i +: 8])
                    $fatal(1, "x=%h payload byte %0d expected %h got %h",
                           x, i, expected[8*i +: 8], observed[2+i]);
                sum = sum ^ observed[2+i];
            end
            if (observed[27] !== sum) $fatal(1, "Response checksum wrong for x=%h", x);
            if (led !== 3'b010) $fatal(1, "LEDs after success should be 010, got %b", led);
            requests = requests + 1;
            @(negedge clk);
            received = 0;
        end
    endtask

    task automatic expect_silence(input string what);
        begin
            repeat (CPB * 20) @(negedge clk);
            if (received !== 0) $fatal(1, "%s: board answered but should not have", what);
        end
    endtask

    task automatic reset_board;
        begin
            @(negedge clk); resetn = 1'b0;
            repeat (5) @(negedge clk);
            resetn = 1'b1;
            repeat (10) @(negedge clk);
            received = 0;
        end
    endtask

    // ---- Scenarios ------------------------------------------------------
    localparam [31:0] RAINY = {8'd1, 8'hFF, 8'd2, 8'd3};  // 3, 2, -1, 1
    localparam [31:0] SUNNY = {8'd0, 8'd2, 8'hFE, 8'hFD}; // -3, -2, 2, 0

    integer i;
    reg [31:0] x;

    initial begin
        repeat (5) @(negedge clk);
        resetn = 1'b1;
        repeat (10) @(negedge clk);

        // 1. a valid request
        send_request(RAINY, 1'b0);
        check_response(RAINY);

        // 2. wrong checksum is rejected and flagged, then a good one works
        send_request(SUNNY, 1'b1);
        expect_silence("bad checksum");
        if (led !== 3'b100) $fatal(1, "Bad checksum should light the error LED, got %b", led);
        send_request(SUNNY, 1'b0);
        check_response(SUNNY);

        // 3. junk before the header is skipped
        send_byte(8'h00);
        send_byte(8'hA5);
        send_byte(8'hA5);   // a repeated first header byte is still fine
        send_byte(8'h13);   // not a second header byte: start over
        send_byte(8'hFF);
        send_request(RAINY, 1'b0);
        check_response(RAINY);

        // 4. a request that stalls half way times out, then recovery works
        send_byte(8'hA5);
        send_byte(8'h6B);
        send_byte(8'h01);
        send_byte(8'h02);
        repeat (TIMEOUT_CYCLES + 2000) @(negedge clk);
        if (led !== 3'b100) $fatal(1, "Timeout should light the error LED, got %b", led);
        if (received !== 0) $fatal(1, "Timed-out request must not be answered");
        send_request(SUNNY, 1'b0);
        check_response(SUNNY);

        // 5. reset while the answer is being sent, then a fresh request works
        send_request(RAINY, 1'b0);
        wait (received >= 5);
        reset_board();
        if (led !== 3'b000) $fatal(1, "LEDs should be clear after reset, got %b", led);
        expect_silence("after reset");
        send_request(SUNNY, 1'b0);
        check_response(SUNNY);

        // 6. back-to-back requests with random inputs
        for (i = 0; i < 12; i = i + 1) begin
            x = $urandom;
            send_request(x, 1'b0);
            check_response(x);
        end

        $display("ALL NEURALCORE UART TESTS PASSED: %0d requests answered", requests);
        $finish;
    end

    initial begin
        #4000000000;
        $fatal(1, "NeuralCore UART testbench timeout");
    end
endmodule
