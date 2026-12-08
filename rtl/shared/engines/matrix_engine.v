`timescale 1ns/1ps

// Matrix multiplier with the architecture chosen by a parameter.
//
//   ENGINE = 0  sequential  one MAC unit, reused for every output
//   ENGINE = 1  parallel    one MAC unit per output, values broadcast
//   ENGINE = 2  systolic    values pass between neighbouring elements
//
// All three give the same result, only speed and size differ.
// Interface: C = A x B for N x N signed 8-bit matrices, 32-bit results,
// row-major packing. Pulse start for one cycle; done pulses when C is valid.
module matrix_engine #(
    parameter N      = 4,
    parameter ENGINE = 2
) (
    input  wire                 clk,
    input  wire                 reset,
    input  wire                 start,
    input  wire [8*N*N-1:0]     matrix_a,
    input  wire [8*N*N-1:0]     matrix_b,
    output wire [32*N*N-1:0]    matrix_c,
    output wire                 busy,
    output wire                 done
);

    generate
        if (ENGINE == 0) begin : SEQUENTIAL
            sequential_matrix_multiplier #(.N(N)) core (
                .clk(clk), .reset(reset), .start(start),
                .matrix_a(matrix_a), .matrix_b(matrix_b),
                .matrix_c(matrix_c), .busy(busy), .done(done)
            );
        end else if (ENGINE == 1) begin : PARALLEL
            parallel_matrix_multiplier #(.N(N)) core (
                .clk(clk), .reset(reset), .start(start),
                .matrix_a(matrix_a), .matrix_b(matrix_b),
                .matrix_c(matrix_c), .busy(busy), .done(done)
            );
        end else begin : SYSTOLIC
            systolic_matrix_multiplier #(.N(N)) core (
                .clk(clk), .reset(reset), .start(start),
                .matrix_a(matrix_a), .matrix_b(matrix_b),
                .matrix_c(matrix_c), .busy(busy), .done(done)
            );
        end
    endgenerate

endmodule
