`timescale 1ns/1ps
module tb_uart_random_advanced;
    wire fast_done, normal_done;
    uart_verification_check #(.STEP(9),.BAUD(1000000)) fast(fast_done);
    uart_verification_check #(.STEP(9),.BAUD(115200)) normal(normal_done);
    wire seq_done, par_done;
    uart_verification_check #(.STEP(9),.BAUD(1000000),.ENGINE(0)) seq(seq_done);
    uart_verification_check #(.STEP(9),.BAUD(1000000),.ENGINE(1)) par(par_done);
    initial begin wait(fast_done && normal_done && seq_done && par_done); $display("ALL UART RANDOM TESTS PASSED"); $finish; end
    initial begin #500_000_000; $fatal(1,"random watchdog timeout"); end
endmodule
