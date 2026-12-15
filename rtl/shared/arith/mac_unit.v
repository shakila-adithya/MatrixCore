`timescale 1ns/1ps

// Multiply-accumulate: multiplies a and b (signed 8 bit) and adds the result to acc each clock.
// clear or reset sets acc back to 0.
module mac_unit(input wire clk, reset, clear, enable,
    input wire signed [7:0] a,b, output reg signed [31:0] acc);
    wire signed [15:0] product = a*b;
    wire signed [31:0] extended_product = product;
    always @(posedge clk) begin
        if (reset || clear) acc <= 0;
        else if (enable) acc <= acc + extended_product;
    end
endmodule
