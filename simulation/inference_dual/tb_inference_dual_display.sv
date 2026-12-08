`timescale 1ns/1ps

module tb_inference_dual_display;
    reg clk = 0;
    always #5 clk = ~clk;

    reg reset = 1;
    reg [2:0] page = 0;
    reg low_page = 0, preview = 0, example_mode = 0, result_visible = 0;
    reg [7:0] preview_value = 0;
    reg [31:0] inputs = {8'd4, 8'hFF, 8'd127, 8'h80};
    reg [95:0] scores = {32'd4118, 32'h7FFFFFFF, 32'h80000000};
    reg [1:0] decision = 2;
    wire [7:0] an, segment;
    wire has_low_page;
    wire [7:0] enabled_digits = ~an;
    inference_display #(.DIGIT_ON_CYCLES(3)) dut (
        .clk(clk), .reset(reset), .page(page), .low_page(low_page), .preview(preview),
        .example_mode(example_mode), .preview_value(preview_value), .accepted_inputs(inputs),
        .result_visible(result_visible), .scores(scores), .decision(decision),
        .has_low_page(has_low_page), .anodes(an), .cathodes(segment)
    );

    function automatic [6:0] pattern(input [7:0] character);
        case (character)
            "0": pattern = 7'h01;
            "1": pattern = 7'h4F;
            "2": pattern = 7'h12;
            "3": pattern = 7'h06;
            "4": pattern = 7'h4C;
            "5": pattern = 7'h24;
            "6": pattern = 7'h20;
            "7": pattern = 7'h0F;
            "8": pattern = 7'h00;
            "9": pattern = 7'h04;
            "-": pattern = 7'h7E;
            "F": pattern = 7'h38;
            "o": pattern = 7'h62;
            "C": pattern = 7'h31;
            "L": pattern = 7'h71;
            "E": pattern = 7'h30;
            " ": pattern = 7'h7F;
            default: $fatal(1, "Unknown expected glyph %c", character);
        endcase
    endfunction

    reg [7:0] prior_an = 8'hFF, prior_segments = 8'hFF;
    integer dark_cycles = 0, visited = 0;
    always @(negedge clk) begin
        if (reset) begin
            if (an !== 8'hFF || segment !== 8'hFF) $fatal(1, "Reset must blank display");
            visited = 0;
            dark_cycles = 0;
        end else if (an == 8'hFF) begin
            dark_cycles = dark_cycles + 1;
        end else begin
            if (!$onehot(enabled_digits)) $fatal(1, "Expected one active-low digit");
            if (prior_segments !== segment)
                $fatal(1, "Cathodes changed with a digit enabled");
            if (prior_an != an) begin
                if (an !== ~(8'b1 << (visited % 8)) || dark_cycles < 2)
                    $fatal(1, "Missing, reordered or insufficiently blanked digit");
                dark_cycles = 0;
                visited = visited + 1;
            end
        end
        prior_an = an;
        prior_segments = segment;
    end

    task automatic expect_frame(input [63:0] label, input bit dot, input bit split);
        integer i;
        begin
            repeat (150) @(negedge clk);
            if (has_low_page !== split) $fatal(1, "Incorrect split flag for %s", label);
            for (i = 0; i < 8; i = i + 1) begin
                do @(negedge clk); while (an != ~(8'b1 << i));
                if (segment !== {!(dot && i == 6), pattern(label[8*i +: 8])})
                    $fatal(1, "%s digit %0d expected %c, observed %h", label, i,
                           label[8*i +: 8], segment);
            end
        end
    endtask

    initial begin
        repeat (4) @(negedge clk);
        #1 reset = 0;
        expect_frame("F1  -128", 0, 0);
        #1 page = 1;
        expect_frame("F2   127", 0, 0);
        #1 page = 2;
        expect_frame("F3    -1", 0, 0);
        #1 page = 3;
        expect_frame("F4     4", 0, 0);
        #1 preview = 1; preview_value = 8'd255;
        expect_frame("F4    -1", 1, 0);
        #1 example_mode = 1;
        expect_frame("F4E  255", 1, 0);
        #1 preview = 0; page = 4;
        expect_frame("o1   ---", 0, 0);
        #1 result_visible = 1;
        expect_frame("o1-21474", 1, 1);
        #1 low_page = 1;
        expect_frame("o1L83648", 0, 1);
        #1 page = 5; low_page = 0;
        expect_frame("o2 21474", 1, 1);
        #1 low_page = 1;
        expect_frame("o2L83647", 0, 1);
        #1 page = 6; low_page = 0;
        expect_frame("o3  4118", 0, 0);
        #1 scores[95:64] = -32'sd99999;
        expect_frame("o3-99999", 0, 0);
        #1 scores[95:64] = -32'sd100000;
        expect_frame("o3-00001", 1, 1);
        #1 low_page = 1;
        expect_frame("o3L00000", 0, 1);
        #1 low_page = 0; scores[95:64] = 32'd999999;
        expect_frame("o3999999", 0, 0);
        #1 scores[95:64] = 32'd1000000;
        expect_frame("o3 00010", 1, 1);
        #1 page = 7;
        expect_frame("C      2", 0, 0);
        #1 result_visible = 0;
        expect_frame("C      -", 0, 0);
        $display("DUAL DISPLAY TESTS PASSED");
        $finish;
    end

    initial begin
        #200000;
        $fatal(1, "Display timeout");
    end
endmodule
