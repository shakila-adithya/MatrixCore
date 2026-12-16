`timescale 1ns/1ps

// Multiplies two 4x4 tables. ENGINE picks which design does the work, all three give the same answer.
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

    // only the chosen engine is built: 0 = sequential (small, slow), 1 = parallel (big, fast), 2 = systolic (in between)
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
