`timescale 1ns/1ps

// Squeezes a big number into 8 bits: negative becomes 0, big becomes 127.
module relu_clamp (
    input  wire signed [31:0] value,
    output wire        [7:0]  activated
);

    assign activated = value[31]          ? 8'd0   :   // top bit is 1 = negative, so output 0
                       (value > 32'sd127) ? 8'd127 :   // too big for 8 bits, so cap at 127
                                            value[7:0]; // otherwise keep it as it is

endmodule
