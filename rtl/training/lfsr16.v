`timescale 1ns/1ps

// 16-bit linear feedback shift register: a cheap source of pseudo-random numbers.
// Taps 16, 14, 13, 11, so it runs through all 65535 non-zero values before repeating.
// The trainer uses it to give the network random starting weights.
//
//   load  copies `seed` into the register (a seed of 0 would lock up, so it becomes ACE1).
//   step  moves the register one position.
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
