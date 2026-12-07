`timescale 1ns/1ps
module tb_matrixcore_uart;
    localparam CLK_HZ=100000000, BAUD=1000000, CPB=100;
    reg clk=0; always #5 clk=~clk;
    reg resetn=0,rx=1;
    wire tx; wire [2:0] led;
    matrixcore_top #(.CLK_HZ(CLK_HZ),.BAUD(BAUD)) dut(clk,resetn,rx,tx,led);
    reg [7:0] observed [0:66];
    wire [7:0] mon_data;
    wire mon_valid,mon_error;
    uart_rx #(.CLK_HZ(CLK_HZ),.BAUD(BAUD)) monitor(clk,!resetn,tx,mon_data,mon_valid,mon_error);
    integer received=0;
    always @(posedge clk) begin
        if(!resetn) received<=0;
        else begin
            if(mon_error) $fatal(1,"TX framing error");
            if(mon_valid) begin
                if(received>=67) $fatal(1,"Extra TX byte");
                observed[received]<=mon_data; received<=received+1;
            end
        end
    end
    task automatic send_byte(input [7:0] data);
        integer bitno;
        begin
            @(negedge clk); rx=0; repeat(CPB) @(negedge clk);
            for(bitno=0;bitno<8;bitno=bitno+1) begin rx=data[bitno]; repeat(CPB) @(negedge clk); end
            rx=1; repeat(CPB) @(negedge clk);
        end
    endtask
    task automatic send_frame(input bit corrupt);
        integer i; reg [7:0] checksum,d;
        begin
            checksum=0; send_byte(8'hA5); send_byte(8'h5A);
            for(i=0;i<32;i=i+1) begin
                if(i<16) d=(i/4==i%4)?1:0; else d=i-24;
                send_byte(d); checksum=checksum^d;
            end
            send_byte(corrupt?checksum^8'h01:checksum);
        end
    endtask
    integer j; reg signed [31:0] expected,got; reg [7:0] checksum;
    initial begin
        repeat(5) @(negedge clk); resetn=1; repeat(10) @(negedge clk);
        send_frame(1); repeat(200) @(negedge clk);
        if(!led[2] || received!=0) $fatal(1,"Bad checksum not rejected");
        send_frame(0);
        wait(received==67); repeat(200) @(negedge clk);
        if(observed[0]!==8'h5A || observed[1]!==8'hA5) $fatal(1,"Header mismatch");
        checksum=0;
        for(j=0;j<16;j=j+1) begin
            expected=j-8;
            got={observed[5+4*j],observed[4+4*j],observed[3+4*j],observed[2+4*j]};
            if(got!==expected) $fatal(1,"Result %0d expected %0d got %0d",j,expected,got);
        end
        for(j=2;j<66;j=j+1) checksum=checksum^observed[j];
        if(checksum!==observed[66] || !led[1] || led[2] || led[0]) $fatal(1,"Response status/checksum mismatch");
        $display("UART INTEGRATION TEST PASSED"); $finish;
    end
    initial begin #5000000; $fatal(1,"UART timeout"); end
endmodule
