`timescale 1ns/1ps

// Decides which numbers go into the grid on each clock, with a delay per row and column so they meet at the right cell.
module input_skewing #(parameter N=4, parameter TW=(3*N-2<=1?1:$clog2(3*N-2))) (
    input wire active,
    input wire [TW-1:0] t,
    input wire [8*N*N-1:0] matrix_a,matrix_b,
    output reg [8*N-1:0] a_edge,b_edge,
    output reg [N-1:0] a_valid,b_valid
);
    integer i, k;

    // plain logic (no clock): the outputs change as soon as t changes
    always @* begin
        a_edge=0;
        b_edge=0;
        a_valid=0;
        b_valid=0;
        k=0;
        i=0;
        if(active) begin
            for(i=0;i<N;i=i+1) begin
                // row i starts i clocks late, so its number index is t minus i
                k=$unsigned(t)-i;
                // only send while the index is inside the matrix
                if(k>=0 && k<N) begin
                    a_edge[8*i+:8]=matrix_a[8*(i*N+k)+:8];   // row i of A
                    b_edge[8*i+:8]=matrix_b[8*(k*N+i)+:8];   // column i of B
                    a_valid[i]=1;
                    b_valid[i]=1;
                end
            end
        end
    end
endmodule
