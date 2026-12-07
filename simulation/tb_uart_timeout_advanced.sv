`timescale 1ns/1ps
module tb_uart_timeout_advanced #(parameter FULL_CLOCK=0);
    wire done;
    // Default: 1 MHz / 10 kbaud, same CPB as 100 MHz / 1 Mbaud.
    // FULL_CLOCK=1 exercises the actual 10-million-cycle timeout threshold.
    uart_verification_check #(.STEP(5),.CLK_HZ(FULL_CLOCK?100000000:1000000),
        .BAUD(FULL_CLOCK?1000000:10000)) check_one(done);
    initial begin wait(done); $display("ALL UART TIMEOUT TESTS PASSED"); $finish; end
    initial begin #2_000_000_000; $fatal(1,"timeout watchdog timeout"); end
endmodule
