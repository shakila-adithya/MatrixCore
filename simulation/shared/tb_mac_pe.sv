`timescale 1ns/1ps

// Test for the MAC unit (multiply and add) and the systolic cell that contains it.
module tb_mac_pe;
    reg clk=0; always #5 clk=~clk;
    reg reset=1,clear=0,av=0,bv=0;
    reg signed [7:0] a=0,b=0;
    wire signed [7:0] ao,bo;
    wire avo,bvo;
    wire signed [31:0] acc,mac_acc;
    mac_unit mac(clk,reset,clear,av&&bv,a,b,mac_acc);
    processing_element pe(clk,reset,clear,a,b,av,bv,ao,bo,avo,bvo,acc);
    // apply one clock of inputs, then check the running total and that the cell passes its inputs on (or clears them)
    task automatic tick_check(input integer aa,bb,input bit va,vb,cl,input integer expected);
        begin
            @(negedge clk); a=aa; b=bb; av=va; bv=vb; clear=cl;
            @(posedge clk); #1;
            if(acc!==expected || mac_acc!==expected) $fatal(1,"MAC mismatch: %0d expected %0d",acc,expected);
            if(cl) begin if(avo||bvo||ao!==0||bo!==0) $fatal(1,"PE clear failed"); end
            else if(ao!==a||bo!==b||avo!==va||bvo!==vb) $fatal(1,"Forwarding mismatch");
        end
    endtask
    initial begin
        repeat(2) @(negedge clk); reset=0;
        // the total builds up: 15, then -13, then the extreme -128 x -128; an input that is not valid must not be added
        tick_check(3,5,1,1,0,15);
        tick_check(-4,7,1,1,0,-13);
        tick_check(-128,-128,1,1,0,16371);
        tick_check(127,-128,1,0,0,16371);
        tick_check(127,-128,0,1,0,16371);
        tick_check(0,0,1,1,0,16371);
        tick_check(10,10,1,1,1,0);
        tick_check(127,-128,1,1,0,-16256);
        @(negedge clk); reset=1;
        @(posedge clk); #1;
        if(acc!==0||mac_acc!==0||avo||bvo) $fatal(1,"Reset failed");
        $display("MAC AND PE TESTS PASSED"); $finish;
    end
    initial begin #10000; $fatal(1,"Timeout"); end
endmodule
