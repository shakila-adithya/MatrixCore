`timescale 1ns/1ps

// Checks nn_inference_core against the software model, for all three matrix
// engines: every input combination with values -4..4 (9^4 = 6561) plus
// random full-range int8 inputs, which also exercise the clamp.
module nn_core_check #(
    parameter ENGINE = 0
) (
    input  wire clk,
    output reg  finished,
    output integer cases
);
    import nn_reference_pkg::*;

    reg          reset = 1'b1;
    reg          start = 1'b0;
    reg  [31:0]  inputs = 32'd0;
    wire         busy, done, decision;
    wire [127:0] hidden_raw;
    wire [63:0]  scores;

    nn_inference_core #(.ENGINE(ENGINE)) dut (
        .clk(clk), .reset(reset), .start(start), .inputs(inputs),
        .busy(busy), .done(done),
        .hidden_raw(hidden_raw), .scores(scores), .decision(decision)
    );

    wire [127:0] w1, w2;
    nn_weights_rom rom (.layer1_weights(w1), .layer2_weights(w2));

    task automatic run_case(input [31:0] x);
        logic [199:0] expected;
        integer waited;
        begin
            expected = expected_payload(x, w1, w2);
            @(negedge clk);
            inputs = x;
            start  = 1'b1;
            @(negedge clk);
            start  = 1'b0;
            if (!busy) $fatal(1, "ENGINE %0d: not busy after start (x=%h)", ENGINE, x);

            waited = 0;
            while (!done) begin
                @(negedge clk);
                waited = waited + 1;
                if (waited > 1000) $fatal(1, "ENGINE %0d: done never came (x=%h)", ENGINE, x);
            end

            if (hidden_raw !== expected[127:0])
                $fatal(1, "ENGINE %0d x=%h hidden expected %h got %h", ENGINE, x, expected[127:0], hidden_raw);
            if (scores !== expected[191:128])
                $fatal(1, "ENGINE %0d x=%h scores expected %h got %h", ENGINE, x, expected[191:128], scores);
            if (decision !== expected[192])
                $fatal(1, "ENGINE %0d x=%h decision expected %b got %b", ENGINE, x, expected[192], decision);

            @(negedge clk);
            if (done) $fatal(1, "ENGINE %0d: done lasted more than one cycle", ENGINE);
            cases = cases + 1;
        end
    endtask

    integer a, b, c, d, r;
    initial begin
        finished = 1'b0;
        cases = 0;
        repeat (4) @(negedge clk);
        reset = 1'b0;
        repeat (2) @(negedge clk);

        for (a = -4; a <= 4; a++)
            for (b = -4; b <= 4; b++)
                for (c = -4; c <= 4; c++)
                    for (d = -4; d <= 4; d++)
                        run_case({d[7:0], c[7:0], b[7:0], a[7:0]});

        for (r = 0; r < 500; r++)
            run_case($urandom);

        // extremes
        run_case({8'h80, 8'h80, 8'h80, 8'h80});
        run_case({8'h7F, 8'h7F, 8'h7F, 8'h7F});
        run_case(32'd0);

        // reset in the middle of a run, then a normal run must still work
        @(negedge clk); inputs = 32'h01020304; start = 1'b1;
        @(negedge clk); start = 1'b0;
        repeat (3) @(negedge clk);
        reset = 1'b1;
        @(negedge clk);
        if (busy || done) $fatal(1, "ENGINE %0d: still active after reset", ENGINE);
        reset = 1'b0;
        repeat (2) @(negedge clk);
        run_case(32'h03020100);

        finished = 1'b1;
    end
endmodule

module tb_nn_inference_core;
    reg clk = 1'b0;
    always #5 clk = ~clk;

    wire f0, f1, f2;
    integer n0, n1, n2;

    nn_core_check #(.ENGINE(0)) sequential (.clk(clk), .finished(f0), .cases(n0));
    nn_core_check #(.ENGINE(1)) parallel   (.clk(clk), .finished(f1), .cases(n1));
    nn_core_check #(.ENGINE(2)) systolic   (.clk(clk), .finished(f2), .cases(n2));

    initial begin
        wait (f0 && f1 && f2);
        if (n0 !== n1 || n1 !== n2) $fatal(1, "Engines ran different case counts");
        $display("ALL NN INFERENCE CORE TESTS PASSED: 3 engines x %0d inferences", n0);
        $finish;
    end

    initial begin
        #500000000;
        $fatal(1, "NN core testbench timeout");
    end
endmodule
