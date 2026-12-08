`timescale 1ns/1ps
module mac_unit(input wire clk, reset, clear, enable,
    input wire signed [7:0] a,b, output reg signed [31:0] acc);
    wire signed [15:0] product = a*b;
    wire signed [31:0] extended_product = product;
    always @(posedge clk) begin
        if (reset || clear) acc <= 0;
        else if (enable) acc <= acc + extended_product;
    end
endmodule
