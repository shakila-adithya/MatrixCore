`timescale 1ns/1ps
module tb_uart_consecutive_advanced;
    wire fast_done, normal_done;
    uart_verification_check #(.STEP(6),.BAUD(1000000)) fast(fast_done);
    uart_verification_check #(.STEP(6),.BAUD(115200)) normal(normal_done);
    initial begin wait(fast_done && normal_done); $display("ALL UART CONSECUTIVE TESTS PASSED"); $finish; end
    initial begin #500_000_000; $fatal(1,"consecutive watchdog timeout"); end
endmodule
