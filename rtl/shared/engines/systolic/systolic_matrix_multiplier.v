`timescale 1ns/1ps

// Systolic matrix multiplier: a grid of small cells, data moves one cell per clock (about 12 clocks for 4x4).
module systolic_matrix_multiplier #(parameter N=4)(
    input wire clk,reset,start,
    input wire [8*N*N-1:0] matrix_a,matrix_b,
    output reg [32*N*N-1:0] matrix_c,
    output wire busy,output reg done);
    // states: wait, clear, feed the edges for CYCLES clocks, store the results
    localparam IDLE=0,CLEAR=1,COMPUTE=2,STORE=3;
    localparam CYCLES=3*N-2, TW=(CYCLES<=1?1:$clog2(CYCLES));
    reg [1:0] state;
    reg [TW-1:0] t;
    reg [8*N*N-1:0] a_buf,b_buf;
    reg [8*N-1:0] a_edge,b_edge;
    reg [N-1:0] av,bv;
    wire [8*N-1:0] next_a,next_b;
    wire [N-1:0] next_av,next_bv;
    wire [32*N*N-1:0] results;
    assign busy=(state!=IDLE);
    // Prefetch step zero during CLEAR, then select one step ahead of the MACs.
    wire fetch = (state==CLEAR) || (state==COMPUTE && t<CYCLES-1);
    wire [TW-1:0] fetch_t = (state==CLEAR) ? 0 : t+1'b1;
    input_skewing #(.N(N),.TW(TW)) scheduler(.active(fetch),.t(fetch_t),
        .matrix_a(a_buf),.matrix_b(b_buf),.a_edge(next_a),.b_edge(next_b),.a_valid(next_av),.b_valid(next_bv));
    always @(posedge clk) begin
        a_edge<=next_a; b_edge<=next_b;
        av<=reset ? 0 : next_av;
        bv<=reset ? 0 : next_bv;
    end
    systolic_array #(.N(N)) array_core(.clk(clk),.reset(reset),.clear(state==CLEAR),
        .a_edge(a_edge),.b_edge(b_edge),.a_valid(av),.b_valid(bv),.results(results));
    always @(posedge clk) begin
        if(reset) begin state<=IDLE; t<=0; a_buf<=0; b_buf<=0; matrix_c<=0; done<=0; end
        else begin
            done<=0;
            case(state)
                IDLE: if(start) begin a_buf<=matrix_a; b_buf<=matrix_b; t<=0; state<=CLEAR; end
                CLEAR: begin t<=0; state<=COMPUTE; end
                COMPUTE: if(t==CYCLES-1) state<=STORE; else t<=t+1'b1;
                STORE: begin matrix_c<=results; done<=1; state<=IDLE; end
                default: state<=IDLE;
            endcase
        end
    end
endmodule
