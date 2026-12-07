`timescale 1ns/1ps
// Board interface fixed at 4x4. ENGINE: 0 sequential, 1 broadcast, 2 systolic.
module matrixcore_top #(parameter CLK_HZ=100000000, BAUD=115200, ENGINE=2)(
    input wire CLK100MHZ, CPU_RESETN, UART_TXD_IN,
    output wire UART_RXD_OUT, output wire [2:0] LED);
    wire clk=CLK100MHZ;
    (* ASYNC_REG="TRUE" *) reg [1:0] rst_pipe=2'b11;
    always @(posedge clk or negedge CPU_RESETN) begin
        if(!CPU_RESETN) rst_pipe<=2'b11; else rst_pipe<={rst_pipe[0],1'b0};
    end
    wire reset=rst_pipe[1];
    wire [7:0] rx_data;
    wire rx_valid,rx_error,tx_busy,core_busy,core_done;
    reg tx_start,core_start;
    reg [7:0] tx_data;
    reg [127:0] a_buf,b_buf;
    wire [511:0] matrix_c;
    reg [511:0] result_buf;
    uart_rx #(.CLK_HZ(CLK_HZ),.BAUD(BAUD)) rx(.clk(clk),.reset(reset),.rx(UART_TXD_IN),.data(rx_data),.valid(rx_valid),.frame_error(rx_error));
    uart_tx #(.CLK_HZ(CLK_HZ),.BAUD(BAUD)) tx(.clk(clk),.reset(reset),.start(tx_start),.data(tx_data),.tx(UART_RXD_OUT),.busy(tx_busy));
    generate
        if(ENGINE==0) begin: SEQ
            sequential_matrix_multiplier #(.N(4)) core(.clk(clk),.reset(reset),.start(core_start),.matrix_a(a_buf),.matrix_b(b_buf),.matrix_c(matrix_c),.busy(core_busy),.done(core_done));
        end else if(ENGINE==1) begin: PAR
            parallel_matrix_multiplier #(.N(4)) core(.clk(clk),.reset(reset),.start(core_start),.matrix_a(a_buf),.matrix_b(b_buf),.matrix_c(matrix_c),.busy(core_busy),.done(core_done));
        end else begin: SYS
            systolic_matrix_multiplier #(.N(4)) core(.clk(clk),.reset(reset),.start(core_start),.matrix_a(a_buf),.matrix_b(b_buf),.matrix_c(matrix_c),.busy(core_busy),.done(core_done));
        end
    endgenerate
    localparam H0=0,H1=1,LOAD=2,CHECK=3,WAIT_CORE=4,SEND=5,TX_ACCEPT=6,TX_FINISH=7;
    localparam TIMEOUT=CLK_HZ/10;
    reg [2:0] state;
    reg [5:0] load_idx;
    reg [6:0] send_idx;
    reg [7:0] request_xor,response_xor;
    integer idle_count;
    reg success,error;
    assign LED={error,success,(state!=H0 && state!=H1)};
    always @(posedge clk) begin
        if(reset) begin
            state<=H0; load_idx<=0; send_idx<=0; request_xor<=0; response_xor<=0;
            idle_count<=0; a_buf<=0; b_buf<=0; result_buf<=0;
            tx_start<=0; core_start<=0; tx_data<=0; success<=0; error<=0;
        end else begin
            tx_start<=0; core_start<=0;
            if(state==LOAD || state==CHECK) begin
                if(rx_valid) idle_count<=0; else idle_count<=idle_count+1;
            end else idle_count<=0;
            if((state==LOAD || state==CHECK || state==H1) && rx_error) begin state<=H0; error<=1; end
            else if((state==LOAD || state==CHECK) && idle_count>=TIMEOUT) begin state<=H0; error<=1; end
            else case(state)
                H0: if(rx_valid && rx_data==8'hA5) state<=H1;
                H1: if(rx_valid) begin
                    if(rx_data==8'h5A) begin load_idx<=0; request_xor<=0; success<=0; error<=0; state<=LOAD; end
                    else if(rx_data!=8'hA5) state<=H0;
                end
                LOAD: if(rx_valid) begin
                    if(load_idx<16) a_buf[8*load_idx+:8]<=rx_data;
                    else b_buf[8*(load_idx-16)+:8]<=rx_data;
                    request_xor<=request_xor^rx_data;
                    if(load_idx==31) state<=CHECK; else load_idx<=load_idx+1'b1;
                end
                CHECK: if(rx_valid) begin
                    if(rx_data==request_xor) begin core_start<=1; state<=WAIT_CORE; end
                    else begin error<=1; state<=H0; end
                end
                WAIT_CORE: if(core_done) begin result_buf<=matrix_c; send_idx<=0; response_xor<=0; state<=SEND; end
                SEND: if(!tx_busy) begin
                    if(send_idx==0) tx_data<=8'h5A;
                    else if(send_idx==1) tx_data<=8'hA5;
                    else if(send_idx==66) tx_data<=response_xor;
                    else begin tx_data<=result_buf[8*(send_idx-2)+:8]; response_xor<=response_xor^result_buf[8*(send_idx-2)+:8]; end
                    tx_start<=1; state<=TX_ACCEPT;
                end
                TX_ACCEPT: if(tx_busy) state<=TX_FINISH;
                TX_FINISH: if(!tx_busy) begin
                    if(send_idx==66) begin success<=1; state<=H0; end
                    else begin send_idx<=send_idx+1'b1; state<=SEND; end
                end
                default: state<=H0;
            endcase
        end
    end
endmodule
