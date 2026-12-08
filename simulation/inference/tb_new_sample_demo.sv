`timescale 1ns/1ps

// Demo: what the board does with a new flower. The made-up flower (not in the data set) is
// sent through the real pins of inference_top at the real clock and baud rate (100 MHz,
// 115200), exactly like software/inference/run_inference.py --new-sample --port COMx.
// The printed answer is checked against the Python model (nn_vectors_pkg).
module tb_new_sample_demo;
    import nn_vectors_pkg::*;

    localparam CLK_HZ = 100000000;
    localparam BAUD   = 115200;
    localparam CPB    = CLK_HZ / BAUD;       // clocks per UART bit
    localparam RESPONSE_BYTES = 32;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg  resetn = 1'b0;
    reg  rx = 1'b1;
    wire tx;
    wire [15:0] led_all;
    wire [2:0]  led = board.ctl_status;   // {error, success, busy} of the UART controller

    inference_top #(.CLK_HZ(CLK_HZ), .BAUD(BAUD), .ENGINE(2)) board (
        .CLK100MHZ(clk), .CPU_RESETN(resetn),
        .UART_TXD_IN(rx), .UART_RXD_OUT(tx), .LED(led_all),
        .BTNC(1'b0), .BTNU(1'b0), .BTND(1'b0), .BTNL(1'b0), .BTNR(1'b0), .SW(16'd0),
        .SEG(), .DP(), .AN()
    );

    // Receives what the board transmits, like the PC's serial port.
    reg  [7:0] reply [0:RESPONSE_BYTES-1];
    integer    received = 0;
    wire [7:0] mon_data;
    wire       mon_valid;
    uart_rx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) pc_side (
        .clk(clk), .reset(!resetn), .rx(tx),
        .data(mon_data), .valid(mon_valid), .frame_error()
    );
    always @(posedge clk) if (mon_valid && received < RESPONSE_BYTES) begin
        reply[received] <= mon_data;
        received <= received + 1;
    end

    task automatic send_byte(input [7:0] data);
        integer bitno;
        begin
            rx = 1'b0;
            repeat (CPB) @(posedge clk);
            for (bitno = 0; bitno < 8; bitno = bitno + 1) begin
                rx = data[bitno];
                repeat (CPB) @(posedge clk);
            end
            rx = 1'b1;
            repeat (CPB) @(posedge clk);
        end
    endtask

    reg  [31:0]  x;
    reg  [7:0]   sum;
    reg  [127:0] hidden;
    reg  [95:0]  scores;
    reg  [7:0]   species;
    integer      i;
    string       names [0:2] = '{"setosa", "versicolor", "virginica"};

    initial begin
        repeat (10) @(posedge clk);
        resetn = 1'b1;
        repeat (20) @(posedge clk);

        x = vector_input(NEW_SAMPLE_INDEX);
        $display("New flower, network inputs (int8): %0d %0d %0d %0d",
                 $signed(x[7:0]), $signed(x[15:8]), $signed(x[23:16]), $signed(x[31:24]));

        sum = 8'd0;
        send_byte(8'hA5);
        send_byte(8'h6B);
        for (i = 0; i < 4; i = i + 1) begin
            send_byte(x[8*i +: 8]);
            sum = sum ^ x[8*i +: 8];
        end
        send_byte(sum);

        wait (received == RESPONSE_BYTES);
        repeat (100) @(posedge clk);

        for (i = 0; i < 16; i = i + 1) hidden[8*i +: 8] = reply[2 + i];
        for (i = 0; i < 12; i = i + 1) scores[8*i +: 8] = reply[18 + i];
        species = reply[30];

        $display("Board answer: hidden  %0d %0d %0d %0d",
                 $signed(hidden[31:0]), $signed(hidden[63:32]), $signed(hidden[95:64]), $signed(hidden[127:96]));
        $display("Board answer: scores  %0d %0d %0d",
                 $signed(scores[31:0]), $signed(scores[63:32]), $signed(scores[95:64]));
        $display("Board answer: species %0d = %s", species, names[species]);

        if (hidden !== expected_hidden(NEW_SAMPLE_INDEX) ||
            scores !== expected_scores(NEW_SAMPLE_INDEX) ||
            species !== expected_class(NEW_SAMPLE_INDEX))
            $fatal(1, "Board answer differs from the Python model");

        $display("NEW SAMPLE DEMO PASSED: the board says %s, same as the Python model", names[species]);
        $finish;
    end

    initial begin
        #100000000;   // 100 ms of simulated time
        $fatal(1, "Demo timeout");
    end
endmodule
