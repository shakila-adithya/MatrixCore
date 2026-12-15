`timescale 1ns/1ps

// The grid of processing elements. A goes in from the left, B from the top, and each cell passes both along.
module systolic_array #(parameter N=4)(input wire clk,reset,clear,
    input wire [8*N-1:0] a_edge,b_edge,
    input wire [N-1:0] a_valid,b_valid,
    output wire [32*N*N-1:0] results);
    wire [8*N*N-1:0] a_link,b_link;
    wire [N*N-1:0] av_link,bv_link;
    genvar i,j;
    generate for(i=0;i<N;i=i+1) begin: ROW
        for(j=0;j<N;j=j+1) begin: COL
            localparam P=i*N+j;
            wire [7:0] a,b;
            wire av,bv;
            if(j==0) begin: LEFT
                assign a=a_edge[8*i+:8]; assign av=a_valid[i];
            end else begin: INTERNAL_A
                assign a=a_link[8*(P-1)+:8]; assign av=av_link[P-1];
            end
            if(i==0) begin: TOP
                assign b=b_edge[8*j+:8]; assign bv=b_valid[j];
            end else begin: INTERNAL_B
                assign b=b_link[8*(P-N)+:8]; assign bv=bv_link[P-N];
            end
            processing_element pe(.clk(clk),.reset(reset),.clear(clear),
                .a_in(a),.b_in(b),.a_valid_in(av),.b_valid_in(bv),
                .a_out(a_link[8*P+:8]),.b_out(b_link[8*P+:8]),
                .a_valid_out(av_link[P]),.b_valid_out(bv_link[P]),
                .acc_out(results[32*P+:32]));
        end
    end endgenerate
endmodule
