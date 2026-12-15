`timescale 1ns/1ps

// 16-bit pseudo-random number generator. The trainer uses it for the random starting weights.
// load copies in a seed (0 becomes ACE1), step moves it on by one.
module lfsr16 (
    input  wire        clk,
    input  wire        reset,
    input  wire        load,
    input  wire [15:0] seed,
    input  wire        step,
    output reg  [15:0] state
);

    wire feedback = state[15] ^ state[13] ^ state[12] ^ state[10];

    always @(posedge clk) begin
        if (reset)
            state <= 16'hACE1;
        else if (load)
            state <= (seed == 16'd0) ? 16'hACE1 : seed;
        else if (step)
            state <= {state[14:0], feedback};
    end

endmodule
