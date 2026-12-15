`timescale 1ns/1ps

// Add a bias, then shift right to bring the value back to a small range.
//
// A layer result is a sum of many 8-bit products, so it is much larger than 8 bits.
// Adding the neuron's bias and shifting right by a fixed amount (a divide by 2^shift)
// puts the value back on the scale that the next layer expects.
//
// The shift is arithmetic: the sign is kept, so -5 >>> 1 = -3 (rounds towards minus
// infinity). The Python reference model uses the same rule.
module bias_shift (
    input  wire signed [31:0] accumulator,
    input  wire signed [31:0] bias,
    input  wire        [4:0]  shift,
    output wire signed [31:0] result
);

    wire signed [31:0] biased = accumulator + bias;

    assign result = biased >>> shift;

endmodule
