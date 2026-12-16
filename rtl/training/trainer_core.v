`timescale 1ns/1ps

// The part that learns: trains the small network from random weights, then counts how many flowers it gets right.
// It matches training/fpga_trainer_model/fixed_point_trainer.py exactly.
module trainer_core #(
    parameter LR_SHIFT    = 7,
    parameter TRAIN_COUNT = 120,
    parameter TOTAL_COUNT = 150
) (
    input  wire         clk,
    input  wire         reset,

    input  wire         start_train,
    input  wire [15:0]  seed,
    input  wire [15:0]  epochs,

    input  wire         start_classify,
    input  wire [31:0]  classify_x,

    output wire         busy,
    output reg          epoch_done,
    output reg  [15:0]  epoch,
    output wire [15:0]  epochs_total,
    output wire         training_active,
    output reg          train_finished,
    output reg  [7:0]   train_hits,
    output reg  [7:0]   test_hits,

    output reg          classify_done,
    output reg  [95:0]  class_scores,
    output reg  [1:0]   class_decision,

    output wire [255:0] w1_flat,
    output wire [127:0] b1_flat,
    output wire [191:0] w2_flat,
    output wire [95:0]  b2_flat
);

    // The steps for each flower: F1 = layer 1, F2 = layer 2, ARG = pick the guess, ERR = how wrong was it,
    // BACK = send the error back to layer 1, UPD2 and UPD1 = adjust the weights a little.
    // After all rounds it checks every flower once without learning, and counts the correct ones.
    // The mode says what it is doing overall: training, checking, or classifying one flower.
    // There is only one multiplier, shared by all the maths, so each product takes a few clocks.
    localparam [3:0] S_IDLE = 4'd0,  S_INIT = 4'd1, S_LOAD = 4'd2, S_F1  = 4'd3,
                     S_F2   = 4'd4,  S_ARG  = 4'd5, S_ERR  = 4'd6, S_BACK = 4'd7,
                     S_UPD2 = 4'd8,  S_UPD1 = 4'd9, S_NEXT = 4'd10;
    localparam [1:0] M_TRAIN = 2'd0, M_EVAL = 2'd1, M_CLASSIFY = 2'd2;

    reg [3:0] state;
    reg [1:0] mode;
    reg [1:0] tp;                // small step inside one multiplication (fetch, multiply, wait, use)
    reg [1:0] jj, ii;            // loop counters: output number and input number
    reg [7:0] idx;               // which flower we are on
    reg [15:0] epochs_target;    // how many rounds to train
    reg [4:0] draw_count;        // waits between random numbers
    reg [4:0] weight_n;          // which weight is being set randomly

    assign busy = (state != S_IDLE);
    assign epochs_total = epochs_target;
    assign training_active = (state != S_IDLE) && (mode != M_CLASSIFY);

    // the network's learned numbers (weights and biases)
    reg signed [15:0] w1 [0:15];
    reg signed [31:0] b1 [0:3];
    reg signed [15:0] w2 [0:11];
    reg signed [31:0] b2 [0:2];

    // values for the flower being worked on
    reg signed [7:0]  x   [0:3];   // the 4 measurements
    reg        [1:0]  label;
    reg signed [31:0] h   [0:3];
    reg signed [31:0] sum2 [0:2];
    reg signed [31:0] e   [0:2];
    reg signed [31:0] dh  [0:3];

    // the one shared multiplier (it takes two clocks so timing is easy at 100 MHz)
    reg signed [31:0] acc, opa, opb, prod_m, prod, step;

    // copy the weights out as one long bus so other modules can read them
    genvar g;
    generate
        for (g = 0; g < 16; g = g + 1) begin : FLAT_W1
            assign w1_flat[16*g +: 16] = w1[g];
        end
        for (g = 0; g < 4; g = g + 1) begin : FLAT_B1
            assign b1_flat[32*g +: 32] = b1[g];
        end
        for (g = 0; g < 12; g = g + 1) begin : FLAT_W2
            assign w2_flat[16*g +: 16] = w2[g];
        end
        for (g = 0; g < 3; g = g + 1) begin : FLAT_B2
            assign b2_flat[32*g +: 32] = b2[g];
        end
    endgenerate

    wire [15:0] lfsr_state;
    wire        lfsr_load = (state == S_IDLE) && start_train;
    wire        lfsr_step = (state == S_INIT) && (draw_count < 5'd16);

    // the random number maker, used for the starting weights
    lfsr16 randomizer (
        .clk(clk), .reset(reset), .load(lfsr_load), .seed(seed),
        .step(lfsr_step), .state(lfsr_state)
    );

    wire [31:0] rom_x;
    wire [1:0]  rom_label;

    // the stored flower examples
    train_data_rom flowers (.addr(idx), .x(rom_x), .label(rom_label));

    // two helpers: shift right with rounding (a cheap divide), and keep a number inside 16 bits
    function signed [31:0] rshift(input signed [31:0] value, input integer shift);
        reg signed [31:0] rounded;
        begin
            rounded = value + (32'sd1 <<< (shift - 1));
            rshift  = rounded >>> shift;
        end
    endfunction

    function signed [15:0] sat16(input signed [31:0] value);
        begin
            if (value > 32'sd32767)       sat16 = 16'sd32767;
            else if (value < -32'sd32768) sat16 = -16'sd32768;
            else                          sat16 = value[15:0];
        end
    endfunction

    // the sum starts from the bias on the first input, then adds each product
    wire signed [31:0] base = (state == S_F1) ? b1[jj] :
                              (state == S_F2) ? b2[jj] : 32'sd0;
    wire signed [31:0] acc_next = ((ii == 2'd0) ? base : acc) + prod;

    // the guess is the species with the biggest layer 2 sum (on a tie, the lower number wins)
    wire [1:0] guess = (sum2[1] > sum2[0]) ? ((sum2[2] > sum2[1]) ? 2'd2 : 2'd1)
                                           : ((sum2[2] > sum2[0]) ? 2'd2 : 2'd0);

    // true when this is the last input of the current sum
    wire last_inner = (state == S_BACK) ? (ii == 2'd2) : (ii == 2'd3);

    integer n;

    always @(posedge clk) begin
        epoch_done     <= 1'b0;
        train_finished <= 1'b0;
        classify_done  <= 1'b0;

        if (reset) begin
            state <= S_IDLE;  mode <= M_TRAIN;  tp <= 2'd0;  jj <= 2'd0;  ii <= 2'd0;
            idx <= 8'd0;  epoch <= 16'd0;  epochs_target <= 16'd0;
            draw_count <= 5'd0;  weight_n <= 5'd0;
            train_hits <= 8'd0;  test_hits <= 8'd0;
            class_scores <= 96'd0;  class_decision <= 2'd0;
            acc <= 32'sd0;  opa <= 32'sd0;  opb <= 32'sd0;  prod_m <= 32'sd0;  prod <= 32'sd0;  step <= 32'sd0;
            label <= 2'd0;
            for (n = 0; n < 16; n = n + 1) w1[n] <= 16'sd0;
            for (n = 0; n < 12; n = n + 1) w2[n] <= 16'sd0;
            for (n = 0; n < 4;  n = n + 1) begin b1[n] <= 32'sd0; h[n] <= 32'sd0; dh[n] <= 32'sd0; x[n] <= 8'sd0; end
            for (n = 0; n < 3;  n = n + 1) begin b2[n] <= 32'sd0; sum2[n] <= 32'sd0; e[n] <= 32'sd0; end
        end else begin
            case (state)

                // waiting: a train request resets the counters, a classify request loads one flower
                S_IDLE: begin
                    if (start_train) begin
                        epochs_target <= epochs;
                        epoch <= 16'd0;  train_hits <= 8'd0;  test_hits <= 8'd0;
                        for (n = 0; n < 4; n = n + 1) b1[n] <= 32'sd0;
                        for (n = 0; n < 3; n = n + 1) b2[n] <= 32'sd0;
                        weight_n <= 5'd0;  draw_count <= 5'd0;
                        state <= S_INIT;
                    end else if (start_classify) begin
                        mode <= M_CLASSIFY;
                        state <= S_LOAD;
                    end
                end

                // give every weight a random starting value between -128 and 127
                S_INIT: begin
                    if (draw_count < 5'd16) begin
                        draw_count <= draw_count + 5'd1;
                    end else begin
                        if (weight_n < 5'd16)
                            w1[weight_n[3:0]] <= $signed({8'd0, lfsr_state[7:0]}) - 16'sd128;
                        else
                            w2[weight_n - 5'd16] <= $signed({8'd0, lfsr_state[7:0]}) - 16'sd128;
                        draw_count <= 5'd0;
                        weight_n <= weight_n + 5'd1;
                        if (weight_n == 5'd27) begin
                            idx <= 8'd0;
                            mode <= (epochs_target == 16'd0) ? M_EVAL : M_TRAIN;
                            state <= S_LOAD;
                        end
                    end
                end

                // load the next flower (the typed one when classifying, otherwise from the stored examples)
                S_LOAD: begin
                    if (mode == M_CLASSIFY) begin
                        for (n = 0; n < 4; n = n + 1) x[n] <= classify_x[8*n +: 8];
                    end else begin
                        for (n = 0; n < 4; n = n + 1) x[n] <= rom_x[8*n +: 8];
                        label <= rom_label;
                    end
                    jj <= 2'd0;  ii <= 2'd0;  tp <= 2'd0;
                    state <= S_F1;
                end

                // all the sums of products happen here. Each product goes: choose the two numbers,
                // multiply, wait, then add it in. What is added depends on the current step.
                S_F1, S_F2, S_BACK, S_UPD2, S_UPD1: begin
                    case (tp)
                        2'd0: begin
                            case (state)
                                S_F1:   begin opa <= w1[{jj, ii}]; opb <= x[ii]; end
                                S_F2:   begin opa <= w2[{jj, ii}]; opb <= h[ii]; end
                                S_BACK: begin opa <= w2[{ii, jj}]; opb <= e[ii]; end
                                S_UPD2: begin opa <= e[jj];        opb <= h[ii]; end
                                default:begin opa <= dh[jj];       opb <= x[ii]; end
                            endcase
                            tp <= 2'd1;
                        end
                        2'd1: begin
                            prod_m <= opa * opb;
                            tp <= 2'd2;
                        end
                        2'd2: begin
                            prod <= prod_m;
                            step <= rshift(prod_m, LR_SHIFT + 2);
                            tp <= 2'd3;
                        end
                        default: begin
                            tp <= 2'd0;
                            acc <= acc_next;
                            // after the last product of a sum, store the result and move on
                            case (state)
                                S_F1: if (last_inner) begin
                                    // hidden value: ReLU (negative becomes 0), then scale down
                                    h[jj] <= (acc_next < 0) ? 32'sd0 : (acc_next >>> 8);
                                    ii <= 2'd0;
                                    if (jj == 2'd3) begin jj <= 2'd0; state <= S_F2; end
                                    else jj <= jj + 2'd1;
                                end else ii <= ii + 2'd1;

                                S_F2: if (last_inner) begin
                                    sum2[jj] <= acc_next;
                                    ii <= 2'd0;
                                    if (jj == 2'd2) begin jj <= 2'd0; state <= S_ARG; end
                                    else jj <= jj + 2'd1;
                                end else ii <= ii + 2'd1;

                                S_BACK: if (last_inner) begin
                                    // the error only passes back through neurons that were active
                                    dh[jj] <= (h[jj] > 0) ? (acc_next >>> 8) : 32'sd0;
                                    ii <= 2'd0;
                                    if (jj == 2'd3) begin jj <= 2'd0; state <= S_UPD2; end
                                    else jj <= jj + 2'd1;
                                end else ii <= ii + 2'd1;

                                // nudge each layer 2 weight (and bias) against its error
                                S_UPD2: begin
                                    w2[{jj, ii}] <= sat16(w2[{jj, ii}] - step);
                                    if (ii == 2'd0)
                                        b2[jj] <= b2[jj] - rshift(e[jj] <<< 8, LR_SHIFT);
                                    if (ii == 2'd3) begin
                                        ii <= 2'd0;
                                        if (jj == 2'd2) begin jj <= 2'd0; state <= S_UPD1; end
                                        else jj <= jj + 2'd1;
                                    end else ii <= ii + 2'd1;
                                end

                                // same for the layer 1 weights (and biases)
                                default: begin
                                    w1[{jj, ii}] <= sat16(w1[{jj, ii}] - step);
                                    if (ii == 2'd0)
                                        b1[jj] <= b1[jj] - rshift(dh[jj] <<< 8, LR_SHIFT);
                                    if (ii == 2'd3) begin
                                        ii <= 2'd0;
                                        if (jj == 2'd3) begin jj <= 2'd0; state <= S_NEXT; end
                                        else jj <= jj + 2'd1;
                                    end else ii <= ii + 2'd1;
                                end
                            endcase
                        end
                    endcase
                end

                // we now have a guess: learn from it, count it if right, or report it
                S_ARG: begin
                    case (mode)
                        M_TRAIN: begin
                            state <= S_ERR;
                        end
                        M_EVAL: begin
                            if (guess == label) begin
                                if (idx < TRAIN_COUNT) train_hits <= train_hits + 8'd1;
                                else                   test_hits  <= test_hits + 8'd1;
                            end
                            state <= S_NEXT;
                        end
                        default: begin
                            class_scores   <= {sum2[2], sum2[1], sum2[0]};
                            class_decision <= guess;
                            classify_done  <= 1'b1;
                            state <= S_IDLE;
                        end
                    endcase
                end

                // how wrong was it: each score minus its target (32 for the right species, 0 for the others)
                S_ERR: begin
                    for (n = 0; n < 3; n = n + 1)
                        e[n] <= (sum2[n] >>> 8) - ((label == n) ? 32'sd32 : 32'sd0);
                    jj <= 2'd0;  ii <= 2'd0;  tp <= 2'd0;
                    state <= S_BACK;
                end

                // go to the next flower, or the next round, or finish
                S_NEXT: begin
                    if (mode == M_TRAIN) begin
                        if (idx == TRAIN_COUNT - 1) begin
                            idx <= 8'd0;
                            epoch <= epoch + 16'd1;
                            epoch_done <= 1'b1;
                            if (epoch + 16'd1 == epochs_target) mode <= M_EVAL;
                        end else begin
                            idx <= idx + 8'd1;
                        end
                        state <= S_LOAD;
                    end else begin
                        if (idx == TOTAL_COUNT - 1) begin
                            train_finished <= 1'b1;
                            state <= S_IDLE;
                        end else begin
                            idx <= idx + 8'd1;
                            state <= S_LOAD;
                        end
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
