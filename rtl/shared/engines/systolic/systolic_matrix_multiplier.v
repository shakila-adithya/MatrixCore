`timescale 1ns/1ps

// Middle choice: a grid of small cells where the numbers move one cell per clock.
module systolic_matrix_multiplier #(parameter N=4)(
    input wire clk,reset,start,
    input wire [8*N*N-1:0] matrix_a,matrix_b,
    output reg [32*N*N-1:0] matrix_c,
    output wire busy,
    output reg done
);
    // the steps: wait, clear, feed numbers into the grid, save the answers
    localparam IDLE=0,CLEAR=1,COMPUTE=2,STORE=3;
    localparam CYCLES=3*N-2, TW=(CYCLES<=1?1:$clog2(CYCLES));   // how many clocks the feeding takes

    reg [1:0] state;
    reg [TW-1:0] t;                  // the clock step we are on while feeding
    reg [8*N*N-1:0] a_buf,b_buf;     // saved copies of the inputs
    reg [8*N-1:0] a_edge,b_edge;     // numbers going into the grid right now
    reg [N-1:0] av,bv;
    wire [8*N-1:0] next_a,next_b;    // numbers for the next clock
    wire [N-1:0] next_av,next_bv;
    wire [32*N*N-1:0] results;

    assign busy=(state!=IDLE);

    // get the next step's numbers one clock early, so timing is easier at 100 MHz
    wire fetch = (state==CLEAR) || (state==COMPUTE && t<CYCLES-1);
    wire [TW-1:0] fetch_t = (state==CLEAR) ? 0 : t+1'b1;

    // the scheduler works out which numbers to send at each step
    input_skewing #(.N(N),.TW(TW)) scheduler(
        .active(fetch),
        .t(fetch_t),
        .matrix_a(a_buf),
        .matrix_b(b_buf),
        .a_edge(next_a),
        .b_edge(next_b),
        .a_valid(next_av),
        .b_valid(next_bv)
    );

    // hold them in registers for one clock before the grid uses them
    always @(posedge clk) begin
        a_edge<=next_a;
        b_edge<=next_b;
        av<=reset ? 0 : next_av;
        bv<=reset ? 0 : next_bv;
    end

    // the grid of cells that does the maths
    systolic_array #(.N(N)) array_core(
        .clk(clk),
        .reset(reset),
        .clear(state==CLEAR),
        .a_edge(a_edge),
        .b_edge(b_edge),
        .a_valid(av),
        .b_valid(bv),
        .results(results)
    );

    always @(posedge clk) begin
        if(reset) begin
            state<=IDLE;
            t<=0;
            a_buf<=0;
            b_buf<=0;
            matrix_c<=0;
            done<=0;
        end
        else begin
            done<=0;
            case(state)
                // start: save the inputs and begin
                IDLE: begin
                    if(start) begin
                        a_buf<=matrix_a;
                        b_buf<=matrix_b;
                        t<=0;
                        state<=CLEAR;
                    end
                end

                CLEAR: begin
                    t<=0;
                    state<=COMPUTE;
                end

                // keep feeding until every number has gone through
                COMPUTE: begin
                    if(t==CYCLES-1)
                        state<=STORE;
                    else
                        t<=t+1'b1;
                end

                // copy the answers out and tell the caller we are done
                STORE: begin
                    matrix_c<=results;
                    done<=1;
                    state<=IDLE;
                end

                default: state<=IDLE;
            endcase
        end
    end
endmodule
