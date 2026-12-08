`timescale 1ns/1ps

// Checks trainer_core against the Python integer model (trainer_vectors_pkg), bit for bit:
//   - the weights after epoch 1, 2, 5 and 100 when training from scratch with seed A
//   - the final weights and the number of right answers (train and test)
//   - classifying six flowers with the trained weights (sums and species)
//   - a second random start (seed B) reaches its own exact final weights
module tb_trainer_core;
    import trainer_vectors_pkg::*;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg          reset = 1'b1;
    reg          start_train = 1'b0;
    reg  [15:0]  seed = 16'd0;
    reg  [15:0]  epochs = 16'd0;
    reg          start_classify = 1'b0;
    reg  [31:0]  classify_x = 32'd0;
    wire         busy, epoch_done, train_finished, classify_done;
    wire [15:0]  epoch;
    wire [7:0]   train_hits, test_hits;
    wire [95:0]  class_scores;
    wire [1:0]   class_decision;
    wire [255:0] w1_flat;
    wire [127:0] b1_flat;
    wire [191:0] w2_flat;
    wire [95:0]  b2_flat;

    trainer_core dut (
        .clk(clk), .reset(reset),
        .start_train(start_train), .seed(seed), .epochs(epochs),
        .start_classify(start_classify), .classify_x(classify_x),
        .busy(busy), .epoch_done(epoch_done), .epoch(epoch),
        .train_finished(train_finished), .train_hits(train_hits), .test_hits(test_hits),
        .classify_done(classify_done), .class_scores(class_scores), .class_decision(class_decision),
        .w1_flat(w1_flat), .b1_flat(b1_flat), .w2_flat(w2_flat), .b2_flat(b2_flat)
    );

    wire [671:0] network = {b2_flat, w2_flat, b1_flat, w1_flat};
    integer checks = 0;

    // ---- start training and check along the way
    integer next_checkpoint;
    task automatic train_and_check(input [15:0] the_seed, input int which, input bit check_epochs);
        begin
            @(negedge clk);
            seed = the_seed;  epochs = EPOCHS;  start_train = 1'b1;
            @(negedge clk);
            start_train = 1'b0;
            next_checkpoint = 0;
            while (!train_finished) begin
                @(negedge clk);
                if (epoch_done && check_epochs && next_checkpoint < CHECKPOINT_COUNT &&
                    epoch == checkpoint_epoch(next_checkpoint)) begin
                    if (network !== checkpoint_network(next_checkpoint))
                        $fatal(1, "weights after epoch %0d differ from the Python model", epoch);
                    checks = checks + 1;
                    next_checkpoint = next_checkpoint + 1;
                end
            end
            if (check_epochs && next_checkpoint != CHECKPOINT_COUNT)
                $fatal(1, "only %0d of %0d checkpoints were reached", next_checkpoint, CHECKPOINT_COUNT);
            @(negedge clk);
            if (network !== final_network(which))
                $fatal(1, "final weights differ from the Python model (seed %h)", the_seed);
            if (train_hits !== final_train_hits(which) || test_hits !== final_test_hits(which))
                $fatal(1, "hits: expected train %0d test %0d, got train %0d test %0d",
                       final_train_hits(which), final_test_hits(which), train_hits, test_hits);
            if (busy) $fatal(1, "still busy after the training finished");
            $display("seed %h: %0d epochs done, train %0d/120 right, test %0d/30 right",
                     the_seed, EPOCHS, train_hits, test_hits);
            checks = checks + 2;
        end
    endtask

    task automatic classify_and_check(input int index);
        integer waited;
        begin
            @(negedge clk);
            classify_x = classify_input(index);  start_classify = 1'b1;
            @(negedge clk);
            start_classify = 1'b0;
            waited = 0;
            while (!classify_done) begin
                @(negedge clk);
                waited = waited + 1;
                if (waited > 1000) $fatal(1, "classify %0d never finished", index);
            end
            if (class_scores !== classify_scores(index) || {6'd0, class_decision} !== classify_class(index))
                $fatal(1, "classify %0d: expected scores %h class %0d, got %h class %0d",
                       index, classify_scores(index), classify_class(index), class_scores, class_decision);
            checks = checks + 1;
        end
    endtask

    integer i;
    initial begin
        repeat (4) @(negedge clk);
        reset = 1'b0;
        repeat (4) @(negedge clk);

        train_and_check(SEED_A, 0, 1'b1);
        for (i = 0; i < CLASSIFY_COUNT; i = i + 1) classify_and_check(i);

        // a second random start gives its own exact result
        train_and_check(SEED_B, 1, 1'b0);

        // the first network is gone: seed A again reproduces seed A exactly
        train_and_check(SEED_A, 0, 1'b0);

        $display("ALL TRAINER CORE TESTS PASSED: %0d exact checks", checks);
        $finish;
    end

    initial begin
        #4000000000;
        $fatal(1, "Trainer core testbench timeout");
    end
endmodule
