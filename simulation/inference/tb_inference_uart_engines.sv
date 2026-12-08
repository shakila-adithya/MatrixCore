`timescale 1ns/1ps

// The bitstream with all three engines (ENGINE = 3), tested through its UART pins.
// Request A5 6C | engine x0..x3 | xor is answered by 6C A5 | 36 payload bytes | xor, where the
// payload holds the usual result, the engine that ran and the clock cycles the hardware counted.
// The classic request (A5 6B ...) must still work and runs the systolic engine.
//
// Clock cycles must be: layers 98 / 8 / 14 each (sequential / parallel / systolic) and 198 / 18 / 30
// for the whole run. These are the same numbers the Python host and the web page expect.
module tb_inference_uart_engines;
    import nn_vectors_pkg::*;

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

    inference_top #(.CLK_HZ(CLK_HZ), .BAUD(BAUD), .ENGINE(3)) dut (
        .CLK100MHZ(clk), .CPU_RESETN(resetn),
        .UART_TXD_IN(rx), .UART_RXD_OUT(tx), .LED(led)
    );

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
                if (received >= 39) $fatal(1, "Extra TX byte");
                observed[received] <= mon_data;
                received <= received + 1;
            end
        end
    end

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

    // engine < 0 sends the classic request
    task automatic send_request(input int engine, input [31:0] x, input bit corrupt);
        reg [7:0] sum;
        integer i;
        begin
            sum = 8'd0;
            send_byte(8'hA5);
            send_byte(engine < 0 ? 8'h6B : 8'h6C);
            if (engine >= 0) begin
                send_byte(engine[7:0]);
                sum = engine[7:0];
            end
            for (i = 0; i < 4; i = i + 1) begin
                send_byte(x[8*i +: 8]);
                sum = sum ^ x[8*i +: 8];
            end
            send_byte(corrupt ? (sum ^ 8'h01) : sum);
        end
    endtask

    integer requests = 0;

    function automatic int layer_cycles(input int engine);
        layer_cycles = (engine == 0) ? 98 : (engine == 1) ? 8 : 14;
    endfunction

    // The answer to an extended request for vector `index` on `engine`.
    task automatic check_extended(input int engine, input int index);
        logic [8*29-1:0] expected;
        reg   [7:0] sum;
        integer     i;
        integer     total;
        begin
            expected = {expected_class(index), expected_scores(index), expected_hidden(index)};
            wait (received == 39);
            repeat (50) @(negedge clk);
            if (observed[0] !== 8'h6C || observed[1] !== 8'hA5)
                $fatal(1, "extended header wrong (engine %0d vector %0d)", engine, index);
            sum = 8'd0;
            for (i = 0; i < 29; i = i + 1) begin
                if (observed[2+i] !== expected[8*i +: 8])
                    $fatal(1, "engine %0d vector %0d payload byte %0d expected %h got %h",
                           engine, index, i, expected[8*i +: 8], observed[2+i]);
            end
            for (i = 0; i < 36; i = i + 1) sum = sum ^ observed[2+i];
            if (observed[38] !== sum) $fatal(1, "extended checksum wrong");
            if (observed[2+29] !== engine[7:0]) $fatal(1, "engine byte %0d, expected %0d", observed[2+29], engine);
            total = {observed[2+31], observed[2+30]};
            if (total !== 2 * layer_cycles(engine) + 2 ||
                {observed[2+33], observed[2+32]} !== layer_cycles(engine) ||
                {observed[2+35], observed[2+34]} !== layer_cycles(engine))
                $fatal(1, "engine %0d cycles: total %0d l1 %0d l2 %0d", engine, total,
                       {observed[2+33], observed[2+32]}, {observed[2+35], observed[2+34]});
            if (led !== 3'b010) $fatal(1, "LEDs after success should be 010, got %b", led);
            requests = requests + 1;
            @(negedge clk);
            received = 0;
        end
    endtask

    task automatic check_classic(input int index);
        logic [8*29-1:0] expected;
        integer i;
        begin
            expected = {expected_class(index), expected_scores(index), expected_hidden(index)};
            wait (received == 32);
            repeat (50) @(negedge clk);
            if (observed[0] !== 8'h6B || observed[1] !== 8'hA5) $fatal(1, "classic header wrong");
            for (i = 0; i < 29; i = i + 1)
                if (observed[2+i] !== expected[8*i +: 8])
                    $fatal(1, "classic vector %0d payload byte %0d wrong", index, i);
            repeat (CPB * 20) @(negedge clk);
            if (received !== 32) $fatal(1, "classic answer must be 32 bytes, got %0d", received);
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

    integer e, i;
    int index;

    initial begin
        repeat (5) @(negedge clk);
        resetn = 1'b1;
        repeat (10) @(negedge clk);

        // 1. every engine on a few flowers
        for (e = 0; e < 3; e = e + 1) begin
            for (i = 0; i < 3; i = i + 1) begin
                index = e * 40 + i * 53 + 5;
                send_request(e, vector_input(index), 1'b0);
                check_extended(e, index);
            end
        end

        // 2. the classic request still works, and runs the systolic engine
        send_request(-1, vector_input(70), 1'b0);
        check_classic(70);

        // 3. engine number 3 is refused and flagged; a good request afterwards works
        send_request(3, vector_input(10), 1'b0);
        expect_silence("engine 3");
        if (led !== 3'b100) $fatal(1, "bad engine should light the error LED, got %b", led);
        send_request(1, vector_input(10), 1'b0);
        check_extended(1, 10);

        // 4. wrong checksum on an extended request
        send_request(0, vector_input(20), 1'b1);
        expect_silence("bad checksum");
        if (led !== 3'b100) $fatal(1, "bad checksum should light the error LED, got %b", led);
        send_request(0, vector_input(20), 1'b0);
        check_extended(0, 20);

        // 5. a stalled extended request times out, then recovery works
        send_byte(8'hA5);
        send_byte(8'h6C);
        send_byte(8'h02);
        send_byte(8'h01);
        repeat (TIMEOUT_CYCLES + 2000) @(negedge clk);
        if (led !== 3'b100) $fatal(1, "timeout should light the error LED, got %b", led);
        if (received !== 0) $fatal(1, "timed-out request must not be answered");
        send_request(2, vector_input(30), 1'b0);
        check_extended(2, 30);

        // 6. switching engine on every request
        for (i = 0; i < 9; i = i + 1) begin
            index = (i * 37 + 11) % VECTOR_COUNT;
            send_request(i % 3, vector_input(index), 1'b0);
            check_extended(i % 3, index);
        end

        $display("ALL ENGINE-SELECT UART TESTS PASSED: %0d requests answered", requests);
        $finish;
    end

    initial begin
        #4000000000;
        $fatal(1, "engine-select UART testbench timeout");
    end
endmodule
