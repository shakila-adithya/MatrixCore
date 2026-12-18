`timescale 1ns/1ps

// The part that learns: a small network (4 inputs -> 4 hidden -> 3 outputs) trained on the iris flowers.
// For every flower: forward pass, error, backward pass, weight update. At the end it counts the right guesses.
module trainer_core #(parameter LR_SHIFT = 7, TRAIN_COUNT = 120, TOTAL_COUNT = 150) (
    input  wire clk, reset, start_train, start_classify,
    input  wire [15:0] seed, epochs, input wire [31:0] classify_x,
    output wire busy, training_active, output reg epoch_done, train_finished, classify_done,
    output reg  [15:0] epoch, output reg [7:0] train_hits, test_hits,
    output reg  [95:0] class_scores, output reg [1:0] class_decision,
    output wire [255:0] w1_flat, output wire [127:0] b1_flat, output wire [191:0] w2_flat, output wire [95:0] b2_flat
);
    localparam S_IDLE = 0, S_INIT = 1, S_LOAD = 2, S_F1 = 3, S_F2 = 4, S_ERR = 5, S_BACK = 6, S_UPD2 = 7, S_UPD1 = 8, S_NEXT = 9;
    localparam M_TRAIN = 0, M_EVAL = 1, M_CLASSIFY = 2;   // learning, checking, one flower

    reg [3:0] state, k;           // k counts 0..15: j = k[3:2] is the output, i = k[1:0] the input
    reg [1:0] mode, label;        // label = the right answer for this flower
    reg [4:0] wn;                 // which weight gets a random start value
    reg [7:0] idx;                // which flower
    reg [15:0] epochs_target;
    wire [1:0] j = k[3:2], i = k[1:0];

    // layer 2 has 3 outputs, but 4 rows so every loop is 4 x 4 (row 3 is never used)
    reg signed [15:0] w1 [0:15], w2 [0:15];                          // weights
    reg signed [31:0] b1 [0:3], b2 [0:3];                            // biases
    reg signed [7:0]  x [0:3];                                       // the 4 measurements
    reg signed [31:0] h [0:3], score [0:3], e [0:3], dh [0:3], acc;  // hidden, outputs, errors, sum

    assign busy = (state != S_IDLE);
    assign training_active = busy && (mode != M_CLASSIFY);
    genvar g;   // copy the weights out as long buses
    for (g = 0; g < 16; g = g + 1) begin : FLAT
        assign w1_flat[16*g +: 16] = w1[g];
        if (g < 12) assign w2_flat[16*g +: 16] = w2[g];
        if (g < 4)  assign b1_flat[32*g +: 32] = b1[g];
        if (g < 3)  assign b2_flat[32*g +: 32] = b2[g];
    end

    // random numbers for the starting weights (-128..127), and the stored flowers
    wire [15:0] rnd;  wire [31:0] rom_x;  wire [1:0] rom_label;
    lfsr16 randomizer (.clk(clk), .reset(reset), .load(!busy && start_train), .seed(seed), .step(state == S_INIT), .state(rnd));
    train_data_rom flowers (.addr(idx), .x(rom_x), .label(rom_label));
    wire [31:0] new_x = (mode == M_CLASSIFY) ? classify_x : rom_x;

    // the two numbers multiplied in this clock, chosen by the current step
    reg signed [31:0] a, b;
    always @* case (state)
        S_F1:    begin a = w1[k];      b = x[i]; end    // layer 1: weight * measurement
        S_F2:    begin a = w2[k];      b = h[i]; end    // layer 2: weight * hidden value
        S_BACK:  begin a = w2[{i, j}]; b = e[i]; end    // send the error back through layer 2
        S_UPD2:  begin a = e[j];       b = h[i]; end    // layer 2 weight change = error * input
        default: begin a = dh[j];      b = x[i]; end    // layer 1 weight change = error * input
    endcase
    wire signed [31:0] product = a * b;
    wire signed [31:0] bias = (state == S_F1) ? b1[j] : (state == S_F2) ? b2[j] : 0;
    wire signed [31:0] sum  = ((i == 0) ? bias : acc) + product;   // each sum starts with the bias
    wire signed [31:0] step = product >>> (LR_SHIFT + 2);          // small step = learning rate
    wire [1:0] guess = (score[1] > score[0]) ? ((score[2] > score[1]) ? 2 : 1)   // biggest score wins
                                             : ((score[2] > score[0]) ? 2 : 0);

    integer n;
    always @(posedge clk) begin
        epoch_done <= 0;  train_finished <= 0;  classify_done <= 0;   // one-clock pulses
        if (reset) begin
            state <= S_IDLE;  mode <= M_TRAIN;  epoch <= 0;  train_hits <= 0;  test_hits <= 0;
        end else case (state)
            S_IDLE: if (start_train) begin            // start training: clear counters and biases
                epochs_target <= epochs;  epoch <= 0;  train_hits <= 0;  test_hits <= 0;  wn <= 0;  state <= S_INIT;
                for (n = 0; n < 4; n = n + 1) begin b1[n] <= 0;  b2[n] <= 0; end
            end else if (start_classify) begin mode <= M_CLASSIFY;  state <= S_LOAD; end

            S_INIT: begin                             // a random start value for every weight, one per clock
                if (wn < 16) w1[wn[3:0]] <= rnd[7:0] - 128;  else w2[wn[3:0]] <= rnd[7:0] - 128;
                wn <= wn + 1;
                if (wn == 31) begin idx <= 0;  mode <= (epochs_target == 0) ? M_EVAL : M_TRAIN;  state <= S_LOAD; end
            end

            S_LOAD: begin                             // load a flower and its right answer
                for (n = 0; n < 4; n = n + 1) x[n] <= new_x[8*n +: 8];
                label <= rom_label;  k <= 0;  state <= S_F1;
            end

            // 16 multiply-adds, one per clock: F1, F2 = forward, BACK = backward, UPD = learn
            S_F1, S_F2, S_BACK, S_UPD2, S_UPD1: begin
                acc <= sum;
                if (i == 3 && state == S_F1)   h[j]     <= (sum < 0) ? 0 : (sum >>> 8);     // ReLU, scale down
                if (i == 3 && state == S_F2)   score[j] <= sum;
                if (i == 3 && state == S_BACK) dh[j]    <= (h[j] > 0) ? (sum >>> 8) : 0;    // only active neurons
                if (state == S_UPD2) w2[k] <= w2[k] - step;   // move each weight a little against its error
                if (state == S_UPD1) w1[k] <= w1[k] - step;
                if (state == S_UPD2 && i == 0) b2[j] <= b2[j] - ((e[j]  <<< 8) >>> LR_SHIFT);
                if (state == S_UPD1 && i == 0) b1[j] <= b1[j] - ((dh[j] <<< 8) >>> LR_SHIFT);
                k <= k + 1;
                if (k == 15) state <= state + 1;      // all 16 done: next step
            end

            S_ERR: begin                              // train: the error. check: count right guesses. classify: report
                if (mode == M_TRAIN) begin
                    for (n = 0; n < 4; n = n + 1) e[n] <= (n == 3) ? 0 : (score[n] >>> 8) - ((label == n) ? 32 : 0);
                    state <= S_BACK;
                end else if (mode == M_EVAL) begin
                    if (guess == label && idx < TRAIN_COUNT)  train_hits <= train_hits + 1;   // seen in training
                    if (guess == label && idx >= TRAIN_COUNT) test_hits  <= test_hits + 1;    // new flowers
                    state <= S_NEXT;
                end else begin
                    class_scores <= {score[2], score[1], score[0]};  class_decision <= guess;  classify_done <= 1;  state <= S_IDLE;
                end
            end

            S_NEXT: begin                             // next flower, next round, or finished
                idx <= idx + 1;  state <= S_LOAD;
                if (mode == M_TRAIN && idx == TRAIN_COUNT - 1) begin
                    idx <= 0;  epoch <= epoch + 1;  epoch_done <= 1;
                    if (epoch + 1 == epochs_target) mode <= M_EVAL;
                end
                if (mode == M_EVAL && idx == TOTAL_COUNT - 1) begin train_finished <= 1;  state <= S_IDLE; end
            end
        endcase
    end
endmodule
