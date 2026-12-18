`timescale 1ns/1ps

// Sends one byte over the serial cable, one bit at a time.
module uart_tx #(parameter CLK_HZ=100000000, BAUD=115200)(
    input wire clk,reset,start,input wire [7:0] data,
    output wire tx,output reg busy);
    // how many clock ticks one bit lasts
    localparam CPB=(CLK_HZ+BAUD/2)/BAUD;
    reg [9:0] shift;         // the full message: start bit, 8 data bits, stop bit
    integer count;           // counts ticks inside the current bit
    reg [3:0] bit_index;     // which bit we are sending
    // while busy send the current bit, otherwise the line stays high (idle)
    assign tx=busy?shift[bit_index]:1'b1;   //UART communication line stays HIGH when idle
    always @(posedge clk) begin
        if(reset) begin busy<=0; shift<=10'h3ff; count<=0; bit_index<=0; end
        else if(!busy) begin
            // start pulse: pack the byte with its start and stop bits and begin
            if(start) begin shift<={1'b1,data,1'b0}; count<=0; bit_index<=0; busy<=1; end
        end else if(count==CPB-1) begin
            // one bit is finished, go to the next, or stop after the last one
            count<=0;
            if(bit_index==9) busy<=0; else bit_index<=bit_index+1'b1;
        end else count<=count+1;
    end
endmodule
