`timescale 1ns/1ps

// The whole neural network on the matrix engines: 4 flower measurements in, 1 of 3 species out.
// Steps: layer 1 -> add bias and shift -> ReLU -> layer 2 -> add bias -> biggest score wins.
module nn_inference_core #(parameter ENGINE = 2) (
    input  wire         clk,
    input  wire         reset,
    input  wire         start,           // run one flower
    input  wire [31:0]  inputs,          // the 4 flower measurements (8 bits each)
    input  wire [1:0]   engine_select,   // which engine to use (only when ENGINE = 3)
    input  wire         wr_en,           // load one learned number
    input  wire [3:0]   wr_index,
    input  wire [31:0]  wr_data,
    output wire [1:0]   engine_used,
    output reg  [15:0]  cycles_total,    // clock counts, to compare the engines
    output reg  [15:0]  cycles_l1,
    output reg  [15:0]  cycles_l2,
    output wire         busy,
    output reg          done,
    output reg  [127:0] hidden_raw,      // layer 1 results after bias and shift
    output reg  [95:0]  scores,          // one score for each species
    output reg  [1:0]   decision         // the winning species
);

    // the learned numbers (loaded by the PC), kept in a small table of 32-bit words:
    // 0-3 = W1 rows, 4-7 = b1, 8 = shift, 9-11 = W2 rows, 12-14 = b2
    reg [31:0] mem [0:15];
    integer r;
    always @(posedge clk) begin
        if (reset)
            for (r = 0; r < 16; r = r + 1) mem[r] <= 0;
        else if (wr_en)
            mem[wr_index] <= wr_data;
    end

    wire [127:0] w1 = {mem[3], mem[2], mem[1], mem[0]};      // layer 1 weights (4 rows)
    wire [127:0] w2 = {32'd0, mem[11], mem[10], mem[9]};     // layer 2 weights (3 rows)
    wire [4:0]   sh = mem[8][4:0];                           // how far to shift layer 1 down

    // The multiplier takes 4x4 tables, but we only have a list of 4 numbers,
    // so the list goes into column 0 of a table (the other columns are 0).
    function [127:0] to_column(input [31:0] list);
        to_column = {24'd0, list[31:24], 24'd0, list[23:16], 24'd0, list[15:8], 24'd0, list[7:0]};
    endfunction

    // the matrix multiplier: weights x values = answer (4x4 tables of numbers)
    reg  [127:0] weights, values;    // the two tables going in: the layer's weights, and the flower or hidden values
    wire [511:0] answer;              // the table coming out
    wire         mult_start, mult_done;
    reg  [1:0]   pick;                // which of the 3 designs (0, 1, 2) this run uses

    generate
        if (ENGINE == 3) begin : ALL_ENGINES
            // build all three engines, start only the picked one and read its answer
            wire [511:0] c_all [0:2];
            wire [2:0]   done_all;
            genvar e;
            for (e = 0; e < 3; e = e + 1) begin : ENGINE_COPY
                matrix_engine #(.N(4), .ENGINE(e)) mult (
                    .clk(clk), .reset(reset), .start(mult_start && pick == e),
                    .matrix_a(weights), .matrix_b(values),
                    .matrix_c(c_all[e]), .busy(), .done(done_all[e]));
            end
            assign answer    = c_all[pick];
            assign mult_done = done_all[pick];
        end else begin : ONE_ENGINE
            // build just the one engine
            matrix_engine #(.N(4), .ENGINE(ENGINE)) mult (
                .clk(clk), .reset(reset), .start(mult_start),
                .matrix_a(weights), .matrix_b(values),
                .matrix_c(answer), .busy(), .done(mult_done));
        end
    endgenerate

    assign engine_used = (ENGINE == 3) ? pick : ENGINE;

    // the answer is in column 0 of the answer table: one 32-bit number per row
    wire [31:0] c0 = answer[31:0];
    wire [31:0] c1 = answer[159:128];
    wire [31:0] c2 = answer[287:256];
    wire [31:0] c3 = answer[415:384];

    // layer 1: add the bias and shift down (bias_shift), then ReLU and clamp to 8 bits (relu_clamp)
    wire [127:0] hidden_next;
    wire [31:0]  hidden_relu;
    bias_shift scale0 (.accumulator(c0), .bias(mem[4]), .shift(sh), .result(hidden_next[31:0]));
    bias_shift scale1 (.accumulator(c1), .bias(mem[5]), .shift(sh), .result(hidden_next[63:32]));
    bias_shift scale2 (.accumulator(c2), .bias(mem[6]), .shift(sh), .result(hidden_next[95:64]));
    bias_shift scale3 (.accumulator(c3), .bias(mem[7]), .shift(sh), .result(hidden_next[127:96]));
    relu_clamp relu0  (.value(hidden_raw[31:0]),   .activated(hidden_relu[7:0]));
    relu_clamp relu1  (.value(hidden_raw[63:32]),  .activated(hidden_relu[15:8]));
    relu_clamp relu2  (.value(hidden_raw[95:64]),  .activated(hidden_relu[23:16]));
    relu_clamp relu3  (.value(hidden_raw[127:96]), .activated(hidden_relu[31:24]));

    // layer 2: answer + bias = one score per species
    wire signed [31:0] new_score0 = $signed(c0) + $signed(mem[12]);
    wire signed [31:0] new_score1 = $signed(c1) + $signed(mem[13]);
    wire signed [31:0] new_score2 = $signed(c2) + $signed(mem[14]);

    // the winner is the biggest score (on a tie, the lower number wins)
    wire signed [31:0] s0 = scores[31:0];
    wire signed [31:0] s1 = scores[63:32];
    wire signed [31:0] s2 = scores[95:64];
    wire [1:0] winner = (s1 > s0) ? ((s2 > s1) ? 2'd2 : 2'd1)
                                  : ((s2 > s0) ? 2'd2 : 2'd0);

    // the controller: the steps in order
    localparam IDLE = 0, RUN_L1 = 1, WAIT_L1 = 2, ACTIVATE = 3, RUN_L2 = 4, WAIT_L2 = 5, FINISH = 6;
    reg [2:0] state;

    assign busy         = (state != IDLE);
    assign mult_start = (state == RUN_L1) || (state == RUN_L2);

    always @(posedge clk) begin
        if (reset) begin
            state <= IDLE;  pick <= 2;  done <= 0;
            weights <= 0;  values <= 0;  hidden_raw <= 0;  scores <= 0;  decision <= 0;
            cycles_total <= 0;  cycles_l1 <= 0;  cycles_l2 <= 0;
        end else begin
            done <= 0;

            // count clocks while working: in total, and for each layer
            if (state != IDLE)                         cycles_total <= cycles_total + 1;
            if (state == RUN_L1 || state == WAIT_L1)   cycles_l1    <= cycles_l1 + 1;
            if (state == RUN_L2 || state == WAIT_L2)   cycles_l2    <= cycles_l2 + 1;

            case (state)
                // start: pick the engine, give it the layer 1 weights and the flower
                IDLE: begin
                    if (start) begin
                        pick   <= (engine_select > 2) ? 2 : engine_select;
                        cycles_total <= 0;  cycles_l1 <= 0;  cycles_l2 <= 0;
                        weights <= w1;
                        values <= to_column(inputs);
                        state    <= RUN_L1;
                    end
                end

                RUN_L1: state <= WAIT_L1;          // the engine starts this clock

                // layer 1 done: keep the numbers after bias and shift
                WAIT_L1: begin
                    if (mult_done) begin
                        hidden_raw <= hidden_next;
                        state      <= ACTIVATE;
                    end
                end

                // ReLU result goes into layer 2 with the layer 2 weights
                ACTIVATE: begin
                    weights <= w2;
                    values <= to_column(hidden_relu);
                    state    <= RUN_L2;
                end

                RUN_L2: state <= WAIT_L2;          // the engine starts this clock

                // layer 2 done: keep the three scores
                WAIT_L2: begin
                    if (mult_done) begin
                        scores <= {new_score2, new_score1, new_score0};
                        state  <= FINISH;
                    end
                end

                // pick the winner and say we are done
                FINISH: begin
                    decision <= winner;
                    done     <= 1;
                    state    <= IDLE;
                end

                default: state <= IDLE;
            endcase
        end
    end

endmodule
