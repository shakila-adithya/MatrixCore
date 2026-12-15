`timescale 1ns/1ps

// Parallel matrix multiplier: every output has its own MAC, so all of them finish together (about 6 clocks for 4x4).
module parallel_matrix_multiplier #(parameter N=4)(input wire clk,reset,start,
    input wire [8*N*N-1:0] matrix_a,matrix_b,
    output reg [32*N*N-1:0] matrix_c,output wire busy,output reg done);
    // states: wait, clear the MACs, multiply-add along k, store the results
    localparam IDLE=0,CLEAR=1,COMPUTE=2,STORE=3;
    localparam KW=(N<=1?1:$clog2(N));
    reg [1:0] state;
    reg [KW-1:0] k;
    reg [8*N*N-1:0] a_buf,b_buf;
    wire [32*N*N-1:0] results;
    assign busy=state!=IDLE;
    genvar i,j;
    generate for(i=0;i<N;i=i+1) begin: ROW
        for(j=0;j<N;j=j+1) begin: COL
            wire signed [7:0] a=a_buf[8*(i*N+k)+:8];
            wire signed [7:0] b=b_buf[8*(k*N+j)+:8];
            mac_unit mac(.clk(clk),.reset(reset),.clear(state==CLEAR),.enable(state==COMPUTE),
                .a(a),.b(b),.acc(results[32*(i*N+j)+:32]));
        end
    end endgenerate
    always @(posedge clk) begin
        if(reset) begin state<=IDLE; k<=0; a_buf<=0; b_buf<=0; matrix_c<=0; done<=0; end
        else begin
            done<=0;
            case(state)
                IDLE: if(start) begin a_buf<=matrix_a; b_buf<=matrix_b; k<=0; state<=CLEAR; end
                CLEAR: begin k<=0; state<=COMPUTE; end
                COMPUTE: if(k==N-1) state<=STORE; else k<=k+1'b1;
                STORE: begin matrix_c<=results; done<=1; state<=IDLE; end
                default: state<=IDLE;
            endcase
        end
    end
endmodule
