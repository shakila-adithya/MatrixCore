`timescale 1ns/1ps
// MatrixCore v0.1: independent controller stress tests. No RTL changes.
module advanced_engine_check #(parameter N=4, KIND=0)(output reg finished=0);
    localparam LAT = (KIND==0) ? N*N*(N+2) : (KIND==1) ? N+2 : 3*N;
    reg clk=0; always #5 clk=~clk;
    reg reset=1, start=0;
    reg [8*N*N-1:0] a=0,b=0;
    wire [32*N*N-1:0] c;
    wire busy,done;
    generate
        if(KIND==0) begin: SEQ
            sequential_matrix_multiplier #(.N(N)) dut(clk,reset,start,a,b,c,busy,done);
        end else if(KIND==1) begin: PAR
            parallel_matrix_multiplier #(.N(N)) dut(clk,reset,start,a,b,c,busy,done);
        end else begin: SYS
            systolic_matrix_multiplier #(.N(N)) dut(clk,reset,start,a,b,c,busy,done);
        end
    endgenerate

    integer jobs=0, aborts=0;
    task automatic make_inputs(input integer pattern);
        integer i;
        begin
            for(i=0;i<N*N;i=i+1) begin
                case(pattern)
                    0: begin a[8*i+:8]=(i/N==i%N)?1:0; b[8*i+:8]=i-19; end
                    1: begin a[8*i+:8]=i*17-80; b[8*i+:8]=93-i*13; end
                    2: begin a[8*i+:8]=8'h80; b[8*i+:8]=8'h80; end
                    3: begin a[8*i+:8]=8'h80; b[8*i+:8]=8'h7f; end
                    default: begin a[8*i+:8]=i*7+pattern; b[8*i+:8]=pattern-i*9; end
                endcase
            end
        end
    endtask

    task automatic run_job(input integer pattern, input bit inject_busy_start);
        reg [32*N*N-1:0] expected, old_c;
        reg signed [7:0] x,y;
        integer r,col,k,sum,cycle;
        begin
            // Start on the first available edge, including immediately after done.
            @(negedge clk);
            make_inputs(pattern);
            old_c=c; expected=0;
            for(r=0;r<N;r=r+1) for(col=0;col<N;col=col+1) begin
                sum=0;
                for(k=0;k<N;k=k+1) begin
                    x=a[8*(r*N+k)+:8]; y=b[8*(k*N+col)+:8];
                    sum=sum+int'(x)*int'(y);
                end
                expected[32*(r*N+col)+:32]=sum;
            end
            start=1;
            @(posedge clk); #1;
            if(busy!==1'b1 || done!==1'b0 || c!==old_c)
                $fatal(1,"Start/hold failed N=%0d kind=%0d",N,KIND);
            for(cycle=1;cycle<=LAT;cycle=cycle+1) begin
                @(negedge clk);
                // Change external inputs after capture; pulse start while busy.
                a='1; b='0;
                start=inject_busy_start && (cycle==2);
                @(posedge clk); #1;
                if(cycle<LAT) begin
                    if(busy!==1'b1 || done!==1'b0 || c!==old_c)
                        $fatal(1,"Busy/hold failed N=%0d kind=%0d cycle=%0d",N,KIND,cycle);
                end else begin
                    if(busy!==1'b0 || done!==1'b1 || c!==expected)
                        $fatal(1,"Result/latency failed N=%0d kind=%0d pattern=%0d",N,KIND,pattern);
                end
            end
            jobs=jobs+1;
            $display("PASS ADV N=%0d kind=%0d job=%0d pattern=%0d busy_start=%0d latency=%0d",N,KIND,jobs,pattern,inject_busy_start,LAT);
        end
    endtask

    task automatic abort_job(input integer reset_cycle);
        integer cycle;
        begin
            @(negedge clk); make_inputs(1); start=1;
            @(posedge clk); #1;
            if(busy!==1'b1 || done!==1'b0) $fatal(1,"Abort start failed");
            for(cycle=1;cycle<reset_cycle;cycle=cycle+1) begin
                @(negedge clk); start=0;
                @(posedge clk); #1;
                if(busy!==1'b1 || done!==1'b0) $fatal(1,"Early completion before abort");
            end
            // Reset at the designated edge, including the would-be done edge.
            @(negedge clk); start=0; reset=1;
            @(posedge clk); #1;
            if(busy!==1'b0 || done!==1'b0 || c!=='0)
                $fatal(1,"Reset abort failed N=%0d kind=%0d cycle=%0d",N,KIND,reset_cycle);
            @(negedge clk); reset=0;
            repeat(LAT+1) begin
                @(posedge clk); #1;
                if(busy!==1'b0 || done!==1'b0 || c!=='0)
                    $fatal(1,"Ghost completion after reset N=%0d kind=%0d",N,KIND);
            end
            aborts=aborts+1;
            $display("PASS ABORT N=%0d kind=%0d reset_cycle=%0d",N,KIND,reset_cycle);
        end
    endtask

    initial begin
        repeat(3) @(negedge clk); reset=0;
        run_job(0,0);
        run_job(1,1);
        run_job(2,0);
        run_job(3,0);
        abort_job(1);   run_job(4,0);
        abort_job(2);   run_job(5,1);
        abort_job(LAT); run_job(6,0);
        @(posedge clk); #1;
        if(done!==1'b0 || busy!==1'b0) $fatal(1,"Final done pulse/idle failed");
        if(jobs!=7 || aborts!=3) $fatal(1,"Test count mismatch");
        $display("ADV COMPLETE N=%0d kind=%0d jobs=%0d aborts=%0d",N,KIND,jobs,aborts);
        finished=1;
    end
endmodule

module tb_matrix_advanced;
    wire [8:0] finished;
    genvar size_id,kind;
    generate for(size_id=0;size_id<3;size_id=size_id+1) begin: SIZE
        for(kind=0;kind<3;kind=kind+1) begin: ARCH
            advanced_engine_check #(.N(2**(size_id+1)),.KIND(kind)) check_engine(finished[3*size_id+kind]);
        end
    end endgenerate
    initial begin
        wait(&finished);
        $display("ALL ADVANCED MATRIX TESTS PASSED: 63 completed jobs, 27 reset aborts");
        $finish;
    end
    initial begin #1000000; $fatal(1,"Advanced test global timeout"); end
endmodule
