`timescale 1ns/1ps

// One small cell of the grid: it multiplies and adds, then hands its inputs to the next cells.
module processing_element(
    input wire clk, reset, clear,
    input wire signed [7:0] a_in,b_in,
    input wire a_valid_in,b_valid_in,
    output reg signed [7:0] a_out,b_out,
    output reg a_valid_out,b_valid_out,
    output wire signed [31:0] acc_out
);
    // the calculator inside the cell, it only works when both numbers are valid
    mac_unit mac(
        .clk(clk),
        .reset(reset),
        .clear(clear),
        .enable(a_valid_in && b_valid_in),
        .a(a_in),
        .b(b_in),
        .acc(acc_out)
    );

    always @(posedge clk) begin
        if(reset || clear) begin
            a_out<=0;
            b_out<=0;
            a_valid_out<=0;
            b_valid_out<=0;
        end
        else begin
            // pass a to the cell on the right and b to the cell below, one clock later
            a_out<=a_in;
            b_out<=b_in;
            a_valid_out<=a_valid_in;
            b_valid_out<=b_valid_in;
        end
    end
endmodule
