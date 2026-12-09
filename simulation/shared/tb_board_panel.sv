`timescale 1ns/1ps

// Tests the board's front panel: button filters (debounce, auto-repeat), the measurement
// editing, the int8 conversion ROM against an independent formula, the requests the buttons
// raise, the engine switch that cycles, the species LEDs and the 7-segment display.
//
// Scaled-down clock: 1 MHz, so 20 ms debounce = 20 000 clocks, 400 ms repeat delay = 400 000 clocks.
module tb_board_panel;
    localparam CLK_HZ = 1000000;

    reg clk = 1'b0;
    always #500 clk = ~clk;
    reg reset = 1'b1;

    reg btn_c = 0, btn_u = 0, btn_d = 0, btn_l = 0, btn_r = 0;
    reg [15:0] sw = 16'd0;

    // ---- Mode B panel (the full one) ----
    wire [31:0] x;
    wire [1:0]  engine;
    wire        run_req, train_req, use_engines;
    wire [15:0] train_seed, train_epochs;
    reg         result_valid = 0;
    reg         result_from_panel = 1;
    reg  [1:0]  result_decision = 0;
    reg         result_has_cycles = 0;
    reg  [15:0] result_cycles = 0;
    reg  [1:0]  result_engine = 0;
    reg         train_busy = 0, train_done = 0, engines_loaded = 0;
    wire [127:0] state_out;
    wire [6:0]  seg_n;
    wire        dp_n;
    wire [7:0]  an_n;
    wire [15:0] led;

    board_panel #(.CLK_HZ(CLK_HZ), .MODE(1)) dut (
        .clk(clk), .reset(reset),
        .btn_c(btn_c), .btn_u(btn_u), .btn_d(btn_d), .btn_l(btn_l), .btn_r(btn_r), .sw(sw),
        .x(x), .engine(engine), .run_req(run_req), .train_req(train_req),
        .train_seed(train_seed), .train_epochs(train_epochs), .use_engines(use_engines),
        .result_valid(result_valid), .result_decision(result_decision),
        .result_from_panel(result_from_panel),
        .result_has_cycles(result_has_cycles), .result_cycles(result_cycles), .result_engine(result_engine),
        .train_busy(train_busy), .train_done(train_done), .engines_loaded(engines_loaded),
        .state_out(state_out), .seg_n(seg_n), .dp_n(dp_n), .an_n(an_n), .led(led)
    );

    integer checks = 0;
    task automatic check(input bit ok, input string what);
        begin
            if (!ok) $fatal(1, "FAIL: %s", what);
            checks = checks + 1;
        end
    endtask

    // ---- request counters ----
    integer runs = 0, trains = 0;
    always @(posedge clk) begin
        if (run_req) runs <= runs + 1;
        if (train_req) trains <= trains + 1;
    end

    // ---- display capture: the segments last seen on every digit ----
    reg [6:0] shown [0:7];
    reg       shown_dp [0:7];
    integer   d;
    always @(posedge clk) begin
        for (d = 0; d < 8; d = d + 1)
            if (an_n == ~(8'b1 << d)) begin
                shown[d] <= ~seg_n;
                shown_dp[d] <= ~dp_n;
            end
    end

    task automatic wait_clocks(input integer n);
        begin repeat (n) @(negedge clk); end
    endtask

    // a clean press of `ms` milliseconds
    task automatic press_c(input integer ms);  begin btn_c = 1; wait_clocks(ms * 1000); btn_c = 0; wait_clocks(30000); end endtask
    task automatic press_u(input integer ms);  begin btn_u = 1; wait_clocks(ms * 1000); btn_u = 0; wait_clocks(30000); end endtask
    task automatic press_d(input integer ms);  begin btn_d = 1; wait_clocks(ms * 1000); btn_d = 0; wait_clocks(30000); end endtask
    task automatic press_l(input integer ms);  begin btn_l = 1; wait_clocks(ms * 1000); btn_l = 0; wait_clocks(30000); end endtask
    task automatic press_r(input integer ms);  begin btn_r = 1; wait_clocks(ms * 1000); btn_r = 0; wait_clocks(30000); end endtask

    // ---- independent formula for the int8 input ----
    real mean [0:3];
    real stdv [0:3];
    function automatic integer expected_q(input integer feature, input integer tenths);
        real z, q;
        begin
            z = ((tenths / 10.0) - mean[feature]) / stdv[feature];
            q = $floor(z * 32.0 + 0.5);
            if (q > 127.0) q = 127.0;
            if (q < -128.0) q = -128.0;
            expected_q = $rtoi(q);
        end
    endfunction

    // the ROM on its own, exhaustively
    reg  [1:0]        rom_feature = 0;
    reg  signed [8:0] rom_tenths = 0;
    wire signed [7:0] rom_q;
    wire [35:0]       rom_min, rom_max, rom_def;
    panel_features_rom rom (.feature(rom_feature), .tenths(rom_tenths), .q(rom_q),
                            .range_min(rom_min), .range_max(rom_max), .defaults(rom_def));

    function automatic [7:0] x_byte(input integer i);
        x_byte = x[8*i +: 8];
    endfunction
    function automatic integer tenths_of(input integer i);   // from the state bytes, signed
        reg signed [7:0] b;
        begin b = state_out[8*i +: 8]; tenths_of = b; end
    endfunction

    integer f, t, lo, hi;
    reg signed [8:0] s9;
    integer prev_value;

    initial begin
        mean[0] = 5.864166666666667; stdv[0] = 0.8501760438612439;
        mean[1] = 3.0508333333333337; stdv[1] = 0.4436582456000214;
        mean[2] = 3.7616666666666663; stdv[2] = 1.7862989360375516;
        mean[3] = 1.1991666666666667; stdv[3] = 0.7583420329171322;

        // 1. the ROM against the formula, for every value the buttons can reach
        for (f = 0; f < 4; f = f + 1) begin
            s9 = rom_min[9*f +: 9]; lo = s9;
            s9 = rom_max[9*f +: 9]; hi = s9;
            for (t = lo; t <= hi; t = t + 1) begin
                rom_feature = f; rom_tenths = t;
                #1;
                if (rom_q !== expected_q(f, t))
                    $fatal(1, "ROM feature %0d at %0d tenths: got %0d expected %0d", f, t, rom_q, expected_q(f, t));
            end
            checks = checks + 1;
        end

        repeat (5) @(negedge clk);
        reset = 1'b0;
        wait_clocks(2500);      // a few full display scans

        // 2. the starting flower is a typical versicolor: 5.9 2.8 4.3 1.3
        check(tenths_of(0) == 59 && tenths_of(1) == 28 && tenths_of(2) == 43 && tenths_of(3) == 13, "start flower in tenths");
        check($signed(x_byte(0)) == expected_q(0, 59) && $signed(x_byte(1)) == expected_q(1, 28) &&
              $signed(x_byte(2)) == expected_q(2, 43) && $signed(x_byte(3)) == expected_q(3, 13), "start flower as int8");
        check(shown[7] == 7'h6D && shown[6] == 7'h38 && shown[5] == 7'h6D && shown[4] == 7'h6F && shown_dp[5], "display shows 'SL 5.9'");
        check(shown[0] == 7'h40, "no answer yet: a dash");
        check(led == 16'd0, "no LED before the first answer");
        check(state_out[47:40] == 8'd2 && engine == 2'd2, "starts on the systolic engine");
        result_from_panel = 0; result_decision = 2; result_valid = 1;
        wait_clocks(1); result_valid = 0; result_from_panel = 1;
        wait_clocks(2500);
        check(state_out[55:48] == 0 && !state_out[58], "UART result does not change the panel result or count");
        check(shown[0] == 7'h5B, "UART result still updates the 7-segment display");

        // 3. a bouncing press counts once, a short glitch not at all
        btn_u = 1; wait_clocks(300); btn_u = 0; wait_clocks(300); btn_u = 1; wait_clocks(200); btn_u = 0; wait_clocks(500);
        btn_u = 1; wait_clocks(100); btn_u = 0; wait_clocks(30000);
        check(tenths_of(0) == 59, "glitches shorter than the debounce time are ignored");
        btn_u = 1; wait_clocks(300); btn_u = 0; wait_clocks(300); btn_u = 1; wait_clocks(40000);
        btn_u = 0; wait_clocks(40000);
        check(tenths_of(0) == 60, "a bouncing press counts once (+0.1)");
        check($signed(x_byte(0)) == expected_q(0, 60), "x follows the new value");
        check(shown[5] == 7'h7D && shown[4] == 7'h3F, "display shows 'SL 6.0'");
        press_d(50);
        check(tenths_of(0) == 59, "BTND subtracts 0.1");

        // 4. BTNR / BTNL choose the measurement and wrap around
        press_r(50);
        check(state_out[39:32] == 8'd1 && shown[6] == 7'h1C, "BTNR: sepal width, tag 'Su'");
        press_r(50); press_r(50);
        check(state_out[39:32] == 8'd3, "third BTNR: petal width");
        press_r(50);
        check(state_out[39:32] == 8'd0, "BTNR wraps to the first");
        press_l(50);
        check(state_out[39:32] == 8'd3, "BTNL wraps back");

        // 5. holding a button repeats, and the value stops at the end of the slider range
        prev_value = tenths_of(3);
        btn_d = 1; wait_clocks(450000);        // 400 ms delay: still only the first step, plus one repeat
        check(tenths_of(3) == prev_value - 2, "hold: first step, then one repeat after 400 ms");
        wait_clocks(2500000);
        btn_d = 0; wait_clocks(40000);
        check(tenths_of(3) == -2, "holding BTND stops at the lower end (-0.2 cm)");
        check(shown[6] == 7'h1C && shown[5] == 7'h40 && shown[4] == 7'h5B && shown_dp[5], "display shows 'Pu -.2'");
        btn_u = 1; wait_clocks(6000000);
        btn_u = 0; wait_clocks(40000);
        check(tenths_of(3) == 28, "holding BTNU stops at the upper end (2.8 cm)");

        // 6. BTNC: Play is ignored until the chip has trained, SW15 makes it train
        sw = 16'd0;
        press_c(50);
        check(runs == 0 && trains == 0, "Play does nothing before the first training");
        sw[15] = 1;
        press_c(50);
        check(runs == 0 && trains == 1, "BTNC with SW15 trains");
        check(train_epochs == 16'd100, "a training from the board uses 100 epochs");
        check(train_seed != 16'd0, "a seed was drawn");
        check(state_out[103:88] == train_seed && state_out[119:104] == 16'd100 && state_out[127:120] == 8'd1,
              "state: seed, epochs and the training count");
        press_c(50);
        check(trains == 2 && state_out[127:120] == 8'd2, "each training counts");
        train_busy = 1; wait_clocks(10); train_busy = 0;
        @(negedge clk); train_done = 1; @(negedge clk); train_done = 0; wait_clocks(40);
        sw[15] = 0;
        press_c(50);
        check(runs == 1 && trains == 2, "after training, BTNC plays");
        btn_c = 1; wait_clocks(2000000); btn_c = 0; wait_clocks(30000);
        check(runs == 2, "holding BTNC does not repeat");

        // 7. the engine switch: every flip is the next engine, a glitch is nothing
        wait_clocks(60000);                       // the power-up settling time is over
        sw[0] = 1; wait_clocks(100); sw[0] = 0; wait_clocks(30000);
        check(engine == 2'd2, "a glitch on SW0 changes nothing");
        sw[0] = 1; wait_clocks(40000);
        check(engine == 2'd0 && state_out[47:40] == 8'd0, "first flip: sequential");
        wait_clocks(2200);
        check(shown[7] == 7'h73 && shown[6] == 7'h1C, "the left half still shows the measurement");
        check(shown[3] == 7'h6D && shown[2] == 7'h79 && shown[1] == 7'h67, "the display names the engine: SEq");
        sw[0] = 0; wait_clocks(40000);
        check(engine == 2'd1, "second flip (down): parallel");
        wait_clocks(2200);
        check(shown[3] == 7'h73 && shown[2] == 7'h77 && shown[1] == 7'h50, "the display names the engine: PAr");
        sw[0] = 1; wait_clocks(40000);
        check(engine == 2'd2, "third flip: systolic");
        wait_clocks(2200);
        check(shown[3] == 7'h6D && shown[2] == 7'h6E && shown[1] == 7'h6D, "the display names the engine: SYS");
        sw[0] = 0; wait_clocks(40000);
        check(engine == 2'd0, "fourth flip: back to sequential");
        sw[0] = 1; wait_clocks(40000);
        sw[0] = 0; wait_clocks(40000);
        check(engine == 2'd2, "two more flips: systolic");
        wait_clocks(1600000);                     // the engine name times out (1.5 s)

        // 8. an answer: the species number on the display
        prev_value = state_out[55:48];
        result_decision = 2'd1; result_has_cycles = 1; result_cycles = 16'd30; result_engine = 2'd2;
        @(negedge clk); result_valid = 1; @(negedge clk); result_valid = 0; wait_clocks(2200);
        check(led == 16'd0, "the LEDs are not used");
        check(shown[3] == 7'h00 && shown[0] == 7'h06, "display shows species 1");
        check(state_out[63:56] == 8'hC5, "state flags: trained, has_cycles, has_result, versicolor");
        check(state_out[87:80] == 8'd2 && state_out[79:64] == 16'd30, "state: cycles and engine");
        check(state_out[55:48] == prev_value[7:0] + 8'd1, "answer counter counts the answer");
        result_decision = 2'd2; result_has_cycles = 0;
        @(negedge clk); result_valid = 1; @(negedge clk); result_valid = 0; wait_clocks(2200);
        check(shown[0] == 7'h5B, "display shows species 2");
        result_decision = 2'd0;
        @(negedge clk); result_valid = 1; @(negedge clk); result_valid = 0; wait_clocks(2200);
        check(shown[0] == 7'h3F, "display shows species 0");

        // 9. a new training forgets the answer and Play waits for it to finish
        train_busy = 1; wait_clocks(2200);
        check(led == 16'd0 && shown[0] == 7'h40, "starting a training clears the answer");
        sw[15] = 0;
        press_c(50);
        check(runs == 2, "Play is ignored while untrained again");
        train_busy = 0; @(negedge clk); train_done = 1; @(negedge clk); train_done = 0; wait_clocks(40);
        check(state_out[63] == 1'b1, "trained flag set again");
        press_c(50);
        check(runs == 3, "Play works again");

        // 10. the matrix engines are used as soon as the PC has loaded them
        check(!use_engines, "no matrix engines before the PC loaded them");
        engines_loaded = 1; wait_clocks(5);
        check(use_engines, "matrix engines once loaded");

        $display("ALL BOARD PANEL TESTS PASSED: %0d exact checks", checks);
        $finish;
    end

    initial begin
        #60_000_000_000;
        $fatal(1, "timeout");
    end
endmodule
