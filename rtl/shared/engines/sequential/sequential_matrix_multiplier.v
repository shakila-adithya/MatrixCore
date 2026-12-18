`timescale 1ns/1ps

// Small but slow: one calculator works out the 16 answers one after another.
module sequential_matrix_multiplier #(parameter N=4)(
    input wire clk,reset,start,
    input wire [8*N*N-1:0] matrix_a,matrix_b,
    output reg [32*N*N-1:0] matrix_c,
    output wire busy,
    output reg done
);
    // the steps: wait, clear the total, multiply and add, save this answer
    localparam IDLE=0,CLEAR=1,COMPUTE=2,STORE=3;
    localparam IW=(N<=1?1:$clog2(N));

    reg [1:0] state;
    reg [IW-1:0] i,j,k;              // i = row, j = column, k = position inside the sum
    reg [8*N*N-1:0] a_buf,b_buf;     // saved copies of the inputs
    reg [32*N*N-1:0] c_buf;          // the answers collected so far

    wire signed [7:0] a=a_buf[8*(i*N+k)+:8];
    wire signed [7:0] b=b_buf[8*(k*N+j)+:8];
    wire signed [31:0] acc;
    reg [32*N*N-1:0] c_next;

    // c_next is c_buf with the newly finished answer put in its place
    always @* begin
        c_next=c_buf;
        c_next[32*(i*N+j)+:32]=acc;
    end

    assign busy=state!=IDLE;

    // the only calculator
    mac_unit mac(
        .clk(clk),
        .reset(reset),
        .clear(state==CLEAR),
        .enable(state==COMPUTE),
        .a(a),
        .b(b),
        .acc(acc)
    );

    always @(posedge clk) begin
        if(reset) begin
            state<=IDLE;
            i<=0;
            j<=0;
            k<=0;
            a_buf<=0;
            b_buf<=0;
            c_buf<=0;
            matrix_c<=0;
            done<=0;
        end
        else begin
            done<=0;
            case(state)
                // start: save the inputs, begin at answer (0,0)
                IDLE: begin
                    if(start) begin
                        a_buf<=matrix_a;
                        b_buf<=matrix_b;
                        c_buf<=0;
                        i<=0;
                        j<=0;
                        k<=0;
                        state<=CLEAR;
                    end
                end

                CLEAR: begin
                    k<=0;
                    state<=COMPUTE;
                end

                // add up the products for this one answer
                COMPUTE: begin
                    if(k==N-1)
                        state<=STORE;
                    else
                        k<=k+1'b1;
                end

                STORE: begin
                    c_buf<=c_next;
                    // last answer: output everything and finish
                    if(i==N-1 && j==N-1) begin
                        matrix_c<=c_next;
                        done<=1;
                        state<=IDLE;
                    end
                    else begin
                        // move to the next answer: next column, or next row after the last column
                        if(j==N-1) begin
                            j<=0;
                            i<=i+1'b1;
                        end
                        else begin
                            j<=j+1'b1;
                        end
                        state<=CLEAR;
                    end
                end

                default: state<=IDLE;
            endcase
        end
    end
endmodule
