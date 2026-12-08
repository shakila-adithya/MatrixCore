`timescale 1ns/1ps

// Software model of the network, used by the testbenches to check the hardware.
// It is written independently of the RTL: plain nested loops on integers.
package nn_reference_pkg;

    // Returns the 25-byte response payload the hardware should produce:
    //   [127:0]    4 hidden values (signed 32-bit), before ReLU
    //   [191:128]  2 scores (signed 32-bit)
    //   [199:192]  decision
    // Weights use the same packing as nn_weights_rom (8*(4*row+col) +: 8).
    function automatic logic [199:0] expected_payload(
        input logic [31:0]  x,
        input logic [127:0] w1,
        input logic [127:0] w2
    );
        integer row, col, acc;
        logic signed [7:0] weight, value;
        logic [127:0] hidden_raw;
        logic [31:0]  activated;
        logic [63:0]  scores;
        logic         decision;
        begin
            hidden_raw = '0;
            activated  = '0;
            scores     = '0;

            for (row = 0; row < 4; row++) begin
                acc = 0;
                for (col = 0; col < 4; col++) begin
                    weight = w1[8*(4*row+col) +: 8];
                    value  = x[8*col +: 8];
                    acc    = acc + weight * value;
                end
                hidden_raw[32*row +: 32] = acc;
                if (acc < 0)        activated[8*row +: 8] = 8'd0;
                else if (acc > 127) activated[8*row +: 8] = 8'd127;
                else                activated[8*row +: 8] = acc[7:0];
            end

            for (row = 0; row < 2; row++) begin
                acc = 0;
                for (col = 0; col < 4; col++) begin
                    weight = w2[8*(4*row+col) +: 8];
                    value  = activated[8*col +: 8];
                    acc    = acc + weight * value;
                end
                scores[32*row +: 32] = acc;
            end

            decision = ($signed(scores[63:32]) > $signed(scores[31:0]));
            expected_payload = {7'd0, decision, scores, hidden_raw};
        end
    endfunction

endpackage
