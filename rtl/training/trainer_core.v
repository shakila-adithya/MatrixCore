`timescale 1ns/1ps

// The part of the FPGA that LEARNS. It trains the 4 -> 4 -> 3 iris network from random
// starting weights, one flower at a time, then measures its own accuracy.
// Python model of every step: training/fpga_trainer_model/fixed_point_trainer.py
// (the testbenches check this core against it bit for bit).
//
// For every training flower the core runs, in this order:
//   F1    layer 1:  h = ReLU((W1 x + b1) >> 8)
//   F2    layer 2:  sum2 = W2 h + b2
//   ARG   the species with the biggest sum2 is the guess
//   ERR   e = (sum2 >> 8) - target          target is 32 for the right species, else 0
//   BACK  dh = (W2 transposed x e) >> 8     zero where ReLU was off, uses the OLD W2
//   UPD2  W2 -= (e x h)  >> (LR_SHIFT+2)    and b2 -= e x 2^8 >> LR_SHIFT
//   UPD1  W1 -= (dh x x) >> (LR_SHIFT+2)    and b1 -= dh x 2^8 >> LR_SHIFT
// After `epochs` passes over the 120 training flowers it runs the network (no learning) on all
// 150 flowers and counts how many are right: train_hits (first 120) and test_hits (last 30).
//
// One multiplier is shared by everything. Each product takes three clocks: fetch the two
// operands, multiply, use the result. That keeps every clock cycle short.
//
// Number formats: inputs int8 (scale 32), weights int16 (scale 256), biases and sums int32.
//
// Modes: start_train (from scratch), start_classify (one flower with the trained weights).
module trainer_core #(
    parameter LR_SHIFT    = 7,     // learning rate = 2^-LR_SHIFT
    parameter TRAIN_COUNT = 120,   // flowers 0..119 in the data ROM are for training
    parameter TOTAL_COUNT = 150    // flowers 120..149 are the held-out test flowers
) (
    input  wire         clk,
    input  wire         reset,

    input  wire         start_train,
    input  wire [15:0]  seed,            // random start, 0 is replaced by ACE1
    input  wire [15:0]  epochs,          // passes over the training flowers

    input  wire         start_classify,
    input  wire [31:0]  classify_x,      // 4 x int8, element i at [8*i +: 8]

    output wire         busy,
    output reg          epoch_done,      // one clock pulse after every finished epoch
    output reg  [15:0]  epoch,           // epochs finished so far
    output wire [15:0]  epochs_total,    // epochs asked for by the last TRAIN
    output wire         training_active, // busy training or scoring (not classifying)
    output reg          train_finished,  // one clock pulse when training and scoring are done
    output reg  [7:0]   train_hits,      // right answers on the 120 training flowers
    output reg  [7:0]   test_hits,       // right answers on the 30 test flowers

    output reg          classify_done,   // one clock pulse
    output reg  [95:0]  class_scores,    // 3 x int32 sums, element k at [32*k +: 32]
    output reg  [1:0]   class_decision,

    // the network as it is now (for tests and for reading it back)
    output wire [255:0] w1_flat,         // 16 x int16, element row*4+col at [16*i +: 16]
    output wire [127:0] b1_flat,         // 4 x int32
    output wire [191:0] w2_flat,         // 12 x int16
    output wire [95:0]  b2_flat          // 3 x int32
);

    // ------------------------------------------------------------ states
    localparam [3:0] S_IDLE = 4'd0,  S_INIT = 4'd1, S_LOAD = 4'd2, S_F1  = 4'd3,
                     S_F2   = 4'd4,  S_ARG  = 4'd5, S_ERR  = 4'd6, S_BACK = 4'd7,
                     S_UPD2 = 4'd8,  S_UPD1 = 4'd9, S_NEXT = 4'd10;
    localparam [1:0] M_TRAIN = 2'd0, M_EVAL = 2'd1, M_CLASSIFY = 2'd2;

    reg [3:0] state;
    reg [1:0] mode;
    reg [1:0] tp;             // term phase: 0 fetch, 1 multiply, 2 use
    reg [1:0] jj, ii;         // outer and inner loop counters
    reg [7:0] idx;            // which flower
    reg [15:0] epochs_target;
    reg [4:0] draw_count;     // clocks spent on the current random weight
    reg [4:0] weight_n;       // which of the 28 weights is being drawn

    assign busy = (state != S_IDLE);
    assign epochs_total = epochs_target;
    assign training_active = (state != S_IDLE) && (mode != M_CLASSIFY);

    // ------------------------------------------------------------ the network
    reg signed [15:0] w1 [0:15];
    reg signed [31:0] b1 [0:3];
    reg signed [15:0] w2 [0:11];
    reg signed [31:0] b2 [0:2];

    // working values for the current flower
    reg signed [7:0]  x   [0:3];
    reg        [1:0]  label;
    reg signed [31:0] h   [0:3];     // hidden values after ReLU
    reg signed [31:0] sum2 [0:2];    // layer 2 sums
    reg signed [31:0] e   [0:2];     // output errors
    reg signed [31:0] dh  [0:3];     // hidden errors

    // the shared multiplier
    reg signed [31:0] acc, opa, opb, prod;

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

    // ------------------------------------------------------------ random start
    wire [15:0] lfsr_state;
    wire        lfsr_load = (state == S_IDLE) && start_train;
    wire        lfsr_step = (state == S_INIT) && (draw_count < 5'd16);

    lfsr16 randomizer (
        .clk(clk), .reset(reset), .load(lfsr_load), .seed(seed),
        .step(lfsr_step), .state(lfsr_state)
    );

    // ------------------------------------------------------------ the flowers
    wire [31:0] rom_x;
    wire [1:0]  rom_label;

    train_data_rom flowers (.addr(idx), .x(rom_x), .label(rom_label));

    // ------------------------------------------------------------ helpers
    // arithmetic shift right with rounding to nearest, ties up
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

    // the running sum, including the first term's starting value
    wire signed [31:0] base = (state == S_F1) ? b1[jj] :
                              (state == S_F2) ? b2[jj] : 32'sd0;
    wire signed [31:0] acc_next = ((ii == 2'd0) ? base : acc) + prod;

    // the guess: biggest layer 2 sum, ties go to the lowest index (same rule as Mode A)
    wire [1:0] guess = (sum2[1] > sum2[0]) ? ((sum2[2] > sum2[1]) ? 2'd2 : 2'd1)
                                           : ((sum2[2] > sum2[0]) ? 2'd2 : 2'd0);

    // last inner index of the current dot product
    wire last_inner = (state == S_BACK) ? (ii == 2'd2) : (ii == 2'd3);

    integer n;

    // ------------------------------------------------------------ the controller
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
            acc <= 32'sd0;  opa <= 32'sd0;  opb <= 32'sd0;  prod <= 32'sd0;
            label <= 2'd0;
            for (n = 0; n < 16; n = n + 1) w1[n] <= 16'sd0;
            for (n = 0; n < 12; n = n + 1) w2[n] <= 16'sd0;
            for (n = 0; n < 4;  n = n + 1) begin b1[n] <= 32'sd0; h[n] <= 32'sd0; dh[n] <= 32'sd0; x[n] <= 8'sd0; end
            for (n = 0; n < 3;  n = n + 1) begin b2[n] <= 32'sd0; sum2[n] <= 32'sd0; e[n] <= 32'sd0; end
        end else begin
            case (state)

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

                // random weights: 16 steps of the LFSR, then take its low byte minus 128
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

                // pick up the flower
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

                // dot products: fetch, multiply, use
                S_F1, S_F2, S_BACK, S_UPD2, S_UPD1: begin
                    case (tp)
                        2'd0: begin
                            case (state)
                                S_F1:   begin opa <= w1[{jj, ii}]; opb <= x[ii]; end
                                S_F2:   begin opa <= w2[{jj, ii}]; opb <= h[ii]; end
                                S_BACK: begin opa <= w2[{ii, jj}]; opb <= e[ii]; end
                                S_UPD2: begin opa <= e[jj];        opb <= h[ii]; end
                                default:begin opa <= dh[jj];       opb <= x[ii]; end   // S_UPD1
                            endcase
                            tp <= 2'd1;
                        end
                        2'd1: begin
                            prod <= opa * opb;
                            tp <= 2'd2;
                        end
                        default: begin
                            tp <= 2'd0;
                            acc <= acc_next;
                            case (state)
                                S_F1: if (last_inner) begin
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
                                    dh[jj] <= (h[jj] > 0) ? (acc_next >>> 8) : 32'sd0;
                                    ii <= 2'd0;
                                    if (jj == 2'd3) begin jj <= 2'd0; state <= S_UPD2; end
                                    else jj <= jj + 2'd1;
                                end else ii <= ii + 2'd1;

                                S_UPD2: begin
                                    w2[{jj, ii}] <= sat16(w2[{jj, ii}] - rshift(prod, LR_SHIFT + 2));
                                    if (ii == 2'd0)
                                        b2[jj] <= b2[jj] - rshift(e[jj] <<< 8, LR_SHIFT);
                                    if (ii == 2'd3) begin
                                        ii <= 2'd0;
                                        if (jj == 2'd2) begin jj <= 2'd0; state <= S_UPD1; end
                                        else jj <= jj + 2'd1;
                                    end else ii <= ii + 2'd1;
                                end

                                default: begin   // S_UPD1
                                    w1[{jj, ii}] <= sat16(w1[{jj, ii}] - rshift(prod, LR_SHIFT + 2));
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

                // the guess is known: learn from it, count it, or report it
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
                        default: begin   // M_CLASSIFY
                            class_scores   <= {sum2[2], sum2[1], sum2[0]};
                            class_decision <= guess;
                            classify_done  <= 1'b1;
                            state <= S_IDLE;
                        end
                    endcase
                end

                S_ERR: begin
                    for (n = 0; n < 3; n = n + 1)
                        e[n] <= (sum2[n] >>> 8) - ((label == n) ? 32'sd32 : 32'sd0);
                    jj <= 2'd0;  ii <= 2'd0;  tp <= 2'd0;
                    state <= S_BACK;
                end

                // next flower, next epoch, or the end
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
                    end else begin   // M_EVAL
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
