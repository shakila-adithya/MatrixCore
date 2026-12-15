`timescale 1ns/1ps

// ReLU and clamp: a negative value becomes 0, anything above 127 becomes 127, so the result fits in 8 bits.
module relu_clamp (
    input  wire signed [31:0] value,
    output wire        [7:0]  activated
);

    assign activated = value[31]          ? 8'd0   :
                       (value > 32'sd127) ? 8'd127 :
                                            value[7:0];

endmodule
