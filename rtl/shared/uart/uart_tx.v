`timescale 1ns/1ps

// UART transmitter (8N1). Pulse start with a byte on data; busy is high while it is sent.
module uart_tx #(parameter CLK_HZ=100000000, BAUD=115200)(
    input wire clk,reset,start,input wire [7:0] data,
    output wire tx,output reg busy);
    localparam CPB=(CLK_HZ+BAUD/2)/BAUD;
    reg [9:0] shift;
    integer count;
    reg [3:0] bit_index;
    assign tx=busy?shift[bit_index]:1'b1;
    always @(posedge clk) begin
        if(reset) begin busy<=0; shift<=10'h3ff; count<=0; bit_index<=0; end
        else if(!busy) begin
            if(start) begin shift<={1'b1,data,1'b0}; count<=0; bit_index<=0; busy<=1; end
        end else if(count==CPB-1) begin
            count<=0;
            if(bit_index==9) busy<=0; else bit_index<=bit_index+1'b1;
        end else count<=count+1;
    end
endmodule
