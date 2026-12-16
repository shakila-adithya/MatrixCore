`timescale 1ns/1ps

// Random number maker. The trainer uses it to pick random starting weights.
module lfsr16 (
    input  wire        clk,
    input  wire        reset,
    input  wire        load,   // put in a starting number (seed)
    input  wire [15:0] seed,
    input  wire        step,   // move to the next random number
    output reg  [15:0] state   // the current random number
);

    // mix a few bits of the number with XOR to make the new bit
    wire feedback = state[15] ^ state[13] ^ state[12] ^ state[10];

    always @(posedge clk) begin
        if (reset)
            state <= 16'hACE1;                            // a fixed start value
        else if (load)
            state <= (seed == 16'd0) ? 16'hACE1 : seed;   // all zeros would get stuck, so avoid it
        else if (step)
            state <= {state[14:0], feedback};             // shift left and add the new bit at the end
    end

endmodule
