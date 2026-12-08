`timescale 1ns/1ps

module inference_display #(
    parameter integer DIGIT_ON_CYCLES = 50000
) (
    input wire clk,
    input wire reset,
    input wire [2:0] page,
    input wire low_page,
    input wire preview,
    input wire example_mode,
    input wire [7:0] preview_value,
    input wire [31:0] accepted_inputs,
    input wire result_visible,
    input wire [95:0] scores,
    input wire [1:0] decision,
    output wire has_low_page,
    output reg [7:0] anodes,
    output reg [7:0] cathodes
);
    localparam [4:0] BLANK = 16, MINUS = 17, FEATURE = 18,
                     SCORE = 19, CLASS = 20, LOW = 21, EXAMPLE = 22;

    // Cathode order is CA, CB, CC, CD, CE, CF, CG. Zero lights a segment.
    function [6:0] glyph;
        input [4:0] symbol;
        begin
            case (symbol)
                0: glyph = 7'b0000001;
                1: glyph = 7'b1001111;
                2: glyph = 7'b0010010;
                3: glyph = 7'b0000110;
                4: glyph = 7'b1001100;
                5: glyph = 7'b0100100;
                6: glyph = 7'b0100000;
                7: glyph = 7'b0001111;
                8: glyph = 7'b0000000;
                9: glyph = 7'b0000100;
                MINUS: glyph = 7'b1111110;
                FEATURE: glyph = 7'b0111000;
                SCORE: glyph = 7'b1100010;
                CLASS: glyph = 7'b0110001;
                LOW: glyph = 7'b1110001;
                EXAMPLE: glyph = 7'b0110000;
                default: glyph = 7'b1111111;
            endcase
        end
    endfunction

    wire feature_page = !page[2];
    wire score_page = page >= 4 && page <= 6;
    wire [7:0] input_byte = preview ? preview_value : accepted_inputs[8*page[1:0] +: 8];
    reg [31:0] value;
    always @* begin
        case (page)
            4: value = scores[31:0];
            5: value = scores[63:32];
            6: value = scores[95:64];
            7: value = {30'b0, decision};
            default: value = {{24{input_byte[7] && !(preview && example_mode)}}, input_byte};
        endcase
    end

    wire negative = value[31];
    wire [32:0] extended = {value[31], value};
    wire [32:0] magnitude_ext = negative ? (~extended + 33'd1) : extended;
    wire [31:0] magnitude = magnitude_ext[31:0];
    assign has_low_page = score_page && result_visible &&
                          magnitude > (negative ? 32'd99999 : 32'd999999);

    // Double dabble: one input bit per clock, with ten parallel four-bit adders.
    reg [31:0] converting_value, shifted_binary, cached_value;
    reg [39:0] work_bcd, digits, adjusted_bcd;
    reg [5:0] bits_left;
    reg cached_valid;
    wire [39:0] next_bcd = {adjusted_bcd[38:0], shifted_binary[31]};
    integer nibble;
    always @* begin
        adjusted_bcd = work_bcd;
        for (nibble = 0; nibble < 10; nibble = nibble + 1)
            if (work_bcd[4*nibble +: 4] >= 5)
                adjusted_bcd[4*nibble +: 4] = work_bcd[4*nibble +: 4] + 4'd3;
    end

    always @(posedge clk) begin
        if (reset) begin
            converting_value <= 0;
            shifted_binary <= 0;
            cached_value <= 0;
            work_bcd <= 0;
            digits <= 0;
            bits_left <= 0;
            cached_valid <= 0;
        end else if (bits_left != 0) begin
            shifted_binary <= {shifted_binary[30:0], 1'b0};
            work_bcd <= next_bcd;
            bits_left <= bits_left - 1'b1;
            if (bits_left == 1) begin
                cached_value <= converting_value;
                digits <= next_bcd;
                cached_valid <= 1;
            end
        end else if ((!cached_valid || cached_value != magnitude) &&
                     (feature_page || (score_page && result_visible))) begin
            converting_value <= magnitude;
            shifted_binary <= magnitude;
            work_bcd <= 0;
            bits_left <= 32;
        end
    end

    reg [63:0] rendered;
    reg [39:0] symbols;
    integer i;
    reg more_digits;
    always @* begin
        for (i = 0; i < 8; i = i + 1)
            symbols[5*i +: 5] = BLANK;
        more_digits = 0;

        if (page == 7) begin
            symbols[5*7 +: 5] = CLASS;
            symbols[5*0 +: 5] = result_visible ? {3'b0, decision} : MINUS;
        end else begin
            symbols[5*7 +: 5] = feature_page ? FEATURE : SCORE;
            symbols[5*6 +: 5] = {3'b0, page[1:0]} + 5'd1;

            if (score_page && !result_visible) begin
                symbols[5*0 +: 5] = MINUS;
                symbols[5*1 +: 5] = MINUS;
                symbols[5*2 +: 5] = MINUS;
            end else if (cached_valid && cached_value == magnitude) begin
                if (has_low_page) begin
                    symbols[5*5 +: 5] = low_page ? LOW : negative ? MINUS : BLANK;
                    for (i = 0; i < 5; i = i + 1)
                        symbols[5*i +: 5] = {1'b0, (low_page ? digits[4*i +: 4] : digits[4*(i+5) +: 4])};
                end else begin
                    for (i = 0; i < 6; i = i + 1) begin
                        if (i == 0 || |(digits >> (4*i)))
                            symbols[5*i +: 5] = {1'b0, digits[4*i +: 4]};
                        else if (negative && more_digits)
                            symbols[5*i +: 5] = MINUS;
                        more_digits = i == 0 || |(digits >> (4*i));
                    end
                    if (preview && example_mode && feature_page)
                        symbols[5*5 +: 5] = EXAMPLE;
                end
            end
        end
        for (i = 0; i < 8; i = i + 1)
            rendered[8*i +: 8] = {1'b1, glyph(symbols[5*i +: 5])};
        if ((feature_page && preview) || (has_low_page && !low_page))
            rendered[55] = 0; // DP on digit 6, directly after the page index.
    end

    localparam [1:0] ADVANCE = 0, LOAD = 1, ENABLE = 2, HOLD = 3;
    localparam integer SCAN_BITS = $clog2(DIGIT_ON_CYCLES + 1);
    reg [1:0] scan_state;
    reg [2:0] digit;
    reg [SCAN_BITS-1:0] digit_count;
    reg [63:0] frame;

    always @(posedge clk) begin
        if (reset) begin
            scan_state <= ADVANCE;
            digit <= 7;
            digit_count <= 0;
            anodes <= 8'hFF;
            cathodes <= 8'hFF;
            frame <= {64{1'b1}};
        end else begin
            case (scan_state)
                ADVANCE: begin
                    digit <= digit + 1'b1;
                    if (digit == 7)
                        frame <= rendered;
                    scan_state <= LOAD;
                end
                LOAD: begin
                    cathodes <= frame[8*digit +: 8];
                    scan_state <= ENABLE;
                end
                ENABLE: begin
                    anodes <= ~(8'b1 << digit);
                    digit_count <= 0;
                    scan_state <= HOLD;
                end
                HOLD: begin
                    if (digit_count == DIGIT_ON_CYCLES - 1) begin
                        anodes <= 8'hFF;
                        scan_state <= ADVANCE;
                    end else
                        digit_count <= digit_count + 1'b1;
                end
                default: scan_state <= ADVANCE;
            endcase
        end
    end
endmodule
