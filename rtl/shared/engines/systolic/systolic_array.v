`timescale 1ns/1ps

// A 4x4 grid of cells. A numbers enter from the left, B numbers from the top, and each cell passes them on.
module systolic_array #(parameter N=4)(
    input wire clk,reset,clear,
    input wire [8*N-1:0] a_edge,b_edge,
    input wire [N-1:0] a_valid,b_valid,
    output wire [32*N*N-1:0] results
);
    // the wires between neighbouring cells
    wire [8*N*N-1:0] a_link,b_link;
    wire [N*N-1:0] av_link,bv_link;

    genvar i,j;
    // generate makes N x N copies of the cell, row by row
    generate
        for(i=0;i<N;i=i+1) begin: ROW
            for(j=0;j<N;j=j+1) begin: COL
                localparam P=i*N+j;   // the cell's number in the grid
                wire [7:0] a,b;
                wire av,bv;

                // first column takes A from outside, the others take it from the cell on their left
                if(j==0) begin: LEFT
                    assign a=a_edge[8*i+:8];
                    assign av=a_valid[i];
                end
                else begin: INTERNAL_A
                    assign a=a_link[8*(P-1)+:8];
                    assign av=av_link[P-1];
                end

                // first row takes B from outside, the others take it from the cell above
                if(i==0) begin: TOP
                    assign b=b_edge[8*j+:8];
                    assign bv=b_valid[j];
                end
                else begin: INTERNAL_B
                    assign b=b_link[8*(P-N)+:8];
                    assign bv=bv_link[P-N];
                end

                processing_element pe(
                    .clk(clk),
                    .reset(reset),
                    .clear(clear),
                    .a_in(a),
                    .b_in(b),
                    .a_valid_in(av),
                    .b_valid_in(bv),
                    .a_out(a_link[8*P+:8]),
                    .b_out(b_link[8*P+:8]),
                    .a_valid_out(av_link[P]),
                    .b_valid_out(bv_link[P]),
                    .acc_out(results[32*P+:32])   // each cell's total is one answer of the matrix
                );
            end
        end
    endgenerate
endmodule
