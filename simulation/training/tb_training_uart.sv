`timescale 1ns/1ps

// End-to-end test of training_top through its UART pins, checked against the Python model
// (trainer_vectors_pkg): the chip trains itself from scratch, reports progress, hands back its
// weights, and classifies flowers, including the made-up demo flower.
//
// A scaled-down clock keeps the timeout short: 1 MHz clock, 10 kbaud (100 clocks per bit).
module tb_training_uart;
    import trainer_vectors_pkg::*;

    localparam CLK_HZ = 1000000;
    localparam BAUD   = 10000;
    localparam CPB    = CLK_HZ / BAUD;
    localparam TIMEOUT_CYCLES = CLK_HZ / 10;

    localparam [7:0] CMD_TRAIN = 8'h01, CMD_STATUS = 8'h02, CMD_CLASSIFY = 8'h03,
                     CMD_DUMP = 8'h04, CMD_NACK = 8'hFF;

    reg clk = 1'b0;
    always #500 clk = ~clk;

    reg  resetn = 1'b0;
    reg  rx = 1'b1;
    wire tx;
    wire [2:0] led;

    training_top #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) dut (
        .CLK100MHZ(clk), .CPU_RESETN(resetn),
        .UART_TXD_IN(rx), .UART_RXD_OUT(tx), .LED(led)
    );

    // ---- Monitor: collects every byte the board transmits -------------
    reg  [7:0] observed [0:127];
    integer    received = 0;
    wire [7:0] mon_data;
    wire       mon_valid, mon_error;

    uart_rx #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) monitor (
        .clk(clk), .reset(!resetn), .rx(tx),
        .data(mon_data), .valid(mon_valid), .frame_error(mon_error)
    );

    always @(posedge clk) begin
        if (!resetn) begin
            received <= 0;
        end else begin
            if (mon_error) $fatal(1, "TX framing error");
            if (mon_valid) begin
                if (received >= 120) $fatal(1, "Extra TX byte");
                observed[received] <= mon_data;
                received <= received + 1;
            end
        end
    end

    // ---- Sending --------------------------------------------------------
    task automatic send_byte(input [7:0] data);
        integer bitno;
        begin
            @(negedge clk); rx = 1'b0;
            repeat (CPB) @(negedge clk);
            for (bitno = 0; bitno < 8; bitno = bitno + 1) begin
                rx = data[bitno];
                repeat (CPB) @(negedge clk);
            end
            rx = 1'b1;
            repeat (CPB) @(negedge clk);
        end
    endtask

    task automatic send_request(input [7:0] cmd, input [31:0] args, input bit corrupt);
        reg [7:0] sum;
        integer i;
        begin
            sum = cmd;
            send_byte(8'hA5);
            send_byte(8'h7C);
            send_byte(cmd);
            for (i = 0; i < 4; i = i + 1) begin
                send_byte(args[8*i +: 8]);
                sum = sum ^ args[8*i +: 8];
            end
            send_byte(corrupt ? (sum ^ 8'h01) : sum);
        end
    endtask

    // ---- Checking -------------------------------------------------------
    integer checks = 0;

    // Waits for an answer with `length` payload bytes and checks header, command, checksum.
    task automatic get_response(input [7:0] cmd, input integer length);
        reg [7:0] sum;
        integer i;
        begin
            wait (received == length + 4);
            repeat (50) @(negedge clk);
            if (observed[0] !== 8'h7C || observed[1] !== 8'hA5)
                $fatal(1, "cmd %h: response header wrong", cmd);
            if (observed[2] !== cmd)
                $fatal(1, "cmd %h: response command was %h", cmd, observed[2]);
            sum = cmd;
            for (i = 0; i < length; i = i + 1) sum = sum ^ observed[3 + i];
            if (observed[length + 3] !== sum)
                $fatal(1, "cmd %h: response checksum wrong", cmd);
            // LED[0] (working) is on while the chip trains; success on, error off
            if (led[1] !== 1'b1 || led[2] !== 1'b0) $fatal(1, "LEDs after success: success on, error off; got %b", led);
            checks = checks + 1;
        end
    endtask

    task automatic done_with_response;
        begin
            @(negedge clk);
            received = 0;
        end
    endtask

    task automatic expect_nack(input [7:0] cmd, input [7:0] reason);
        begin
            get_response(CMD_NACK, 2);
            if (observed[3] !== cmd || observed[4] !== reason)
                $fatal(1, "NACK for %h: expected reason %h, got cmd %h reason %h", cmd, reason, observed[3], observed[4]);
            done_with_response();
        end
    endtask

    task automatic expect_silence(input string what);
        begin
            repeat (CPB * 20) @(negedge clk);
            if (received !== 0) $fatal(1, "%s: board answered but should not have", what);
            checks = checks + 1;
        end
    endtask

    // STATUS: flags, epoch, train hits, test hits
    reg [7:0]  st_flags;
    reg [15:0] st_epoch;
    reg [7:0]  st_train, st_test;
    task automatic read_status;
        begin
            send_request(CMD_STATUS, 32'd0, 1'b0);
            get_response(CMD_STATUS, 5);
            st_flags = observed[3];
            st_epoch = {observed[5], observed[4]};
            st_train = observed[6];
            st_test  = observed[7];
            done_with_response();
        end
    endtask

    task automatic check_dump(input int which);
        logic [671:0] got;
        integer i;
        begin
            send_request(CMD_DUMP, 32'd0, 1'b0);
            get_response(CMD_DUMP, 84);
            for (i = 0; i < 84; i = i + 1) got[8*i +: 8] = observed[3 + i];
            if (got !== final_network(which))
                $fatal(1, "DUMP differs from the Python model (seed %0d)", which);
            checks = checks + 1;
            done_with_response();
        end
    endtask

    task automatic classify_and_check(input int index);
        logic [103:0] got;
        integer i;
        begin
            send_request(CMD_CLASSIFY, classify_input(index), 1'b0);
            get_response(CMD_CLASSIFY, 13);
            for (i = 0; i < 13; i = i + 1) got[8*i +: 8] = observed[3 + i];
            if (got[95:0] !== classify_scores(index) || got[103:96] !== classify_class(index))
                $fatal(1, "classify %0d: expected scores %h class %0d, got %h class %0d",
                       index, classify_scores(index), classify_class(index), got[95:0], got[103:96]);
            checks = checks + 1;
            done_with_response();
        end
    endtask

    // Starts training and waits for it to finish, polling STATUS like the PC does.
    integer polls;
    task automatic train_and_wait(input [15:0] the_seed, input int which);
        begin
            send_request(CMD_TRAIN, {16'd100, the_seed}, 1'b0);
            get_response(CMD_TRAIN, 1);
            if (observed[3] !== 8'h00) $fatal(1, "TRAIN was not accepted");
            done_with_response();

            // while it works, other commands are refused
            send_request(CMD_CLASSIFY, classify_input(0), 1'b0);
            expect_nack(CMD_CLASSIFY, 8'h01);
            send_request(CMD_TRAIN, {16'd1, the_seed}, 1'b0);
            expect_nack(CMD_TRAIN, 8'h01);
            send_request(CMD_DUMP, 32'd0, 1'b0);
            expect_nack(CMD_DUMP, 8'h01);

            polls = 0;
            read_status();
            if (!st_flags[0]) $fatal(1, "STATUS should say working right after TRAIN");
            while (st_flags[0]) begin
                read_status();
                polls = polls + 1;
            end
            if (!st_flags[1]) $fatal(1, "STATUS should say trained after the work is done");
            if (st_epoch !== EPOCHS) $fatal(1, "epochs done: %0d", st_epoch);
            if (st_train !== final_train_hits(which) || st_test !== final_test_hits(which))
                $fatal(1, "hits: expected %0d/%0d, got %0d/%0d",
                       final_train_hits(which), final_test_hits(which), st_train, st_test);
            $display("seed %h trained on the chip: train %0d/120 right, test %0d/30 right (%0d status polls)",
                     the_seed, st_train, st_test, polls);
            checks = checks + 1;
        end
    endtask

    integer i;
    initial begin
        repeat (5) @(negedge clk);
        resetn = 1'b1;
        repeat (10) @(negedge clk);

        // 1. before any training: nothing learned yet
        read_status();
        if (st_flags !== 8'h00 || st_epoch !== 16'd0) $fatal(1, "fresh chip should be idle, flags %h", st_flags);
        send_request(CMD_CLASSIFY, classify_input(0), 1'b0);
        expect_nack(CMD_CLASSIFY, 8'h02);

        // 2. bad requests get no answer and light the error LED
        send_request(CMD_STATUS, 32'd0, 1'b1);
        expect_silence("bad checksum");
        if (led !== 3'b100) $fatal(1, "Bad checksum should light the error LED, got %b", led);
        send_request(8'h55, 32'd0, 1'b0);
        expect_silence("unknown command");
        if (led !== 3'b100) $fatal(1, "Unknown command should light the error LED, got %b", led);
        send_byte(8'h00);
        send_byte(8'hA5);
        send_byte(8'hA5);
        send_byte(8'h13);
        read_status();       // still works after junk

        // 3. a stalled request times out
        send_byte(8'hA5);
        send_byte(8'h7C);
        send_byte(CMD_STATUS);
        repeat (TIMEOUT_CYCLES + 2000) @(negedge clk);
        if (led !== 3'b100) $fatal(1, "Timeout should light the error LED, got %b", led);
        if (received !== 0) $fatal(1, "Timed-out request must not be answered");
        checks = checks + 1;

        // 4. train from scratch on the chip, then read back and use the result
        train_and_wait(SEED_A, 0);
        check_dump(0);
        for (i = 0; i < CLASSIFY_COUNT; i = i + 1) classify_and_check(i);

        // 5. the made-up demo flower: the chip says what the Python model says
        $display("demo flower (6.1 2.8 4.6 1.4 cm): the trained chip says species %0d (checked above)", classify_class(NEW_SAMPLE_CLASSIFY_INDEX));

        // 6. another random start learns a different network, also exactly as the model says
        train_and_wait(SEED_B, 1);
        check_dump(1);

        $display("ALL TRAINING UART TESTS PASSED: %0d exact checks", checks);
        $finish;
    end

    initial begin
        #4000000000000;
        $fatal(1, "Training UART testbench timeout");
    end
endmodule
