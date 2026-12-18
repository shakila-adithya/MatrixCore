`timescale 1ns/1ps

// Receives one byte from the serial cable. valid pulses when a good byte arrives.
module uart_rx #(parameter CLK_HZ=100000000, BAUD=115200)(
    input wire clk,reset,rx, output reg [7:0] data,output reg valid,frame_error);
    // how many clock ticks one bit lasts
    localparam CPB=(CLK_HZ+BAUD/2)/BAUD;  //clock cycles per bit
    // the steps: wait, check the start bit, read 8 bits, check the stop bit
    localparam IDLE=0,START=1,BITS=2,STOP=3;
    (* ASYNC_REG="TRUE" *) reg [1:0] sync;
    reg [1:0] state;
    integer count;           // counts ticks inside the current bit
    reg [2:0] bit_index;     // which of the 8 bits we are reading
    reg [7:0] shift;         // the byte being built
    // the rx pin changes at any time, so pass it through two registers to make it safe
    always @(posedge clk) begin         //synchrnize incoming data
        if(reset) sync<=2'b11; else sync<={sync[0],rx};
    end
    always @(posedge clk) begin
        if(reset) begin state<=IDLE; count<=0; bit_index<=0; shift<=0; data<=0; valid<=0; frame_error<=0; end
        else begin
            valid<=0; frame_error<=0;   // these are one-clock pulses
            case(state)
                // line goes low = a start bit has begun
                IDLE: if(!sync[1]) begin count<=0; state<=START; end
                // wait half a bit, check it is still low (a real start, not noise)
                START: if(count==CPB/2-1) begin
                    count<=0; bit_index<=0;
                    if(!sync[1]) state<=BITS; else state<=IDLE;
                end else count<=count+1;
                // read each bit in the middle of its time slot
                BITS: if(count==CPB-1) begin
                    count<=0; shift[bit_index]<=sync[1];
                    if(bit_index==7) state<=STOP; else bit_index<=bit_index+1'b1;
                end else count<=count+1;
                // the stop bit must be high, if so the byte is good, if not it is an error
                STOP: if(count==CPB-1) begin
                    count<=0; state<=IDLE;
                    if(sync[1]) begin data<=shift; valid<=1; end else frame_error<=1;
                end else count<=count+1;
                default: state<=IDLE;
            endcase
        end
    end
endmodule
