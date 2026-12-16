`timescale 1ns/1ps

// Multiply and add: the basic calculator of the whole project.
module mac_unit(input wire clk, reset, clear, enable,
    input wire signed [7:0] a,b, output reg signed [31:0] acc);
    // a times b gives up to 16 bits, then we widen it to 32 bits to add to the total
    wire signed [15:0] product = a*b;
    wire signed [31:0] extended_product = product;
    always @(posedge clk) begin
        // reset or clear: start the total again from 0
        if (reset || clear) acc <= 0;
        // enable: add this multiplication to the running total
        else if (enable) acc <= acc + extended_product;
    end
endmodule
