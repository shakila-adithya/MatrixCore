`timescale 1ns/1ps
// Standalone UART protocol stimulus and scoreboard. No production RTL edits.
// STEP: 4 header handling, 5 timeout, 6 consecutive, 7 reset, 8 recovery, 9 random.
module uart_verification_check #(
    parameter integer STEP=4, CLK_HZ=100000000, BAUD=1000000, ENGINE=2
)(output reg finished=0);
    localparam integer CPB=(CLK_HZ+BAUD/2)/BAUD;
    localparam integer TIMEOUT=CLK_HZ/10;
    localparam integer BYTE_CYCLES=10*CPB;
    localparam integer WAIT_RESPONSE=70*(BYTE_CYCLES+20);
    localparam real HALF_NS=500000000.0/CLK_HZ;
    reg clk=0; always #(HALF_NS) clk=~clk;
    reg resetn=0, rx=1;
    wire tx; wire [2:0] led;
    matrixcore_top #(.CLK_HZ(CLK_HZ),.BAUD(BAUD),.ENGINE(ENGINE))
        dut(clk,resetn,rx,tx,led);
    wire [7:0] mon_data;
    wire mon_valid,mon_error;
    uart_rx #(.CLK_HZ(CLK_HZ),.BAUD(BAUD))
        monitor(clk,!resetn,tx,mon_data,mon_valid,mon_error);
    reg [7:0] observed[0:66];
    integer received=0, starts=0, responses=0;
    reg reject_window=0;
    integer a[0:15], b[0:15];
    reg [31:0] rng=32'h2468ace1;
    // Counters sampled at posedge; stimulus/assertions run on negedge.
    always @(posedge clk) begin
        if(!resetn) begin received<=0; starts<=0; end
        else if(!dut.reset) begin
            if(mon_error) $fatal(1,"B%0d BAUD=%0d response framing error",STEP,BAUD);
            if(reject_window && (tx!==1'b1 || dut.core_start!==1'b0))
                $fatal(1,"B%0d BAUD=%0d rejected request caused TX/core start",STEP,BAUD);
            if(dut.core_start) starts<=starts+1;
            if(mon_valid) begin
                observed[received%67]<=mon_data;
                received<=received+1;
            end
        end
    end
    task automatic tick(input integer n);
        repeat(n) @(negedge clk);
    endtask
    task automatic send_serial(input [7:0] d, input bit good_stop);
        integer k;
        begin
            @(negedge clk); rx=0; tick(CPB);
            for(k=0;k<8;k=k+1) begin rx=d[k]; tick(CPB); end
            rx=good_stop; tick(CPB); rx=1;
        end
    endtask
    task automatic send_byte(input [7:0] d);
        send_serial(d,1);
    endtask
    task automatic header;
        begin send_byte(8'hA5); send_byte(8'h5A); end
    endtask
    function automatic [7:0] payload_xor;
        integer p; reg [7:0] x;
        begin x=0; for(p=0;p<16;p=p+1) x=x^a[p][7:0]^b[p][7:0]; payload_xor=x; end
    endfunction
    task automatic payload;
        integer p;
        begin
            for(p=0;p<16;p=p+1) send_byte(a[p][7:0]);
            for(p=0;p<16;p=p+1) send_byte(b[p][7:0]);
        end
    endtask
    task automatic frame;
        begin header(); payload(); send_byte(payload_xor()); end
    endtask
    task automatic pattern(input integer salt);
        integer p;
        begin
            for(p=0;p<16;p=p+1) begin
                a[p]=((p*11+salt*7)%256)-128;
                b[p]=((p*17+salt*13)%256)-128;
            end
            // Header values must be transparent inside the fixed-length payload.
            a[0]=-91; a[1]=90; b[14]=90; b[15]=-91;
        end
    endtask
    task automatic random_pattern(input integer trial);
        integer p;
        begin
            for(p=0;p<16;p=p+1) begin
                rng=rng*32'd1664525+32'd1013904223; a[p]=integer'(rng[31:24])-128;
                rng=rng*32'd1664525+32'd1013904223; b[p]=integer'(rng[31:24])-128;
            end
            if(trial==0) for(p=0;p<16;p=p+1) begin a[p]=-128; b[p]=-128; end
            if(trial==1) for(p=0;p<16;p=p+1) begin a[p]=127; b[p]=-128; end
            if(trial==2) for(p=0;p<16;p=p+1) begin a[p]=0; end
        end
    endtask
    task automatic check_response(input integer prev_rx,input integer prev_start);
        integer elapsed,i,j,k,p;
        reg signed [31:0] expected,got;
        reg [7:0] x;
        begin
            elapsed=0;
            while ((received<prev_rx+67 || led!==3'b010) && elapsed<WAIT_RESPONSE) begin tick(1); elapsed=elapsed+1; end
            if(received!=prev_rx+67 || starts!=prev_start+1 || led!==3'b010)
                $fatal(1,"B%0d BAUD=%0d response count/LED/start/timeout: rx=%0d starts=%0d led=%b",STEP,BAUD,received,starts,led);
            if(observed[0]!==8'h5A || observed[1]!==8'hA5) $fatal(1,"Response header mismatch");
            x=0; for(p=2;p<66;p=p+1) x=x^observed[p];
            if(x!==observed[66]) $fatal(1,"Response XOR mismatch");
            for(i=0;i<4;i=i+1) for(j=0;j<4;j=j+1) begin
                p=i*4+j; expected=0;
                for(k=0;k<4;k=k+1) expected=expected+a[i*4+k]*b[k*4+j];
                got={observed[5+4*p],observed[4+4*p],observed[3+4*p],observed[2+4*p]};
                if(got!==expected) $fatal(1,"B%0d BAUD=%0d engine=%0d C[%0d,%0d] expected %0d got %0d",STEP,BAUD,ENGINE,i,j,expected,got);
            end
            tick(BYTE_CYCLES+20);
            if(received!=prev_rx+67 || starts!=prev_start+1 || tx!==1'b1 || led!==3'b010)
                $fatal(1,"Extra response/start after completion");
            responses=responses+1;
        end
    endtask
    task automatic valid_request;
        integer r,s;
        begin r=received; s=starts; frame(); check_response(r,s); end
    endtask
    task automatic check_quiet(input integer r,input integer s,input bit expect_error);
        begin
            tick(2*BYTE_CYCLES+20);
            if(received!=r || starts!=s || tx!==1'b1 || led[0]!==1'b0 || led[2]!==expect_error || dut.state!==3'd0)
                $fatal(1,"B%0d BAUD=%0d quiet/reject check: led=%b rx=%0d starts=%0d",STEP,BAUD,led,received,starts);
        end
    endtask
    task automatic reset_board;
        begin
            @(negedge clk); reject_window=0; resetn=0; rx=1;
            tick(8); if(tx!==1'b1 || led!==3'b000) $fatal(1,"Reset did not clear TX/LED");
            resetn=1; tick(12);
            if(dut.state!==3'd0 || starts!=0 || received!=0 || tx!==1'b1) $fatal(1,"Reset did not restore idle");
        end
    endtask
    task automatic await_core;
        integer n;
        begin n=0; while(dut.core_busy!==1'b1 && n<BYTE_CYCLES+20) begin tick(1); n=n+1; end
            if(dut.core_busy!==1'b1) $fatal(1,"Core never became busy"); end
    endtask
    task automatic await_tx;
        integer n;
        begin n=0; while(dut.tx_busy!==1'b1 && n<WAIT_RESPONSE) begin tick(1); n=n+1; end
            if(dut.tx_busy!==1'b1) $fatal(1,"TX never became busy"); end
    endtask
    // For timeout tests measure clock cycles from the last accepted UART byte.
    task automatic check_timeout(input integer r,input integer s);
        integer elapsed,initial_count;
        begin
            initial_count=dut.idle_count; elapsed=0;
            if(dut.state!==3'd2 && dut.state!==3'd3) $fatal(1,"Expected partial packet state");
            while(led[2]!==1'b1 && elapsed<TIMEOUT+10) begin tick(1); elapsed=elapsed+1; end
            if(led!==3'b100 || dut.state!==3'd0 || initial_count+elapsed!=TIMEOUT+1)
                $fatal(1,"Timeout mismatch elapsed=%0d initial=%0d threshold=%0d led=%b",elapsed,initial_count,TIMEOUT,led);
            check_quiet(r,s,1);
            $display("PASS timeout CLK_HZ=%0d BAUD=%0d timeout threshold=%0d cycles",CLK_HZ,BAUD,TIMEOUT);
        end
    endtask
    integer r,s,t,k;
    reg [7:0] ck;
    initial begin
        reset_board(); pattern(0);
        case(STEP)
          4: begin
            r=received; s=starts; reject_window=1;
            send_byte(8'h00); send_byte(8'h5A); send_byte(8'hA5); send_byte(8'h00);
            send_byte(8'hFF); check_quiet(r,s,0); reject_window=0;
            $display("PASS packet BAUD=%0d noise and wrong/reversed header",BAUD);
            valid_request();
            r=received; s=starts;
            send_byte(8'hA5); send_byte(8'hA5); send_byte(8'h5A); payload(); send_byte(payload_xor());
            check_response(r,s);
            $display("PASS packet BAUD=%0d repeated prefix and header bytes in payload",BAUD);
          end
          5: begin
            r=received; s=starts; reject_window=1;
            header(); send_byte(8'h01); send_byte(8'h02);
            check_timeout(r,s); reject_window=0; valid_request();
            r=received; s=starts; reject_window=1;
            header(); payload(); check_timeout(r,s); reject_window=0; valid_request();
            // H1 is deliberately not covered by the top-level timeout condition.
            r=received; s=starts; reject_window=1; send_byte(8'hA5);
            tick(TIMEOUT+20);
            if(dut.state!==3'd1 || led[2]!==1'b0 || received!=r || starts!=s)
                $fatal(1,"Unexpected lone-prefix behavior");
            send_byte(8'h00); check_quiet(r,s,0); reject_window=0; valid_request();
            $display("PASS timeout CLK_HZ=%0d lone prefix persists (documented limitation), then recovers",CLK_HZ);
          end
          6: begin
            for(t=0;t<4;t=t+1) begin pattern(t+1); valid_request(); end
            $display("PASS consecutive BAUD=%0d four sequential host transactions",BAUD);
            pattern(7); r=received; s=starts; frame(); await_tx();
            // This extra complete request fits inside the remaining 67-byte response.
            frame(); check_response(r,s);
            tick(WAIT_RESPONSE);
            if(received!=r+67 || starts!=s+1 || led!==3'b010) $fatal(1,"Busy request was queued/accepted");
            pattern(8); valid_request();
            $display("PASS consecutive BAUD=%0d request during response ignored; next request works",BAUD);
          end
          7: begin
            // Reset during partial payload, with no accepted compute request.
            header(); send_byte(8'h11); if(dut.state!==3'd2) $fatal(1,"Expected LOAD");
            reset_board(); pattern(11); valid_request();
            $display("PASS reset BAUD=%0d partial-packet reset recovery",BAUD);
            // Send checksum through data bits, then observe actual core busy before
            // the end of the stop-bit period (normal send_byte would return too late).
            pattern(12); header(); payload(); ck=payload_xor();
            @(negedge clk); rx=0; tick(CPB);
            for(k=0;k<8;k=k+1) begin rx=ck[k]; tick(CPB); end
            rx=1; await_core(); reset_board(); pattern(13); valid_request();
            $display("PASS reset BAUD=%0d active computation reset recovery",BAUD);
            pattern(14); frame(); await_tx(); tick(2*CPB);
            if(dut.tx_busy!==1'b1) $fatal(1,"Expected active TX");
            reset_board(); pattern(15); valid_request();
            $display("PASS reset BAUD=%0d active transmission reset recovery",BAUD);
          end
          8: begin
            // Framing errors in H1, LOAD, CHECK; each must discard partial request.
            for(t=0;t<3;t=t+1) begin
                r=received; s=starts; reject_window=1;
                if(t==0) send_byte(8'hA5);
                else begin header(); if(t==1) send_byte(8'h11); else payload(); end
                send_serial(8'h00,0); check_quiet(r,s,1); reject_window=0;
                pattern(20+t); valid_request();
                $display("PASS recovery BAUD=%0d framing-error state=%0d recovered",BAUD,t);
            end
          end
          9: begin
            for(t=0;t<12;t=t+1) begin random_pattern(t); valid_request();
                $display("PASS random BAUD=%0d ENGINE=%0d trial=%0d",BAUD,ENGINE,t); end
          end
          default: $fatal(1,"Invalid STEP");
        endcase
        $display("PASS B%0d CLK_HZ=%0d BAUD=%0d ENGINE=%0d responses=%0d",STEP,CLK_HZ,BAUD,ENGINE,responses);
        finished=1;
    end
endmodule
