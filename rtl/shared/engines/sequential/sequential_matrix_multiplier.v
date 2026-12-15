`timescale 1ns/1ps

// Sequential matrix multiplier: one MAC unit computes the outputs one at a time (about 96 clocks for 4x4).
module sequential_matrix_multiplier #(parameter N=4)(input wire clk,reset,start,
    input wire [8*N*N-1:0] matrix_a,matrix_b,
    output reg [32*N*N-1:0] matrix_c,output wire busy,output reg done);
    // states: wait, clear the MAC, multiply-add along k, store the result
    localparam IDLE=0,CLEAR=1,COMPUTE=2,STORE=3;
    localparam IW=(N<=1?1:$clog2(N));
    reg [1:0] state;
    reg [IW-1:0] i,j,k;
    reg [8*N*N-1:0] a_buf,b_buf;
    reg [32*N*N-1:0] c_buf;
    wire signed [7:0] a=a_buf[8*(i*N+k)+:8];
    wire signed [7:0] b=b_buf[8*(k*N+j)+:8];
    wire signed [31:0] acc;
    reg [32*N*N-1:0] c_next;
    always @* begin c_next=c_buf; c_next[32*(i*N+j)+:32]=acc; end
    assign busy=state!=IDLE;
    mac_unit mac(.clk(clk),.reset(reset),.clear(state==CLEAR),.enable(state==COMPUTE),.a(a),.b(b),.acc(acc));
    always @(posedge clk) begin
        if(reset) begin state<=IDLE; i<=0; j<=0; k<=0; a_buf<=0; b_buf<=0; c_buf<=0; matrix_c<=0; done<=0; end
        else begin
            done<=0;
            case(state)
                IDLE: if(start) begin a_buf<=matrix_a; b_buf<=matrix_b; c_buf<=0; i<=0; j<=0; k<=0; state<=CLEAR; end
                CLEAR: begin k<=0; state<=COMPUTE; end
                COMPUTE: if(k==N-1) state<=STORE; else k<=k+1'b1;
                STORE: begin
                    c_buf<=c_next;
                    if(i==N-1 && j==N-1) begin matrix_c<=c_next; done<=1; state<=IDLE; end
                    else begin
                        if(j==N-1) begin j<=0; i<=i+1'b1; end else j<=j+1'b1;
                        state<=CLEAR;
                    end
                end
                default: state<=IDLE;
            endcase
        end
    end
endmodule
