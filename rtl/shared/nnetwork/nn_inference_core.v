`timescale 1ns/1ps

// The whole neural network on the matrix engines: 4 flower measurements in, 1 of 3 species out.
// Steps: layer 1 -> add bias and shift -> ReLU -> layer 2 -> add bias -> biggest score wins.
module nn_inference_core #(
    parameter ENGINE = 2
) (
    input  wire         clk,
    input  wire         reset,
    input  wire         start,
    input  wire [31:0]  inputs,
    input  wire [1:0]   engine_select,

    input  wire         wr_en,
    input  wire [3:0]   wr_index,
    input  wire [31:0]  wr_data,

    output wire [1:0]   engine_used,
    output reg  [15:0]  cycles_total,
    output reg  [15:0]  cycles_l1,
    output reg  [15:0]  cycles_l2,
    output wire         busy,
    output reg          done,
    output wire [127:0] hidden_raw,
    output wire [95:0]  scores,
    output wire [1:0]   decision
);

    wire [127:0] layer1_weights;
    wire [127:0] layer1_bias;
    wire [4:0]   layer1_shift;
    wire [127:0] layer2_weights;
    wire [95:0]  layer2_bias;

    // storage for the learned numbers (weights and biases). They start at zero until the trainer loads them.
    // Index map for writing: 0-3 = W1 rows, 4-7 = b1, 8 = shift, 9-11 = W2 rows, 12-14 = b2.
    reg [127:0] w1;
    reg [127:0] b1;
    reg [4:0]   sh;
    reg [127:0] w2;
    reg [95:0]  b2;
    always @(posedge clk) begin
        if (reset) begin
            w1 <= 128'd0; b1 <= 128'd0; sh <= 5'd0; w2 <= 128'd0; b2 <= 96'd0;
        end else if (wr_en) begin
            case (wr_index)
                4'd0:  w1[0   +: 32] <= wr_data;
                4'd1:  w1[32  +: 32] <= wr_data;
                4'd2:  w1[64  +: 32] <= wr_data;
                4'd3:  w1[96  +: 32] <= wr_data;
                4'd4:  b1[0   +: 32] <= wr_data;
                4'd5:  b1[32  +: 32] <= wr_data;
                4'd6:  b1[64  +: 32] <= wr_data;
                4'd7:  b1[96  +: 32] <= wr_data;
                4'd8:  sh            <= wr_data[4:0];
                4'd9:  w2[0   +: 32] <= wr_data;
                4'd10: w2[32  +: 32] <= wr_data;
                4'd11: w2[64  +: 32] <= wr_data;
                4'd12: b2[0   +: 32] <= wr_data;
                4'd13: b2[32  +: 32] <= wr_data;
                4'd14: b2[64  +: 32] <= wr_data;
                default: ;
            endcase
        end
    end
    assign layer1_weights = w1;
    assign layer1_bias    = b1;
    assign layer1_shift   = sh;
    assign layer2_weights = w2;
    assign layer2_bias    = b2;

    // The engines multiply 4x4 tables, but we only have a list of 4 numbers.
    // So the list is placed in column 0 of a table, and read back from column 0 afterwards.
    function [127:0] vector_to_column;
        input [31:0] vector;
        integer row;
        begin
            vector_to_column = 128'd0;
            for (row = 0; row < 4; row = row + 1)
                vector_to_column[8*(4*row) +: 8] = vector[8*row +: 8];
        end
    endfunction

    function [127:0] column_to_vector;
        input [511:0] matrix;
        integer row;
        begin
            column_to_vector = 128'd0;
            for (row = 0; row < 4; row = row + 1)
                column_to_vector[32*row +: 32] = matrix[32*(4*row) +: 32];
        end
    endfunction

    // the matrix engine(s), and the two tables fed into them
    reg  [127:0] engine_a;
    reg  [127:0] engine_b;
    wire         engine_start;
    wire [511:0] engine_c;
    wire         engine_busy;
    wire         engine_done;

    reg  [1:0]   chosen;

    // ENGINE 0, 1 or 2 builds just that engine. ENGINE 3 builds all three and engine_select picks one.
    generate
        if (ENGINE == 3) begin : ALL_ENGINES
            // build all three engines, but only start the chosen one and read its answer
            wire [3*512-1:0] c_all;
            wire [2:0]       done_all;
            wire [2:0]       busy_all;
            genvar e;
            for (e = 0; e < 3; e = e + 1) begin : ENGINE_COPY
                matrix_engine #(.N(4), .ENGINE(e)) engine (
                    .clk(clk), .reset(reset),
                    .start(engine_start && chosen == e),
                    .matrix_a(engine_a), .matrix_b(engine_b),
                    .matrix_c(c_all[512*e +: 512]),
                    .busy(busy_all[e]), .done(done_all[e])
                );
            end
            assign engine_c    = c_all[512*chosen +: 512];
            assign engine_done = done_all[chosen];
            assign engine_busy = busy_all[chosen];
        end else begin : ONE_ENGINE
            matrix_engine #(.N(4), .ENGINE(ENGINE)) engine (
                .clk(clk), .reset(reset), .start(engine_start),
                .matrix_a(engine_a), .matrix_b(engine_b),
                .matrix_c(engine_c), .busy(engine_busy), .done(engine_done)
            );
        end
    endgenerate

    assign engine_used = (ENGINE == 3) ? chosen : ENGINE;

    // between the layers: add the bias and shrink (now), then ReLU and clamp (in the next step)
    wire [127:0] layer1_sums;
    wire [127:0] hidden_next;
    reg  [127:0] hidden_scaled;
    wire [31:0]  hidden_activated;
    assign layer1_sums = column_to_vector(engine_c);

    genvar neuron;
    generate
        for (neuron = 0; neuron < 4; neuron = neuron + 1) begin : HIDDEN
            bias_shift scale (
                .accumulator(layer1_sums[32*neuron +: 32]),
                .bias(layer1_bias[32*neuron +: 32]),
                .shift(layer1_shift),
                .result(hidden_next[32*neuron +: 32])
            );

            relu_clamp relu (
                .value(hidden_scaled[32*neuron +: 32]),
                .activated(hidden_activated[8*neuron +: 8])
            );
        end
    endgenerate

    // layer 2 answer plus its bias gives one score for each species
    wire signed [31:0] new_score0 = $signed(engine_c[32*(4*0) +: 32]) + $signed(layer2_bias[0  +: 32]);
    wire signed [31:0] new_score1 = $signed(engine_c[32*(4*1) +: 32]) + $signed(layer2_bias[32 +: 32]);
    wire signed [31:0] new_score2 = $signed(engine_c[32*(4*2) +: 32]) + $signed(layer2_bias[64 +: 32]);

    reg [95:0] scores_reg;
    reg [1:0]  decision_reg;

    // the winner is the biggest score (on a tie, the lower number wins)
    wire signed [31:0] stored_score0 = scores_reg[0  +: 32];
    wire signed [31:0] stored_score1 = scores_reg[32 +: 32];
    wire signed [31:0] stored_score2 = scores_reg[64 +: 32];
    wire [1:0] new_class = (stored_score1 > stored_score0)
                         ? ((stored_score2 > stored_score1) ? 2'd2 : 2'd1)
                         : ((stored_score2 > stored_score0) ? 2'd2 : 2'd0);

    assign hidden_raw = hidden_scaled;
    assign scores     = scores_reg;
    assign decision   = decision_reg;

    // the steps of the controller, in order:
    // wait, run layer 1, wait for it, ReLU, run layer 2, wait for it, finish
    localparam IDLE     = 3'd0;
    localparam RUN_L1   = 3'd1;
    localparam WAIT_L1  = 3'd2;
    localparam ACTIVATE = 3'd3;
    localparam RUN_L2   = 3'd4;
    localparam WAIT_L2  = 3'd5;
    localparam FINISH   = 3'd6;

    reg [2:0] state;
    wire in_l1 = (state == RUN_L1) || (state == WAIT_L1);
    wire in_l2 = (state == RUN_L2) || (state == WAIT_L2);

    assign busy         = (state != IDLE);
    assign engine_start = (state == RUN_L1) || (state == RUN_L2);

    always @(posedge clk) begin
        if (reset) begin
            state        <= IDLE;
            engine_a     <= 128'd0;
            engine_b     <= 128'd0;
            hidden_scaled <= 128'd0;
            scores_reg   <= 96'd0;
            decision_reg <= 2'd0;
            done         <= 1'b0;
            chosen       <= 2'd2;
            cycles_total <= 16'd0;
            cycles_l1    <= 16'd0;
            cycles_l2    <= 16'd0;
        end else begin
            done <= 1'b0;

            // count clocks while working: in total, and for each layer
            if (state != IDLE)
                cycles_total <= cycles_total + 1'b1;
            if (in_l1)
                cycles_l1 <= cycles_l1 + 1'b1;
            if (in_l2)
                cycles_l2 <= cycles_l2 + 1'b1;

            case (state)
                // start: pick the engine, load layer 1 weights and the flower numbers
                IDLE: begin
                    if (start) begin
                        chosen       <= (engine_select > 2'd2) ? 2'd2 : engine_select;
                        cycles_total <= 16'd0;
                        cycles_l1    <= 16'd0;
                        cycles_l2    <= 16'd0;
                        engine_a <= layer1_weights;
                        engine_b <= vector_to_column(inputs);
                        state    <= RUN_L1;
                    end
                end

                RUN_L1: state <= WAIT_L1;

                WAIT_L1: begin
                    if (engine_done) begin
                        // layer 1 finished: save the numbers after bias and shift
                        hidden_scaled <= hidden_next;
                        state         <= ACTIVATE;
                    end
                end

                ACTIVATE: begin
                    // apply ReLU, then feed the result into layer 2
                    engine_a <= layer2_weights;
                    engine_b <= vector_to_column(hidden_activated);
                    state    <= RUN_L2;
                end

                RUN_L2: state <= WAIT_L2;

                WAIT_L2: begin
                    if (engine_done) begin
                        // layer 2 finished: save the three scores
                        scores_reg   <= {new_score2, new_score1, new_score0};
                        state        <= FINISH;
                    end
                end

                // pick the winner and tell the caller we are done
                FINISH: begin
                    decision_reg <= new_class;
                    done  <= 1'b1;
                    state <= IDLE;
                end

                default: state <= IDLE;
            endcase
        end
    end

endmodule
