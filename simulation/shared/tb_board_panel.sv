`timescale 1ns/1ps

// Tests the board's front panel: button filters (debounce, auto-repeat), the measurement
// editing, the int8 conversion ROM against an independent formula, the requests the buttons
// raise, the LEDs and the 7-segment display.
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
    reg  [1:0]  result_decision = 0;
    reg         result_has_cycles = 0;
    reg  [15:0] result_cycles = 0;
    reg  [1:0]  result_engine = 0;
    reg         train_busy = 0, train_done = 0, engines_loaded = 0;
    reg  [15:0] epoch = 0, epochs_total = 0;
    wire [87:0] state_out;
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
        .result_has_cycles(result_has_cycles), .result_cycles(result_cycles), .result_engine(result_engine),
        .train_busy(train_busy), .train_done(train_done), .epoch(epoch), .epochs_total(epochs_total),
        .engines_loaded(engines_loaded), .busy(1'b0), .error(1'b0), .success(1'b0),
        .state_out(state_out), .seg_n(seg_n), .dp_n(dp_n), .an_n(an_n), .led(led)
    );

    // ---- Mode A panel: only the LEDs differ ----
    wire [15:0] led_a;
    wire [31:0] x_a;
    board_panel #(.CLK_HZ(CLK_HZ), .MODE(0)) dut_a (
        .clk(clk), .reset(reset),
        .btn_c(1'b0), .btn_u(1'b0), .btn_d(1'b0), .btn_l(btn_l), .btn_r(btn_r), .sw(16'd0),
        .x(x_a), .engine(), .run_req(), .train_req(), .train_seed(), .train_epochs(), .use_engines(),
        .result_valid(1'b0), .result_decision(2'd0), .result_has_cycles(1'b0), .result_cycles(16'd0),
        .result_engine(2'd0), .train_busy(1'b0), .train_done(1'b0), .epoch(16'd0), .epochs_total(16'd0),
        .engines_loaded(1'b0), .busy(1'b0), .error(1'b0), .success(1'b0),
        .state_out(), .seg_n(), .dp_n(), .an_n(), .led(led_a)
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
        check(shown[3] == 7'h40 && shown[0] == 7'h40, "no answer yet: dashes");
        check(led[2:0] == 3'b000 && led_a[8] == 1'b1, "no species LED, feature LED 0 (Mode A)");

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
        check(led_a[9] == 1'b1 && led_a[8] == 1'b0, "Mode A LED follows the selection");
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

        // 6. BTNC raises exactly one request, Play or Train depending on SW15
        sw = 16'd0;
        press_c(50);
        check(runs == 1 && trains == 0, "BTNC plays");
        sw[15] = 1; sw[7:4] = 4'd3;
        press_c(50);
        check(runs == 1 && trains == 1, "BTNC with SW15 trains");
        check(train_epochs == 16'd75, "SW[7:4] = 3 -> 75 epochs");
        check(train_seed != 16'd0, "a seed was drawn");
        check(shown[3] != 7'h40, "the seed is shown on the display");
        sw[7:4] = 4'd0;
        press_c(50);
        check(train_epochs == 16'd100, "SW[7:4] = 0 -> 100 epochs");
        sw[15] = 0;
        btn_c = 1; wait_clocks(2000000); btn_c = 0; wait_clocks(30000);
        check(runs == 2, "holding BTNC does not repeat");

        // 7. engine switches
        sw[1:0] = 2'd0; wait_clocks(5); check(engine == 2'd0, "engine 0");
        sw[1:0] = 2'd1; wait_clocks(5); check(engine == 2'd1, "engine 1");
        sw[1:0] = 2'd3; wait_clocks(5); check(engine == 2'd2, "switch 3 is systolic");
        sw[13] = 1; wait_clocks(5);
        check(!use_engines, "SW13 needs the engines loaded");
        engines_loaded = 1; wait_clocks(5);
        check(use_engines, "SW13 + loaded: use the matrix engines");
        sw[13] = 0; engines_loaded = 0;

        // 8. an answer: species LED, word on the display, cycles with SW14
        wait_clocks(2000000);   // let the seed display time out (2 s)
        result_decision = 2'd1; result_has_cycles = 1; result_cycles = 16'd30; result_engine = 2'd2;
        @(negedge clk); result_valid = 1; @(negedge clk); result_valid = 0; wait_clocks(2200);
        check(led[2:0] == 3'b010 && led[7:6] == 2'd2, "LED: versicolor, engine 2");
        check(shown[3] == 7'h3E && shown[2] == 7'h79 && shown[1] == 7'h50 && shown[0] == 7'h6D, "display shows 'VErS'");
        check(state_out[63:56] == 8'h45, "state flags: has_cycles, has_result, versicolor");
        check(state_out[87:80] == 8'd2 && state_out[79:64] == 16'd30, "state: cycles and engine");
        check(state_out[55:48] == 8'd1, "answer counter");
        sw[14] = 1; wait_clocks(2200);
        check(shown[3] == 7'h00 && shown[2] == 7'h00 && shown[1] == 7'h00 && shown[0] == 7'h06, "SW14: display shows the species number ' 1'");
        sw[14] = 0;
        result_decision = 2'd2; result_has_cycles = 0;
        @(negedge clk); result_valid = 1; @(negedge clk); result_valid = 0; wait_clocks(2200);
        check(led[2:0] == 3'b100 && led[7:6] == 2'd0, "LED: virginica, no engine without cycles");
        check(shown[3] == 7'h3E && shown[2] == 7'h30 && shown[1] == 7'h50 && shown[0] == 7'h3D, "display shows 'VIrG'");
        sw[14] = 1; wait_clocks(2200);
        check(shown[0] == 7'h5B && shown[3] == 7'h00, "SW14: virginica is number 2");
        result_decision = 2'd0;
        @(negedge clk); result_valid = 1; @(negedge clk); result_valid = 0; wait_clocks(2200);
        check(shown[0] == 7'h3F && shown[3] == 7'h00, "SW14: setosa is number 0");
        result_decision = 2'd2;
        @(negedge clk); result_valid = 1; @(negedge clk); result_valid = 0; wait_clocks(40);
        sw[14] = 0;

        // 9. training progress on the LEDs and the epoch on the display
        epochs_total = 16'd100; epoch = 16'd0; train_busy = 1; wait_clocks(2200);
        check(led[15:8] == 8'h00 && shown[0] == 7'h3F, "training starts: no LED, epoch 0");
        epoch = 16'd50; wait_clocks(2200);
        check(led[15:8] == 8'h0F && shown[1] == 7'h6D && shown[0] == 7'h3F, "half way: four LEDs, display ' 50'");
        epoch = 16'd100; wait_clocks(2200);
        check(led[15:8] == 8'hFF && shown[2] == 7'h06, "done: all LEDs, display '100'");
        train_busy = 0; @(negedge clk); train_done = 1; @(negedge clk); train_done = 0; wait_clocks(2200);
        check(led[15:8] == 8'hFF && state_out[63] == 1'b1, "trained flag set, bar stays full");
        check(led[2:0] == 3'b000, "starting a training forgot the old answer");

        $display("ALL BOARD PANEL TESTS PASSED: %0d exact checks", checks);
        $finish;
    end

    initial begin
        #60_000_000_000;
        $fatal(1, "timeout");
    end
endmodule
