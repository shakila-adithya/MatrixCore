`timescale 1ns/1ps
module tb_uart_recovery_advanced;
    wire fast_done, normal_done;
    uart_verification_check #(.STEP(8),.BAUD(1000000)) fast(fast_done);
    uart_verification_check #(.STEP(8),.BAUD(115200)) normal(normal_done);
    initial begin wait(fast_done && normal_done); $display("ALL UART RECOVERY TESTS PASSED"); $finish; end
    initial begin #500_000_000; $fatal(1,"recovery watchdog timeout"); end
endmodule
