`timescale 1ns/1ps

// ReLU followed by a clamp to the signed 8-bit range.
//
// A layer result is a 32-bit signed number, but the next layer takes 8-bit
// inputs. This block does both jobs in one step:
//   negative value  -> 0          (ReLU switches the neuron off)
//   0 .. 127        -> unchanged
//   above 127       -> 127        (clamp, so it still fits in 8 bits)
module relu_clamp (
    input  wire signed [31:0] value,
    output wire        [7:0]  activated
);

    assign activated = value[31]          ? 8'd0   :
                       (value > 32'sd127) ? 8'd127 :
                                            value[7:0];

endmodule
