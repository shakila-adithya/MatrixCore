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
    reg btn_c = 0, btn_u = 0, btn_d = 0, btn_l = 0, btn_r = 0;
    reg [15:0] sw = 16'd0;
    wire [15:0] led_all;
    wire [2:0]  led = dut.ctl_status;   // {error, success, busy} of the UART controller

    training_top #(.CLK_HZ(CLK_HZ), .BAUD(BAUD)) dut (
        .CLK100MHZ(clk), .CPU_RESETN(resetn),
        .UART_TXD_IN(rx), .UART_RXD_OUT(tx), .LED(led_all),
        .BTNC(btn_c), .BTNU(btn_u), .BTND(btn_d), .BTNL(btn_l), .BTNR(btn_r), .SW(sw),
        .SEG(), .DP(), .AN()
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

    // ---- The 8-bit network on the matrix engines (LOADW / INFER) -------
    // Reference: a separate core given the model's fixed weights (nn_vectors_pkg::model_word, made
    // by the Python model), driven directly. Loading those same weights through the UART must make
    // the chip answer identically, cycle counts included.
    reg         ref_wr_en = 1'b0;
    reg  [3:0]  ref_wr_index = 4'd0;
    reg  [31:0] ref_wr_data = 32'd0;

    reg         ref_start = 1'b0;
    reg  [31:0] ref_inputs = 32'd0;
    reg  [1:0]  ref_engine = 2'd0;
    wire        ref_done;
    wire [1:0]  ref_used, ref_decision;
    wire [15:0] ref_total, ref_l1, ref_l2;
    wire [127:0] ref_hidden;
    wire [95:0]  ref_scores;
    nn_inference_core #(.ENGINE(3)) reference_core (
        .clk(clk), .reset(!resetn), .start(ref_start), .inputs(ref_inputs), .engine_select(ref_engine),
        .wr_en(ref_wr_en), .wr_index(ref_wr_index), .wr_data(ref_wr_data),
        .engine_used(ref_used), .cycles_total(ref_total), .cycles_l1(ref_l1), .cycles_l2(ref_l2),
        .busy(), .done(ref_done), .hidden_raw(ref_hidden), .scores(ref_scores), .decision(ref_decision)
    );

    // after the reset ends, give the reference core the model's 15 words
    integer ref_w;
    initial begin
        wait (resetn);
        for (ref_w = 0; ref_w < nn_vectors_pkg::PARAMETER_COUNT; ref_w = ref_w + 1) begin
            @(negedge clk);
            ref_wr_en = 1'b1; ref_wr_index = ref_w[3:0]; ref_wr_data = nn_vectors_pkg::model_word(ref_w);
        end
        @(negedge clk);
        ref_wr_en = 1'b0;
    end

    function automatic [31:0] param_word(input integer index);
        param_word = nn_vectors_pkg::model_word(index);
    endfunction

    task automatic load_word(input integer index);
        begin
            send_request(8'h10 + index[7:0], param_word(index), 1'b0);
            get_response(8'h10 + index[7:0], 1);
            if (observed[3] !== 8'h00) $fatal(1, "LOADW %0d not acknowledged", index);
            done_with_response();
        end
    endtask

    reg [127:0] got_hidden;
    reg [95:0]  got_scores;
    integer     k;
    task automatic infer_and_check(input [31:0] x, input [1:0] engine);
        reg [7:0] cmd;
        begin
            ref_inputs = x; ref_engine = engine;
            @(negedge clk); ref_start = 1'b1;
            @(negedge clk); ref_start = 1'b0;
            wait (ref_done);
            cmd = 8'h20 + {6'd0, engine};
            send_request(cmd, x, 1'b0);
            get_response(cmd, 36);
            got_hidden = 128'd0; got_scores = 96'd0;
            for (k = 0; k < 16; k = k + 1) got_hidden[8*k +: 8] = observed[3 + k];
            for (k = 0; k < 12; k = k + 1) got_scores[8*k +: 8] = observed[19 + k];
            if (got_hidden !== ref_hidden) $fatal(1, "INFER hidden values differ for x=%h engine %0d", x, engine);
            if (got_scores !== ref_scores) $fatal(1, "INFER scores differ for x=%h engine %0d", x, engine);
            if (observed[31] !== {6'd0, ref_decision}) $fatal(1, "INFER species differs for x=%h", x);
            if (observed[32] !== {6'd0, ref_used} || ref_used !== engine) $fatal(1, "INFER engine byte wrong");
            if ({observed[34], observed[33]} !== ref_total || {observed[36], observed[35]} !== ref_l1 ||
                {observed[38], observed[37]} !== ref_l2)
                $fatal(1, "INFER cycle counts differ (engine %0d): chip %0d/%0d/%0d, reference %0d/%0d/%0d", engine,
                       {observed[34], observed[33]}, {observed[36], observed[35]}, {observed[38], observed[37]},
                       ref_total, ref_l1, ref_l2);
            checks = checks + 1;
            done_with_response();
        end
    endtask

    integer w, e;
    task automatic matrix_engine_tests;
        begin
            // nothing loaded yet
            send_request(8'h22, 32'h01020304, 1'b0);
            expect_nack(8'h22, 8'h03);
            // 14 of 15 words are not enough
            for (w = 0; w < 14; w = w + 1) load_word(w);
            send_request(8'h20, 32'h01020304, 1'b0);
            expect_nack(8'h20, 8'h03);
            load_word(14);
            // all three engines, several flowers
            for (e = 0; e < 3; e = e + 1) begin
                infer_and_check(32'h0A_F6_12_F0, e[1:0]);
                infer_and_check(32'h00_00_00_00, e[1:0]);
                infer_and_check(32'h46_2D_E0_21, e[1:0]);
                infer_and_check(classify_input(0), e[1:0]);
            end
        end
    endtask

    // ---- the board's own buttons (PANEL = cmd 05) ----
    reg signed [7:0] p_tenths [0:3];
    reg [7:0] p_sel, p_engine, p_seq, p_flags, p_engine_used, p_train_seq;
    reg [15:0] p_cycles, p_seed, p_epochs;
    task automatic read_panel;
        integer i;
        begin
            send_request(8'h05, 32'd0, 1'b0);
            get_response(8'h05, 16);
            for (i = 0; i < 4; i = i + 1) p_tenths[i] = observed[3 + i];
            p_sel = observed[7]; p_engine = observed[8]; p_seq = observed[9]; p_flags = observed[10];
            p_cycles = {observed[12], observed[11]}; p_engine_used = observed[13];
            p_seed = {observed[15], observed[14]}; p_epochs = {observed[17], observed[16]}; p_train_seq = observed[18];
            done_with_response();
        end
    endtask
    task automatic press_c(input integer ms);
        begin btn_c = 1; repeat (ms * 1000) @(negedge clk); btn_c = 0; repeat (30000) @(negedge clk); end
    endtask
    // press one of the arrow buttons (1 up, 2 down, 3 left, 4 right) long enough to pass the debounce
    task automatic press_arrow(input integer which);
        begin
            case (which) 1: btn_u = 1; 2: btn_d = 1; 3: btn_l = 1; default: btn_r = 1; endcase
            repeat (25000) @(negedge clk);
            btn_u = 0; btn_d = 0; btn_l = 0; btn_r = 0;
            repeat (30000) @(negedge clk);
        end
    endtask
    task automatic flip_engine_switch;
        begin sw[0] = ~sw[0]; repeat (30000) @(negedge clk); end
    endtask

    reg [7:0] seq0, uart_class;
    task automatic panel_buttons_tests;
        integer i;
        begin
            // the panel knows the training the PC started, and the flower it starts with
            read_panel;
            if (p_tenths[0] !== 8'sd59 || p_tenths[1] !== 8'sd28 || p_tenths[2] !== 8'sd43 || p_tenths[3] !== 8'sd13)
                $fatal(1, "panel: start flower");
            if (!p_flags[7]) $fatal(1, "panel: should know the network is trained");
            if (p_engine !== 8'd2 || p_train_seq !== 8'd0) $fatal(1, "panel: engine %0d, board trainings %0d", p_engine, p_train_seq);
            checks = checks + 1;

            // Play on the chip's own network (the 8-bit weights are not loaded yet)
            seq0 = p_seq;
            sw = 16'd0;
            press_c(25);
            read_panel;
            if (p_seq !== seq0 + 8'd1 || !p_flags[2]) $fatal(1, "panel: Play should give one answer");
            if (p_flags[6]) $fatal(1, "panel: the chip's own network reports no cycles");
            send_request(CMD_CLASSIFY, dut.panel_x, 1'b0);
            get_response(CMD_CLASSIFY, 13);
            uart_class = observed[3 + 12];
            if (uart_class !== {6'd0, p_flags[1:0]}) $fatal(1, "panel class %0d, PC gets %0d", p_flags[1:0], uart_class);
            if (led_all !== 16'd0) $fatal(1, "panel: the LEDs are not used, got %b", led_all);
            done_with_response();
            // a run the PC asked for is not an answer to the panel: the count and the answer stay put
            seq0 = p_seq;
            read_panel;
            if (p_seq !== seq0) $fatal(1, "panel: a PC CLASSIFY must not count as a panel answer");
            checks = checks + 1;

            // after the PC loaded the 8-bit network, Play runs on the matrix engines by itself (systolic first)
            for (i = 0; i < 15; i = i + 1) load_word(i);
            read_panel;
            seq0 = p_seq;
            press_c(25);
            read_panel;
            if (p_seq !== seq0 + 8'd1) $fatal(1, "panel: matrix engine run should give one answer");
            if (p_cycles !== 16'd30 || p_engine_used !== 8'd2) $fatal(1, "panel: systolic run took %0d clocks on engine %0d", p_cycles, p_engine_used);
            send_request(8'h22, dut.panel_x, 1'b0);
            get_response(8'h22, 36);
            uart_class = observed[3 + 28];
            if (uart_class !== {6'd0, p_flags[1:0]}) $fatal(1, "panel class %0d on the engines, PC gets %0d", p_flags[1:0], uart_class);
            done_with_response();
            seq0 = p_seq;
            read_panel;
            if (p_seq !== seq0 || p_cycles !== 16'd30) $fatal(1, "panel: a PC INFER must not change the panel's answer or cycle count");
            checks = checks + 1;

            // Play classifies the flower the buttons have set now, not an old one: move petal length
            // up by 2.0 cm (BTNR twice selects it) and compare with what the PC gets for the same x
            begin : MOVE_FLOWER
                reg [31:0] x_before;
                x_before = dut.panel_x;
                press_arrow(4); press_arrow(4);
                for (i = 0; i < 20; i = i + 1) press_arrow(1);
                read_panel;
                if (p_tenths[2] !== 8'sd63) $fatal(1, "panel: petal length should be 6.3 cm, got %0d tenths", p_tenths[2]);
                if (dut.panel_x === x_before) $fatal(1, "panel: the flower sent to the network did not change");
                seq0 = p_seq;
                press_c(25);
                read_panel;
                if (p_seq !== seq0 + 8'd1) $fatal(1, "panel: Play on the moved flower should give one answer");
                send_request(8'h22, dut.panel_x, 1'b0);
                get_response(8'h22, 36);
                uart_class = observed[3 + 28];
                if (uart_class !== {6'd0, p_flags[1:0]}) $fatal(1, "panel: moved flower, panel says %0d, PC gets %0d", p_flags[1:0], uart_class);
                done_with_response();
                checks = checks + 1;
            end

            // one flip of SW0: sequential engine, 198 clocks
            flip_engine_switch;
            read_panel;
            if (p_engine !== 8'd0) $fatal(1, "panel: first flip should select the sequential engine, got %0d", p_engine);
            seq0 = p_seq;
            press_c(25);
            read_panel;
            if (p_seq !== seq0 + 8'd1) $fatal(1, "panel: Play after the flip should give exactly one answer");
            if (p_cycles !== 16'd198 || p_engine_used !== 8'd0) $fatal(1, "panel: sequential run took %0d clocks on engine %0d", p_cycles, p_engine_used);
            checks = checks + 1;

            // Train from the board: the PC is told "busy", the 8-bit network is forgotten, the state shows the seed
            sw[15] = 1;
            btn_c = 1; repeat (25000) @(negedge clk); btn_c = 0; repeat (2000) @(negedge clk);
            send_request(CMD_CLASSIFY, classify_input(0), 1'b0);
            expect_nack(CMD_CLASSIFY, 8'h01);
            read_status;
            if (!st_flags[0]) $fatal(1, "panel train: the chip should be working");
            while (st_flags[0]) read_status;
            if (!st_flags[1] || st_epoch !== 16'd100) $fatal(1, "panel train: flags %h epochs %0d", st_flags, st_epoch);
            repeat (3000) @(negedge clk);
            send_request(8'h22, 32'h01020304, 1'b0);
            expect_nack(8'h22, 8'h03);
            read_panel;
            if (!p_flags[7]) $fatal(1, "panel: trained flag after its own training");
            if (p_train_seq !== 8'd1 || p_epochs !== 16'd100 || p_seed === 16'd0) $fatal(1, "panel: board training count %0d epochs %0d seed %h", p_train_seq, p_epochs, p_seed);
            if (led_all !== 16'd0) $fatal(1, "panel: LEDs must be dark after a training started, got %b", led_all);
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

        // 5b. the 8-bit network on the matrix engines, loaded over the UART
        matrix_engine_tests();

        // 6. another random start learns a different network, also exactly as the model says
        train_and_wait(SEED_B, 1);
        check_dump(1);

        // 7. a new TRAIN forgot the loaded words
        send_request(8'h22, 32'h01020304, 1'b0);
        expect_nack(8'h22, 8'h03);

        // 8. the buttons, with the PC watching
        panel_buttons_tests();

        $display("ALL TRAINING UART TESTS PASSED: %0d exact checks", checks);
        $finish;
    end

    initial begin
        #4000000000000;
        $fatal(1, "Training UART testbench timeout");
    end
endmodule
