`timescale 1ns/1ps

// Runs the whole neural network on one input vector:
//
//     inputs --> layer 1 (W1 x) --> ReLU + clamp --> layer 2 (W2 x) --> scores
//
// One matrix engine is shared by both layers: it is started twice, first with
// the layer 1 weights and then with the layer 2 weights.
//
// A vector is passed to the matrix engine as column 0 of matrix B (the other
// columns are zero), so column 0 of the result C holds W x.
//
// Vectors are packed little-endian:
//   inputs      4 x signed  8 bit, element i at [8*i  +: 8]
//   hidden_raw  4 x signed 32 bit, element i at [32*i +: 32]   (before ReLU)
//   scores      2 x signed 32 bit, element i at [32*i +: 32]
//   decision    index of the higher score (a tie gives 0)
//
// Pulse start for one cycle while idle. done pulses for one cycle when the
// outputs are valid, and the outputs then hold until the next run.
module nn_inference_core #(
    parameter ENGINE = 2
) (
    input  wire         clk,
    input  wire         reset,
    input  wire         start,
    input  wire [31:0]  inputs,

    output wire         busy,
    output reg          done,
    output wire [127:0] hidden_raw,
    output wire [63:0]  scores,
    output wire         decision
);

    // ------------------------------------------------------------------
    // Weights
    // ------------------------------------------------------------------
    wire [127:0] layer1_weights;
    wire [127:0] layer2_weights;

    nn_weights_rom weights (
        .layer1_weights(layer1_weights),
        .layer2_weights(layer2_weights)
    );

    // ------------------------------------------------------------------
    // Packing helpers
    // ------------------------------------------------------------------

    // Put a 4-element int8 vector into column 0 of a 4x4 int8 matrix.
    function [127:0] vector_to_column;
        input [31:0] vector;
        integer row;
        begin
            vector_to_column = 128'd0;
            for (row = 0; row < 4; row = row + 1)
                vector_to_column[8*(4*row) +: 8] = vector[8*row +: 8];
        end
    endfunction

    // Take column 0 of a 4x4 int32 matrix as a 4-element int32 vector.
    function [127:0] column_to_vector;
        input [511:0] matrix;
        integer row;
        begin
            column_to_vector = 128'd0;
            for (row = 0; row < 4; row = row + 1)
                column_to_vector[32*row +: 32] = matrix[32*(4*row) +: 32];
        end
    endfunction

    // ------------------------------------------------------------------
    // Shared matrix engine
    // ------------------------------------------------------------------
    reg  [127:0] engine_a;     // weights of the layer being run
    reg  [127:0] engine_b;     // input vector of that layer, in column 0
    wire         engine_start;
    wire [511:0] engine_c;
    wire         engine_busy;
    wire         engine_done;

    matrix_engine #(.N(4), .ENGINE(ENGINE)) engine (
        .clk(clk),
        .reset(reset),
        .start(engine_start),
        .matrix_a(engine_a),
        .matrix_b(engine_b),
        .matrix_c(engine_c),
        .busy(engine_busy),
        .done(engine_done)
    );

    // ------------------------------------------------------------------
    // ReLU + clamp between the layers (one block per hidden neuron)
    // ------------------------------------------------------------------
    reg  [127:0] hidden_reg;       // layer 1 result, before ReLU
    wire [31:0]  hidden_activated; // after ReLU + clamp, 4 x int8

    genvar neuron;
    generate
        for (neuron = 0; neuron < 4; neuron = neuron + 1) begin : ACTIVATION
            relu_clamp relu (
                .value(hidden_reg[32*neuron +: 32]),
                .activated(hidden_activated[8*neuron +: 8])
            );
        end
    endgenerate

    // ------------------------------------------------------------------
    // Output registers
    // ------------------------------------------------------------------
    reg [63:0] scores_reg;
    reg        decision_reg;

    assign hidden_raw = hidden_reg;
    assign scores     = scores_reg;
    assign decision   = decision_reg;

    // Layer 2 result: score 0 is C[0][0], score 1 is C[1][0].
    wire signed [31:0] new_score0 = engine_c[32*(4*0) +: 32];
    wire signed [31:0] new_score1 = engine_c[32*(4*1) +: 32];

    // ------------------------------------------------------------------
    // Control
    // ------------------------------------------------------------------
    localparam IDLE     = 3'd0;  // wait for start
    localparam RUN_L1   = 3'd1;  // start the engine with layer 1 weights
    localparam WAIT_L1  = 3'd2;  // wait for the layer 1 product
    localparam ACTIVATE = 3'd3;  // ReLU, then load layer 2 operands
    localparam RUN_L2   = 3'd4;  // start the engine with layer 2 weights
    localparam WAIT_L2  = 3'd5;  // wait for the layer 2 product
    localparam FINISH   = 3'd6;  // raise done

    reg [2:0] state;

    assign busy         = (state != IDLE);
    assign engine_start = (state == RUN_L1) || (state == RUN_L2);

    always @(posedge clk) begin
        if (reset) begin
            state        <= IDLE;
            engine_a     <= 128'd0;
            engine_b     <= 128'd0;
            hidden_reg   <= 128'd0;
            scores_reg   <= 64'd0;
            decision_reg <= 1'b0;
            done         <= 1'b0;
        end else begin
            done <= 1'b0;

            case (state)
                IDLE: begin
                    if (start) begin
                        engine_a <= layer1_weights;
                        engine_b <= vector_to_column(inputs);
                        state    <= RUN_L1;
                    end
                end

                RUN_L1: state <= WAIT_L1;

                WAIT_L1: begin
                    if (engine_done) begin
                        hidden_reg <= column_to_vector(engine_c);
                        state      <= ACTIVATE;
                    end
                end

                ACTIVATE: begin
                    engine_a <= layer2_weights;
                    engine_b <= vector_to_column(hidden_activated);
                    state    <= RUN_L2;
                end

                RUN_L2: state <= WAIT_L2;

                WAIT_L2: begin
                    if (engine_done) begin
                        scores_reg   <= {new_score1, new_score0};
                        decision_reg <= (new_score1 > new_score0);
                        state        <= FINISH;
                    end
                end

                FINISH: begin
                    done  <= 1'b1;
                    state <= IDLE;
                end

                default: state <= IDLE;
            endcase
        end
    end

endmodule
