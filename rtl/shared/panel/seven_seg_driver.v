`timescale 1ns/1ps

// Shows numbers and a few letters on the board's eight 7-segment displays.
// It lights one digit at a time, very fast, so they all look lit. (0 = on for the segments and the digits.)
// chars holds 8 characters of 5 bits each, rightmost first. dots turns on the decimal points.
module seven_seg_driver #(parameter CLK_HZ = 100000000) (
    input  wire        clk, reset,
    input  wire [39:0] chars,
    input  wire [7:0]  dots,
    output reg  [6:0]  seg_n,   // which of the 7 bars light up
    output reg         dp_n,    // the decimal point
    output reg  [7:0]  an_n     // which of the 8 digits is on
);

    // character codes: 0-9 are the digits, then these
    localparam [4:0] BLANK = 10, DASH = 11, S = 12, P = 13, L = 14, U = 15, E = 16, Q = 17, A = 18, R = 19, Y = 20;

    // turns a character into the bars to light (each bit is one bar)
    function [6:0] glyph(input [4:0] c);
        case (c)
            0: glyph = 7'h3F;   1: glyph = 7'h06;   2: glyph = 7'h5B;   3: glyph = 7'h4F;
            4: glyph = 7'h66;   5: glyph = 7'h6D;   6: glyph = 7'h7D;   7: glyph = 7'h07;
            8: glyph = 7'h7F;   9: glyph = 7'h6F;
            DASH: glyph = 7'h40;
            S: glyph = 7'h6D;   P: glyph = 7'h73;   L: glyph = 7'h38;   U: glyph = 7'h1C;
            E: glyph = 7'h79;   Q: glyph = 7'h67;   A: glyph = 7'h77;   R: glyph = 7'h50;   Y: glyph = 7'h6E;
            default: glyph = 7'h00;   // blank
        endcase
    endfunction

    reg [31:0] tick;     // counts clock ticks for the current digit
    reg [2:0]  digit;    // the digit that is lit now

    always @(posedge clk) begin
        if (reset) begin
            tick <= 0;  digit <= 0;  seg_n <= 7'h7F;  dp_n <= 1;  an_n <= 8'hFF;
        end else begin
            // every 125 us move on to the next digit
            tick <= tick + 1;
            if (tick == CLK_HZ / 8000) begin tick <= 0;  digit <= digit + 1; end
            // light the bars of this digit (~ flips them because 0 means on)
            seg_n <= ~glyph(chars[5*digit +: 5]);
            dp_n  <= ~dots[digit];
            an_n  <= ~(8'b1 << digit);
        end
    end

endmodule
