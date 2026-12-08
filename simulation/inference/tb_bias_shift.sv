`timescale 1ns/1ps

// bias_shift: (accumulator + bias) >>> shift, an arithmetic shift (rounds towards minus infinity).
// The expected value is computed here with plain 64-bit integer arithmetic and a floor division,
// not with a shift, so it checks the hardware independently.
module tb_bias_shift;

    reg  signed [31:0] accumulator;
    reg  signed [31:0] bias;
    reg         [4:0]  shift;
    wire signed [31:0] result;
    integer checked = 0;

    bias_shift dut (.accumulator(accumulator), .bias(bias), .shift(shift), .result(result));

    function automatic longint floor_div(input longint value, input longint divisor);
        begin
            if (value >= 0) floor_div = value / divisor;
            else            floor_div = -((-value + divisor - 1) / divisor);
        end
    endfunction

    task automatic check(input integer acc, input integer b, input integer s);
        longint expected;
        begin
            accumulator = acc;
            bias        = b;
            shift       = s;
            #1;
            expected = floor_div(longint'(acc) + longint'(b), longint'(1) << s);
            if (result !== expected[31:0])
                $fatal(1, "(%0d + %0d) >>> %0d expected %0d got %0d", acc, b, s, expected, result);
            checked = checked + 1;
        end
    endtask

    integer s, i;
    initial begin
        // fixed cases, including the bias and shift of a real layer
        check(0, 0, 0);
        check(100, 0, 0);
        check(-100, 0, 0);
        check(1000, -2707, 7);
        check(-5, 0, 1);       // -3, not -2: rounds towards minus infinity
        check(5, 0, 1);        // 2
        check(-1, 0, 7);       // -1
        check(127, 1, 7);      // 1
        check(2147483647, 0, 31);
        check(-2147483647 - 1, 0, 31);
        check(2147483647, -2147483647 - 1, 5);

        // every shift for several values
        for (s = 0; s < 32; s = s + 1) begin
            check(12345, 0, s);
            check(-12345, 0, s);
            check(65000, 631, s);
            check(-65000, -631, s);
        end

        // random values
        for (i = 0; i < 3000; i = i + 1)
            check($urandom_range(0, 300000) - 150000, $urandom_range(0, 8000) - 4000, $urandom_range(0, 12));

        $display("BIAS SHIFT TESTS PASSED: %0d cases", checked);
        $finish;
    end

endmodule
