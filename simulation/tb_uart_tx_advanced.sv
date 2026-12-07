`timescale 1ns/1ps

module uart_tx_checker #(parameter integer BAUD=115200)(output reg finished=0);
    localparam integer CLK_HZ=100000000;
    localparam integer CPB=(CLK_HZ+BAUD/2)/BAUD;
    reg clk=0;
    always #5 clk=~clk;
    reg reset=1, start=0;
    reg [7:0] data=0;
    wire tx, busy;
    uart_tx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) dut
        (.clk(clk), .reset(reset), .start(start), .data(data), .tx(tx), .busy(busy));

    task automatic check_idle;
        begin
            if (tx !== 1'b1 || busy !== 1'b0)
                $fatal(1,"BAUD=%0d expected idle, tx=%b busy=%b",BAUD,tx,busy);
        end
    endtask

    // Called on a falling edge. Drive stimuli there and sample after rising edges.
    task automatic check_frame(input [7:0] value, input bit inject_start);
        reg [9:0] expected;
        integer c;
        begin
            check_idle();
            expected={1'b1,value,1'b0};
            data=value; start=1;
            @(negedge clk);
            start=0;
            data=~value; // Input changes must not alter the captured byte.
            for (c=0; c<10*CPB; c=c+1) begin
                if (busy !== 1'b1 || tx !== expected[c/CPB])
                    $fatal(1,"BAUD=%0d byte=%02h cycle=%0d bit=%0d expected=%b got=%b busy=%b",
                           BAUD,value,c,c/CPB,expected[c/CPB],tx,busy);
                // A one-clock start pulse inside an active frame must be ignored.
                if (inject_start && c==2*CPB+1) start=1;
                if (inject_start && c==2*CPB+2) start=0;
                @(negedge clk);
            end
            check_idle();
            if (inject_start) begin
                // No queued/replayed request after the original byte.
                repeat (5) begin @(negedge clk); check_idle(); end
            end
        end
    endtask

    integer i;
    initial begin
        repeat (3) @(negedge clk);
        check_idle(); reset=0;
        repeat (3) begin @(negedge clk); check_idle(); end

        // Every possible byte; all bit cells checked for exact CPB duration.
        // Adjacent ordinary calls start at the earliest idle acceptance edge.
        for (i=0; i<256; i=i+1)
            check_frame(i[7:0], i==0 || i==165 || i==255);
        $display("PASS TX BAUD=%0d CPB=%0d all 256 byte frames",BAUD,CPB);
        $display("PASS TX BAUD=%0d data capture, consecutive frames, 3 busy-start pulses",BAUD);

        // Abort a frame in its data region. Synchronous reset has priority over start.
        check_idle(); data=8'hA5; start=1;
        @(negedge clk); start=0;
        repeat (3*CPB) @(negedge clk);
        if (busy !== 1'b1) $fatal(1,"BAUD=%0d frame not active before reset",BAUD);
        reset=1; start=1;
        @(negedge clk); check_idle();
        start=0; reset=0;
        repeat (5) begin @(negedge clk); check_idle(); end
        check_frame(8'h96,0);
        repeat (5) begin @(negedge clk); check_idle(); end
        $display("PASS TX BAUD=%0d reset abort and recovery",BAUD);
        finished=1;
    end
endmodule

module tb_uart_tx_advanced;
    wire default_done, fast_done;
    uart_tx_checker #(.BAUD(115200)) real_baud(default_done);
    uart_tx_checker #(.BAUD(1000000)) fast_baud(fast_done);
    initial begin
        wait(default_done && fast_done);
        $display("ALL UART TX ADVANCED TESTS PASSED: 512 byte frames, 2 reset recovery frames");
        $finish;
    end
    initial begin
        #30000000;
        $fatal(1,"UART TX watchdog timeout");
    end
endmodule
