`timescale 1ns/1ps

// Shows letters and numbers on the board's eight 7-segment displays.
// It lights one digit at a time, very fast, so they all look lit. (0 = on for segments and digits.)
// chars holds 8 characters of 5 bits each, rightmost first. dots turns on the decimal points.
module seven_seg_driver #(
    parameter CLK_HZ = 100000000
) (
    input  wire        clk,
    input  wire        reset,
    input  wire [39:0] chars,
    input  wire [7:0]  dots,
    output reg  [6:0]  seg_n,   // which of the 7 bars light up
    output reg         dp_n,    // the decimal point
    output reg  [7:0]  an_n     // which of the 8 digits is on
);

    // character codes: 0-9 are the digits, the rest are letters
    localparam [4:0] C_BLANK = 5'd10, C_DASH = 5'd11, C_A = 5'd12, C_B = 5'd13, C_C = 5'd14,
                     C_D = 5'd15, C_E = 5'd16, C_F = 5'd17, C_G = 5'd18, C_I = 5'd19,
                     C_L = 5'd20, C_O = 5'd21, C_P = 5'd22, C_R = 5'd23, C_S = 5'd24,
                     C_T = 5'd25, C_U = 5'd26, C_V = 5'd27, C_N = 5'd28, C_LOWU = 5'd29,
                     C_Q = 5'd30, C_Y = 5'd31;

    // turns a character into the pattern of bars to light (each bit is one bar)
    function [6:0] glyph;
        input [4:0] c;
        case (c)
            5'd0: glyph = 7'h3F;  5'd1: glyph = 7'h06;  5'd2: glyph = 7'h5B;  5'd3: glyph = 7'h4F;
            5'd4: glyph = 7'h66;  5'd5: glyph = 7'h6D;  5'd6: glyph = 7'h7D;  5'd7: glyph = 7'h07;
            5'd8: glyph = 7'h7F;  5'd9: glyph = 7'h6F;
            C_DASH:  glyph = 7'h40;
            C_A:     glyph = 7'h77;
            C_B:     glyph = 7'h7C;
            C_C:     glyph = 7'h39;
            C_D:     glyph = 7'h5E;
            C_E:     glyph = 7'h79;
            C_F:     glyph = 7'h71;
            C_G:     glyph = 7'h3D;
            C_I:     glyph = 7'h30;
            C_L:     glyph = 7'h38;
            C_O:     glyph = 7'h3F;
            C_P:     glyph = 7'h73;
            C_R:     glyph = 7'h50;
            C_S:     glyph = 7'h6D;
            C_T:     glyph = 7'h78;
            C_U:     glyph = 7'h3E;
            C_V:     glyph = 7'h3E;
            C_N:     glyph = 7'h54;
            C_LOWU:  glyph = 7'h1C;
            C_Q:     glyph = 7'h67;
            C_Y:     glyph = 7'h6E;
            default: glyph = 7'h00;   // anything else stays dark
        endcase
    endfunction

    // how many clock ticks each digit stays on
    localparam integer SCAN_CLOCKS = (CLK_HZ / 8000 < 2) ? 2 : CLK_HZ / 8000;

    reg [31:0] tick;                 // counts ticks for the current digit
    reg [2:0]  digit;                // the digit that is lit now
    wire [4:0] code = chars[5*digit +: 5];   // the character for that digit

    always @(posedge clk) begin
        if (reset) begin
            tick  <= 32'd0;
            digit <= 3'd0;
            seg_n <= 7'h7F;
            dp_n  <= 1'b1;
            an_n  <= 8'hFF;
        end else begin
            // after enough ticks, move to the next digit
            if (tick >= SCAN_CLOCKS - 1) begin
                tick  <= 32'd0;
                digit <= digit + 1'b1;
            end else begin
                tick <= tick + 1'b1;
            end
            // light the right bars on the chosen digit (~ flips because 0 means on)
            seg_n <= ~glyph(code);
            dp_n  <= ~dots[digit];
            an_n  <= ~(8'b1 << digit);
        end
    end

endmodule
