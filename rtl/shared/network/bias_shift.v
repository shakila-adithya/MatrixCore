`timescale 1ns/1ps

// Adds the bias, then shifts right (arithmetic) to bring a big sum back to a small range.
module bias_shift (
    input  wire signed [31:0] accumulator,
    input  wire signed [31:0] bias,
    input  wire        [4:0]  shift,
    output wire signed [31:0] result
);

    wire signed [31:0] biased = accumulator + bias;

    assign result = biased >>> shift;

endmodule
