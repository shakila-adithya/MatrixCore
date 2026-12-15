`timescale 1ns/1ps

// Checks nn_inference_core against the Python integer model, for all three matrix engines.
// nn_vectors_pkg (generated) holds every iris flower, extreme values and random int8 inputs,
// each with the exact hidden values, scores and class the Python model computes. The core's
// weights start at zero, so every check first writes the model's 15 words (model_word) into it.
module nn_core_check #(
    parameter ENGINE = 0
) (
    input  wire clk,
    output reg  finished,
    output integer cases
);
    import nn_vectors_pkg::*;

    reg          reset = 1'b1;
    reg          wr_en = 1'b0;
    reg  [3:0]   wr_index = 4'd0;
    reg  [31:0]  wr_data = 32'd0;
    reg          start = 1'b0;
    reg  [31:0]  inputs = 32'd0;
    wire         busy, done;
    wire [1:0]   engine_used;
    wire [15:0]  cycles_total, cycles_l1, cycles_l2;
    wire [127:0] hidden_raw;
    wire [95:0]  scores;
    wire [1:0]   decision;

    nn_inference_core #(.ENGINE(ENGINE)) dut (
        .clk(clk), .reset(reset), .start(start), .inputs(inputs), .engine_select(2'd0),
        .wr_en(wr_en), .wr_index(wr_index), .wr_data(wr_data),
        .engine_used(engine_used),
        .cycles_total(cycles_total), .cycles_l1(cycles_l1), .cycles_l2(cycles_l2),
        .busy(busy), .done(done),
        .hidden_raw(hidden_raw), .scores(scores), .decision(decision)
    );

    task automatic load_model;
        integer w;
        begin
            for (w = 0; w < PARAMETER_COUNT; w = w + 1) begin
                @(negedge clk);
                wr_en = 1'b1; wr_index = w[3:0]; wr_data = model_word(w);
            end
            @(negedge clk);
            wr_en = 1'b0;
        end
    endtask

    task automatic run_vector(input int index);
        integer waited;
        begin
            @(negedge clk);
            inputs = vector_input(index);
            start  = 1'b1;
            @(negedge clk);
            start  = 1'b0;
            if (!busy) $fatal(1, "ENGINE %0d vector %0d: not busy after start", ENGINE, index);

            waited = 0;
            while (!done) begin
                @(negedge clk);
                waited = waited + 1;
                if (waited > 1000) $fatal(1, "ENGINE %0d vector %0d: done never came", ENGINE, index);
            end

            if (hidden_raw !== expected_hidden(index))
                $fatal(1, "ENGINE %0d vector %0d hidden expected %h got %h",
                       ENGINE, index, expected_hidden(index), hidden_raw);
            if (scores !== expected_scores(index))
                $fatal(1, "ENGINE %0d vector %0d scores expected %h got %h",
                       ENGINE, index, expected_scores(index), scores);
            if ({6'd0, decision} !== expected_class(index))
                $fatal(1, "ENGINE %0d vector %0d class expected %0d got %0d",
                       ENGINE, index, expected_class(index), decision);

            @(negedge clk);
            if (done) $fatal(1, "ENGINE %0d: done lasted more than one cycle", ENGINE);
            cases = cases + 1;
        end
    endtask

    integer i;
    initial begin
        finished = 1'b0;
        cases = 0;
        repeat (4) @(negedge clk);
        reset = 1'b0;
        repeat (2) @(negedge clk);
        load_model;

        for (i = 0; i < VECTOR_COUNT; i = i + 1)
            run_vector(i);

        // reset in the middle of a run, then a normal run must still work
        @(negedge clk); inputs = vector_input(7); start = 1'b1;
        @(negedge clk); start = 1'b0;
        repeat (3) @(negedge clk);
        reset = 1'b1;
        @(negedge clk);
        if (busy || done) $fatal(1, "ENGINE %0d: still active after reset", ENGINE);
        reset = 1'b0;
        repeat (2) @(negedge clk);
        load_model;                // a reset clears the weights too
        run_vector(60);

        finished = 1'b1;
    end
endmodule

// One core with all three engines (ENGINE = 3). Every vector runs on every engine; the results
// must equal the Python model, and the cycle counters must show each engine's own speed.
// Expected counts: engine latency (96 / 6 / 12 clocks per 4x4 product) + 2 per layer
// (the start clock and the done clock), and two more clocks of glue in the total.
module nn_core_all_check (
    input  wire clk,
    output reg  finished,
    output integer cases
);
    import nn_vectors_pkg::*;

    reg          reset = 1'b1;
    reg          wr_en = 1'b0;
    reg  [3:0]   wr_index = 4'd0;
    reg  [31:0]  wr_data = 32'd0;
    reg          start = 1'b0;
    reg  [31:0]  inputs = 32'd0;
    reg  [1:0]   select = 2'd0;
    wire         busy, done;
    wire [1:0]   engine_used;
    wire [15:0]  cycles_total, cycles_l1, cycles_l2;
    wire [127:0] hidden_raw;
    wire [95:0]  scores;
    wire [1:0]   decision;

    nn_inference_core #(.ENGINE(3)) dut (
        .clk(clk), .reset(reset), .start(start), .inputs(inputs), .engine_select(select),
        .wr_en(wr_en), .wr_index(wr_index), .wr_data(wr_data),
        .engine_used(engine_used),
        .cycles_total(cycles_total), .cycles_l1(cycles_l1), .cycles_l2(cycles_l2),
        .busy(busy), .done(done),
        .hidden_raw(hidden_raw), .scores(scores), .decision(decision)
    );

    task automatic load_model;
        integer w;
        begin
            for (w = 0; w < PARAMETER_COUNT; w = w + 1) begin
                @(negedge clk);
                wr_en = 1'b1; wr_index = w[3:0]; wr_data = model_word(w);
            end
            @(negedge clk);
            wr_en = 1'b0;
        end
    endtask

    function automatic int layer_cycles(input int engine);
        layer_cycles = (engine == 0) ? 98 : (engine == 1) ? 8 : 14;
    endfunction

    task automatic run_vector(input int engine, input int index);
        integer waited;
        begin
            @(negedge clk);
            select = engine;
            inputs = vector_input(index);
            start  = 1'b1;
            @(negedge clk);
            start  = 1'b0;
            waited = 0;
            while (!done) begin
                @(negedge clk);
                waited = waited + 1;
                if (waited > 1000) $fatal(1, "ALL engine %0d vector %0d: done never came", engine, index);
            end
            if (hidden_raw !== expected_hidden(index) || scores !== expected_scores(index) ||
                {6'd0, decision} !== expected_class(index))
                $fatal(1, "ALL engine %0d vector %0d: wrong result", engine, index);
            if (engine_used !== engine[1:0])
                $fatal(1, "ALL engine %0d: engine_used says %0d", engine, engine_used);
            if (cycles_l1 !== layer_cycles(engine) || cycles_l2 !== layer_cycles(engine) ||
                cycles_total !== 2 * layer_cycles(engine) + 2)
                $fatal(1, "ALL engine %0d vector %0d: cycles total %0d l1 %0d l2 %0d",
                       engine, index, cycles_total, cycles_l1, cycles_l2);
            @(negedge clk);
            cases = cases + 1;
        end
    endtask

    integer e, i;
    initial begin
        finished = 1'b0;
        cases = 0;
        repeat (4) @(negedge clk);
        reset = 1'b0;
        repeat (2) @(negedge clk);
        load_model;
        // engines in turn, then switching engine on every request
        for (e = 0; e < 3; e = e + 1)
            for (i = 0; i < VECTOR_COUNT; i = i + 1)
                run_vector(e, i);
        for (i = 0; i < 60; i = i + 1)
            run_vector((i * 7 + 1) % 3, (i * 13) % VECTOR_COUNT);
        finished = 1'b1;
    end
endmodule

module tb_nn_inference_core;
    import nn_vectors_pkg::*;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    wire f0, f1, f2;
    integer n0, n1, n2;
    wire fa;
    integer na;

    nn_core_check #(.ENGINE(0)) sequential (.clk(clk), .finished(f0), .cases(n0));
    nn_core_check #(.ENGINE(1)) parallel   (.clk(clk), .finished(f1), .cases(n1));
    nn_core_check #(.ENGINE(2)) systolic   (.clk(clk), .finished(f2), .cases(n2));

    nn_core_all_check all_three (.clk(clk), .finished(fa), .cases(na));

    initial begin
        wait (f0 && f1 && f2 && fa);
        if (n0 !== n1 || n1 !== n2) $fatal(1, "Engines ran different case counts");
        $display("ALL NN INFERENCE CORE TESTS PASSED: 3 engines x %0d vectors", n0);
        $display("ONE CORE WITH ALL THREE ENGINES: %0d runs, results and cycle counts as expected", na);
        $finish;
    end

    initial begin
        #500000000;
        $fatal(1, "NN core testbench timeout");
    end
endmodule
