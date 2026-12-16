`timescale 1ns/1ps

// Tests all three matrix engines against a plain software multiply, for table sizes 2, 4 and 8.
// engine_check runs the tests for one table size.
module engine_check #(parameter N=4)(output reg finished=0);
    reg clk=0; always #5 clk=~clk;
    reg reset=1,start=0;
    reg [8*N*N-1:0] a=0,b=0;
    wire [32*N*N-1:0] c0,c1,c2;
    wire busy0,busy1,busy2,done0,done1,done2;
    sequential_matrix_multiplier #(.N(N)) seq(clk,reset,start,a,b,c0,busy0,done0);
    parallel_matrix_multiplier #(.N(N)) par(clk,reset,start,a,b,c1,busy1,done1);
    systolic_matrix_multiplier #(.N(N)) sys(clk,reset,start,a,b,c2,busy2,done2);
    reg [32*N*N-1:0] expected;   // the correct answer worked out in plain maths
    integer i,j,k,q,v,elapsed,l0,l1,l2;
    // run one test: work out the right answer, start all three engines, and check each one's answer and timing
    task automatic run_case(input integer case_id);
        integer r,c,h,acc;
        reg signed [7:0] x,y;
        begin
            expected=0;
            for(r=0;r<N;r=r+1) for(c=0;c<N;c=c+1) begin
                acc=0;
                for(h=0;h<N;h=h+1) begin
                    x=a[8*(r*N+h)+:8]; y=b[8*(h*N+c)+:8];
                    acc=acc+int'(x)*int'(y);
                end
                expected[32*(r*N+c)+:32]=acc;
            end
            // start all three engines together
            @(negedge clk); start=1;
            @(posedge clk); #1;
            if(!(busy0&&busy1&&busy2)) $fatal(1,"N=%0d start not accepted",N);
            @(negedge clk); start=0; a='1; b='0;
            elapsed=0; l0=0; l1=0; l2=0;
            // wait for each engine to finish, and count how many clocks it took
            while(l0==0 || l1==0 || l2==0) begin
                @(posedge clk); #1; elapsed=elapsed+1;
                if(done0) begin if(l0!=0 || c0!==expected || busy0) $fatal(1,"Sequential N=%0d case=%0d",N,case_id); l0=elapsed; end
                if(done1) begin if(l1!=0 || c1!==expected || busy1) $fatal(1,"Parallel N=%0d case=%0d",N,case_id); l1=elapsed; end
                if(done2) begin if(l2!=0 || c2!==expected || busy2) $fatal(1,"Systolic N=%0d case=%0d",N,case_id); l2=elapsed; end
                if(elapsed>N*N*(N+2)+10) $fatal(1,"Timeout N=%0d",N);
            end
            // each engine must take exactly the expected number of clocks
            if(l0!=N*N*(N+2) || l1!=N+2 || l2!=3*N) $fatal(1,"Latency mismatch N=%0d: %0d %0d %0d",N,l0,l1,l2);
            @(posedge clk); #1;
            if(done0||done1||done2) $fatal(1,"Done not a pulse");
            $display("PASS N=%0d case=%0d cycles seq/par/sys=%0d/%0d/%0d",N,case_id,l0,l1,l2);
            @(negedge clk);
        end
    endtask
    initial begin
        repeat(3) @(negedge clk); reset=0;
        // a few hand-picked tables, including the extremes (-128 and 127)
        for(i=0;i<N*N;i=i+1) begin a[8*i+:8]=i+1; b[8*i+:8]=i+5; end
        run_case(0);
        a=0; b='1; run_case(1);
        for(i=0;i<N*N;i=i+1) begin a[8*i+:8]=8'h80; b[8*i+:8]=8'h80; end
        run_case(2);
        for(i=0;i<N*N;i=i+1) begin a[8*i+:8]=8'h80; b[8*i+:8]=8'h7f; end
        run_case(3);
        for(i=0;i<N*N;i=i+1) begin a[8*i+:8]=(i/N==i%N)?1:0; b[8*i+:8]=i-12; end
        run_case(4);
        // then 20 random tables
        for(q=0;q<20;q=q+1) begin
            for(i=0;i<N*N;i=i+1) begin a[8*i+:8]=$urandom; b[8*i+:8]=$urandom; end
            run_case(q+5);
        end

        // reset in the middle of a job: everything must stop and go back to the start
        a='1; b='1; start=1;
        @(negedge clk); start=0; reset=1;
        @(posedge clk); #1;
        if(busy0||busy1||busy2||done0||done1||done2||c0!==0||c1!==0||c2!==0) $fatal(1,"Reset recovery failed");
        @(negedge clk); reset=0; a='1; b='1; run_case(25);
        finished=1;
    end
endmodule
// runs the three table sizes together and waits for all to finish
module tb_matrix_engines;
    wire f2,f4,f8;
    engine_check #(.N(2)) check2(f2);
    engine_check #(.N(4)) check4(f4);
    engine_check #(.N(8)) check8(f8);
    initial begin wait(f2&&f4&&f8); $display("ALL MATRIX ENGINE TESTS PASSED"); $finish; end
    initial begin #1000000; $fatal(1,"Global timeout"); end
endmodule
