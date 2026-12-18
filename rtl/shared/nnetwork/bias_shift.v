`timescale 1ns/1ps

// Adds a bias to a sum, then shrinks the result by shifting its bits right.
module bias_shift (
    input  wire signed [31:0] accumulator,  //w1x1+w2x2.... part passed to here.
    input  wire signed [31:0] bias,
    input  wire        [4:0]  shift,
    output wire signed [31:0] result
);

    // add the bias (a fixed number the network learned)
    wire signed [31:0] biased = accumulator + bias;

    // shifting right by n bits divides by 2^n, which scales the number down
    assign result = biased >>> shift;  // reduces the number size

endmodule
