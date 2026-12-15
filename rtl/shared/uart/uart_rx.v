`timescale 1ns/1ps

// UART receiver (8N1). Gives one byte on data with a valid pulse, or frame_error if the stop bit is wrong.
module uart_rx #(parameter CLK_HZ=100000000, BAUD=115200)(
    input wire clk,reset,rx, output reg [7:0] data,output reg valid,frame_error);
    localparam CPB=(CLK_HZ+BAUD/2)/BAUD;
    localparam IDLE=0,START=1,BITS=2,STOP=3;
    (* ASYNC_REG="TRUE" *) reg [1:0] sync;
    reg [1:0] state;
    integer count;
    reg [2:0] bit_index;
    reg [7:0] shift;
    // synchronise the rx pin (it is asynchronous)
    always @(posedge clk) begin
        if(reset) sync<=2'b11; else sync<={sync[0],rx};
    end
    always @(posedge clk) begin
        if(reset) begin state<=IDLE; count<=0; bit_index<=0; shift<=0; data<=0; valid<=0; frame_error<=0; end
        else begin
            valid<=0; frame_error<=0;
            case(state)
                IDLE: if(!sync[1]) begin count<=0; state<=START; end
                START: if(count==CPB/2-1) begin
                    count<=0; bit_index<=0;
                    if(!sync[1]) state<=BITS; else state<=IDLE;
                end else count<=count+1;
                BITS: if(count==CPB-1) begin
                    count<=0; shift[bit_index]<=sync[1];
                    if(bit_index==7) state<=STOP; else bit_index<=bit_index+1'b1;
                end else count<=count+1;
                STOP: if(count==CPB-1) begin
                    count<=0; state<=IDLE;
                    if(sync[1]) begin data<=shift; valid<=1; end else frame_error<=1;
                end else count<=count+1;
                default: state<=IDLE;
            endcase
        end
    end
endmodule
