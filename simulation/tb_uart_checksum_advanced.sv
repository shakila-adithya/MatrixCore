`timescale 1ns/1ps

module uart_checksum_check #(parameter BAUD=1000000)(output reg finished=0);
    localparam CLK_HZ=100000000;
    localparam CPB=(CLK_HZ+BAUD/2)/BAUD;
    reg clk=0; always #5 clk=~clk;
    reg resetn=0, rx=1;
    wire tx;
    wire [2:0] led;
    matrixcore_top #(.CLK_HZ(CLK_HZ),.BAUD(BAUD),.ENGINE(2))
        dut(clk,resetn,rx,tx,led);

    wire [7:0] mon_data;
    wire mon_valid,mon_error;
    uart_rx #(.CLK_HZ(CLK_HZ),.BAUD(BAUD))
        monitor(clk,!resetn,tx,mon_data,mon_valid,mon_error);
    reg [7:0] observed [0:66];
    integer received=0, starts=0;
    reg reject_window=0;
    always @(posedge clk) begin
        if(!resetn) begin received<=0; starts<=0; end
        else begin
            if(mon_error) $fatal(1,"BAUD=%0d response framing error",BAUD);
            if(reject_window && (tx!==1'b1 || dut.core_start!==1'b0))
                $fatal(1,"BAUD=%0d corrupt request triggered TX/core",BAUD);
            if(dut.core_start) starts<=starts+1;
            if(mon_valid) begin
                observed[received%67]<=mon_data;
                received<=received+1;
            end
        end
    end

    integer a[0:15], b[0:15];
    task automatic send_byte(input [7:0] data);
        integer k;
        begin
            @(negedge clk); rx=0; repeat(CPB) @(negedge clk);
            for(k=0;k<8;k=k+1) begin
                rx=data[k]; repeat(CPB) @(negedge clk);
            end
            rx=1; repeat(CPB) @(negedge clk);
        end
    endtask
    task automatic send_frame(input [7:0] xor_mask);
        integer k;
        reg [7:0] checksum;
        begin
            checksum=0;
            send_byte(8'hA5); send_byte(8'h5A);
            for(k=0;k<16;k=k+1) begin
                send_byte(a[k][7:0]); checksum=checksum^a[k][7:0];
            end
            for(k=0;k<16;k=k+1) begin
                send_byte(b[k][7:0]); checksum=checksum^b[k][7:0];
            end
            send_byte(checksum^xor_mask);
        end
    endtask
    task automatic check_response(input integer previous_rx, input integer previous_starts);
        integer elapsed,i,j,k,p;
        reg signed [31:0] got,expected;
        reg [7:0] checksum;
        begin
            elapsed=0;
            while ((received<previous_rx+67 || led[1]!==1'b1 || led[0]!==1'b0)
                   && elapsed<70*(10*CPB+20)) begin
                @(negedge clk); elapsed=elapsed+1;
            end
            if(received!=previous_rx+67 || led!==3'b010 || starts!=previous_starts+1)
                $fatal(1,"BAUD=%0d response count, LED, core start or timeout",BAUD);
            if(observed[0]!==8'h5A || observed[1]!==8'hA5)
                $fatal(1,"BAUD=%0d response header",BAUD);
            checksum=0;
            for(p=2;p<66;p=p+1) checksum=checksum^observed[p];
            if(checksum!==observed[66]) $fatal(1,"BAUD=%0d response XOR",BAUD);
            for(i=0;i<4;i=i+1) for(j=0;j<4;j=j+1) begin
                p=i*4+j; expected=0;
                for(k=0;k<4;k=k+1) expected=expected+a[i*4+k]*b[k*4+j];
                got={observed[5+4*p],observed[4+4*p],observed[3+4*p],observed[2+4*p]};
                if(got!==expected)
                    $fatal(1,"BAUD=%0d C[%0d,%0d] expected %0d got %0d",BAUD,i,j,expected,got);
            end
            repeat(10*CPB+20) @(negedge clk);
            if(received!=previous_rx+67 || starts!=previous_starts+1 || tx!==1'b1)
                $fatal(1,"BAUD=%0d unexpected additional response",BAUD);
        end
    endtask
    integer bitno,p,before_rx,before_starts;
    initial begin
        repeat(5) @(negedge clk); resetn=1; repeat(10) @(negedge clk);
        for(bitno=0;bitno<8;bitno=bitno+1) begin
            for(p=0;p<16;p=p+1) begin
                a[p]=p-8+bitno;
                b[p]=((p*3+bitno)%17)-8;
            end
            before_rx=received; before_starts=starts;
            reject_window=1;
            send_frame(8'h01<<bitno);
            repeat(10*CPB+20) @(negedge clk);
            if(received!=before_rx || starts!=before_starts || led!==3'b100 || tx!==1'b1)
                $fatal(1,"BAUD=%0d corrupt XOR bit %0d not rejected",BAUD,bitno);
            reject_window=0;
            $display("PASS CHECKSUM BAUD=%0d corrupt_bit=%0d rejected",BAUD,bitno);
            send_frame(8'h00);
            check_response(before_rx,before_starts);
            $display("PASS CHECKSUM BAUD=%0d recovery_bit=%0d 16 results and response XOR",BAUD,bitno);
        end
        if(received!=8*67 || starts!=8) $fatal(1,"BAUD=%0d final count",BAUD);
        finished=1;
    end
endmodule

module tb_uart_checksum_advanced;
    wire done_fast,done_default;
    uart_checksum_check #(.BAUD(1000000)) fast(done_fast);
    uart_checksum_check #(.BAUD(115200)) normal(done_default);
    initial begin
        wait(done_fast && done_default);
        $display("ALL UART CHECKSUM TESTS PASSED: 16 rejected requests, 16 recovery responses");
        $finish;
    end
    initial begin #200000000; $fatal(1,"Checksum test watchdog timeout"); end
endmodule
