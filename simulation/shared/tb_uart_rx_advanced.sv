`timescale 1ns/1ps

module uart_rx_checker #(parameter integer BAUD=115200)(output reg finished=0);
    localparam integer CLK_HZ=100000000;
    localparam integer CPB=(CLK_HZ+BAUD/2)/BAUD;
    localparam integer DELTA=CPB/50; // approximately 2% bit-period variation
    reg clk=0;
    always #5 clk=~clk;
    reg reset=1, rx=1;
    wire [7:0] data;
    wire valid, frame_error;
    uart_rx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) dut
        (.clk(clk), .reset(reset), .rx(rx), .data(data),
         .valid(valid), .frame_error(frame_error));

    integer received=0, errors=0;
    reg [7:0] last_data=0, previous_data=0;
    reg previous_valid=0, previous_error=0;
    // Sample settled outputs independently of the serial stimulus.
    always @(negedge clk) begin
        if (reset) begin
            if (valid !== 0 || frame_error !== 0 || data !== 8'h00)
                $fatal(1,"BAUD=%0d reset outputs incorrect",BAUD);
            previous_valid=0; previous_error=0; previous_data=0;
        end else begin
            if ((valid !== 0 && valid !== 1) ||
                (frame_error !== 0 && frame_error !== 1))
                $fatal(1,"BAUD=%0d unknown status",BAUD);
            if ((valid && frame_error) || (valid && previous_valid) ||
                (frame_error && previous_error))
                $fatal(1,"BAUD=%0d status pulse violation",BAUD);
            if (!valid && data !== previous_data)
                $fatal(1,"BAUD=%0d data changed without valid",BAUD);
            if (valid) begin received=received+1; last_data=data; end
            if (frame_error) errors=errors+1;
            previous_valid=valid; previous_error=frame_error; previous_data=data;
        end
    end

    // Drive 1 ns after falling edge; receiver samples at rising edges.
    task automatic hold_bit(input bit value, input integer cycles);
        begin
            rx=value;
            repeat(cycles) @(negedge clk);
            #1;
        end
    endtask

    task automatic frame(input [7:0] value, input integer period_cycles,
                         input bit stop_ok);
        integer k;
        begin
            hold_bit(0,period_cycles);
            for(k=0;k<8;k=k+1) hold_bit(value[k],period_cycles);
            hold_bit(stop_ok,period_cycles);
            rx=1;
        end
    endtask

    task automatic good_frame(input [7:0] value,input integer period_cycles);
        integer r,e;
        begin
            r=received; e=errors;
            frame(value,period_cycles,1);
            if(received != r+1 || errors != e || last_data !== value)
                $fatal(1,"BAUD=%0d period=%0d expected=%02h got=%02h received_delta=%0d error_delta=%0d",
                       BAUD,period_cycles,value,last_data,received-r,errors-e);
        end
    endtask

    task automatic quiet(input integer cycles);
        integer r,e;
        begin
            r=received; e=errors;
            hold_bit(1,cycles);
            if(received != r || errors != e)
                $fatal(1,"BAUD=%0d unexpected event while idle",BAUD);
        end
    endtask

    task automatic bad_frame(input [7:0] value);
        integer r,e;
        begin
            r=received; e=errors;
            frame(value,CPB,0);
            quiet(2*CPB);
            if(received != r || errors != e+1)
                $fatal(1,"BAUD=%0d bad stop expected one error and no valid",BAUD);
        end
    endtask

    integer i,r,e;
    initial begin
        repeat(3) @(negedge clk); #1;
        reset=0;
        quiet(2*CPB);
        // All byte values, with no extra idle gap beyond the stop bit.
        for(i=0;i<256;i=i+1) good_frame(i[7:0],CPB);
        quiet(2*CPB);
        $display("PASS RX BAUD=%0d CPB=%0d all 256 consecutive byte frames",BAUD,CPB);

        // Approximate +/-2% sender bit period (not an exhaustive tolerance sweep).
        good_frame(8'h55,CPB-DELTA); good_frame(8'hA6,CPB-DELTA);
        good_frame(8'hAA,CPB+DELTA); good_frame(8'h59,CPB+DELTA);
        quiet(2*CPB);
        $display("PASS RX BAUD=%0d four baud-mismatch frames",BAUD);

        // Short start glitch must be rejected before mid-start sampling.
        r=received; e=errors;
        hold_bit(0,CPB/4); quiet(12*CPB);
        if(received != r || errors != e)
            $fatal(1,"BAUD=%0d false start not rejected",BAUD);
        good_frame(8'h96,CPB);
        $display("PASS RX BAUD=%0d false start rejection and recovery",BAUD);

        // A full low stop bit must produce a frame_error pulse, never valid.
        bad_frame(8'h00); good_frame(8'hA5,CPB);
        bad_frame(8'hFF); good_frame(8'h3C,CPB);
        $display("PASS RX BAUD=%0d two framing errors and two recovery frames",BAUD);

        // Abort an incomplete frame by synchronous reset; no phantom byte.
        r=received; e=errors;
        hold_bit(0,CPB); hold_bit(1,CPB); hold_bit(0,CPB);
        reset=1; hold_bit(1,3); reset=0;
        quiet(12*CPB);
        if(received != r || errors != e || data !== 8'h00)
            $fatal(1,"BAUD=%0d reset abort/recovery failure",BAUD);
        good_frame(8'h69,CPB); quiet(2*CPB);
        $display("PASS RX BAUD=%0d reset abort and recovery",BAUD);
        if(received != 264 || errors != 2)
            $fatal(1,"BAUD=%0d totals mismatch received=%0d errors=%0d",BAUD,received,errors);
        finished=1;
    end
endmodule

module tb_uart_rx_advanced;
    wire default_done, fast_done;
    uart_rx_checker #(.BAUD(115200)) real_baud(default_done);
    uart_rx_checker #(.BAUD(1000000)) fast_baud(fast_done);
    initial begin
        wait(default_done && fast_done);
        $display("ALL UART RX ADVANCED TESTS PASSED: 528 valid frames, 4 framing errors, 2 false starts, 2 reset aborts");
        $finish;
    end
    initial begin
        #35000000;
        $fatal(1,"UART RX watchdog timeout");
    end
endmodule
