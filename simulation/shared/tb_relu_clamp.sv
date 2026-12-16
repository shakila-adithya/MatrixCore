`timescale 1ns/1ps

// Test for relu_clamp: negative should give 0, 0 to 127 should stay the same, above 127 should give 127.
module tb_relu_clamp;

    reg  signed [31:0] value;
    wire        [7:0]  activated;
    integer checked = 0;

    relu_clamp dut (.value(value), .activated(activated));

    // give one input and make sure the output is what we expect
    task automatic check(input signed [31:0] in, input [7:0] expected);
        begin
            value = in;
            #1;
            if (activated !== expected)
                $fatal(1, "relu_clamp(%0d) expected %0d got %0d", in, expected, activated);
            checked = checked + 1;
        end
    endtask

    integer i;
    initial begin
        // hand-picked cases, including the very smallest and biggest numbers
        check(-32'sd2147483648, 0);
        check(-32'sd70000, 0);
        check(-32'sd128, 0);
        check(-32'sd1, 0);
        check(32'sd0, 0);
        check(32'sd1, 1);
        check(32'sd9, 9);
        check(32'sd126, 126);
        check(32'sd127, 127);
        check(32'sd128, 127);
        check(32'sd255, 127);
        check(32'sd256, 127);
        check(32'sd70000, 127);
        check(32'sd2147483647, 127);

        // then every value from -300 to 300
        for (i = -300; i <= 300; i = i + 1)
            check(i, (i < 0) ? 8'd0 : (i > 127) ? 8'd127 : i[7:0]);

        $display("RELU CLAMP TESTS PASSED: %0d values", checked);
        $finish;
    end

endmodule
