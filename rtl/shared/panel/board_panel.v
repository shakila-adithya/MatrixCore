`timescale 1ns/1ps

// The board's front panel: push buttons, switches, LEDs and the 7-segment display, the same
// for Mode A (fixed weights) and Mode B (the chip trains itself).
//
//   BTNL / BTNR   previous / next measurement (sepal length, sepal width, petal length, petal width)
//   BTNU / BTND   +0.1 / -0.1 cm on the selected one (hold to repeat), within the page's slider range
//   BTNC          Play: classify the flower.  Mode B with SW15 up: train instead.
//   SW[1:0]       matrix engine 0 sequential, 1 parallel, 2 or 3 systolic
//   SW[7:4]       Mode B: epochs to train, value x 25 (0 means 100)
//   SW13          Mode B: classify on the 8-bit matrix engines (when the PC has loaded them)
//   SW14          show clock cycles instead of the species
//   SW15          Mode B: BTNC trains (up) or classifies (down)
//
// The panel only raises requests (one clock pulse); whoever owns the core (see core_arbiter)
// decides when they run. The measurements are kept in tenths of a cm, like the page's sliders,
// and panel_features_rom (generated from the model file) turns them into the network's int8 inputs.
//
// Display, left half:  tag + value, e.g. "PL 4.6" = petal length 4.6 cm  (L = length, u = width)
//          right half: the species (SEtO, VErS, VIrG), "----" before the first answer, the epoch
//                      while training, the clock cycles (SW14), or the training seed in hex for 2 s.
// LEDs: [2:0] species, [3] busy, [4] error, [5] last request ok, [7:6] engine used,
//       Mode B [15:8] training progress, Mode A [11:8] the selected measurement.
//
// state_out (11 bytes, little endian) is what the PC reads with its PANEL request:
//   byte 0..3 the four measurements in tenths of a cm (int8), 4 selected measurement,
//   5 engine switch, 6 count of answers (wraps), 7 flags {trained, has_cycles, SW13, SW14, SW15,
//   has_result, decision[1:0]}, 8..9 cycles of the last answer, 10 engine that ran it
module board_panel #(
    parameter CLK_HZ = 100000000,
    parameter MODE   = 0           // 0 = Mode A, 1 = Mode B
) (
    input  wire         clk,
    input  wire         reset,

    input  wire         btn_c, btn_u, btn_d, btn_l, btn_r,
    input  wire [15:0]  sw,

    // what the panel asks for
    output wire [31:0]  x,                 // 4 x int8
    output wire [1:0]   engine,
    output reg          run_req,           // classify, one clock pulse
    output reg          train_req,         // train, one clock pulse
    output reg  [15:0]  train_seed,
    output reg  [15:0]  train_epochs,
    output wire         use_engines,       // classify on the 8-bit matrix engines

    // what happened (from whichever side asked)
    input  wire         result_valid,      // pulse: an answer is ready
    input  wire [1:0]   result_decision,
    input  wire         result_has_cycles,
    input  wire [15:0]  result_cycles,
    input  wire [1:0]   result_engine,
    input  wire         train_busy,
    input  wire         train_done,        // pulse
    input  wire [15:0]  epoch,
    input  wire [15:0]  epochs_total,
    input  wire         engines_loaded,
    input  wire         busy,
    input  wire         error,
    input  wire         success,

    output wire [87:0]  state_out,
    output wire [6:0]   seg_n,
    output wire         dp_n,
    output wire [7:0]   an_n,
    output reg  [15:0]  led
);

    // ---- character codes (same as seven_seg_driver) ----
    localparam [4:0] C_BLANK = 5'd10, C_DASH = 5'd11, C_A = 5'd12, C_B = 5'd13, C_C = 5'd14,
                     C_D = 5'd15, C_E = 5'd16, C_G = 5'd18, C_I = 5'd19,
                     C_L = 5'd20, C_O = 5'd21, C_P = 5'd22, C_R = 5'd23, C_S = 5'd24,
                     C_T = 5'd25, C_V = 5'd27, C_LOWU = 5'd29, C_F = 5'd17;

    // ---- buttons ----
    wire step_c, step_u, step_d, step_l, step_r;
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(0)) f_c (.clk(clk), .reset(reset), .raw(btn_c), .step(step_c), .level());
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(1)) f_u (.clk(clk), .reset(reset), .raw(btn_u), .step(step_u), .level());
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(1)) f_d (.clk(clk), .reset(reset), .raw(btn_d), .step(step_d), .level());
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(0)) f_l (.clk(clk), .reset(reset), .raw(btn_l), .step(step_l), .level());
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(0)) f_r (.clk(clk), .reset(reset), .raw(btn_r), .step(step_r), .level());

    // ---- the flower, in tenths of a cm ----
    wire [35:0] range_min, range_max, defaults;
    wire signed [7:0] q;
    reg  [35:0] tens;                 // 4 x signed 9 bit
    reg  [1:0]  sel;
    reg  [1:0]  rr;                   // which measurement is being converted this clock
    reg  [31:0] x_reg;

    wire signed [8:0] t_rr  = tens[9*rr  +: 9];
    wire signed [8:0] t_sel = tens[9*sel +: 9];
    wire signed [8:0] lo    = range_min[9*sel +: 9];
    wire signed [8:0] hi    = range_max[9*sel +: 9];

    panel_features_rom rom (.feature(rr), .tenths(t_rr), .q(q),
                            .range_min(range_min), .range_max(range_max), .defaults(defaults));

    always @(posedge clk) begin
        if (reset) begin
            tens  <= defaults;
            sel   <= 2'd0;
            rr    <= 2'd0;
            x_reg <= 32'd0;
        end else begin
            rr <= rr + 1'b1;
            x_reg[8*rr +: 8] <= q;
            if (step_r) sel <= sel + 1'b1;
            if (step_l) sel <= sel - 1'b1;
            if (step_u && t_sel < hi) tens[9*sel +: 9] <= t_sel + 9'sd1;
            if (step_d && t_sel > lo) tens[9*sel +: 9] <= t_sel - 9'sd1;
        end
    end

    assign x      = x_reg;
    assign engine = (sw[1:0] == 2'd3) ? 2'd2 : sw[1:0];
    assign use_engines = (MODE == 1) ? (sw[13] && engines_loaded) : 1'b0;

    // ---- requests ----
    reg [15:0] free_run;
    reg [31:0] seed_show;             // clocks left to show the seed
    wire [15:0] epochs_pick = (sw[7:4] == 4'd0) ? 16'd100 : {8'd0, sw[7:4]} * 16'd25;

    always @(posedge clk) begin
        if (reset) begin
            free_run <= 16'd1;
            run_req <= 1'b0;  train_req <= 1'b0;
            train_seed <= 16'hACE1;  train_epochs <= 16'd100;
            seed_show <= 32'd0;
        end else begin
            free_run <= free_run + 1'b1;
            run_req <= 1'b0;
            train_req <= 1'b0;
            if (seed_show != 0) seed_show <= seed_show - 1'b1;
            if (step_c) begin
                if (MODE == 1 && sw[15]) begin
                    train_req    <= 1'b1;
                    train_seed   <= (free_run == 16'd0) ? 16'hACE1 : free_run;
                    train_epochs <= epochs_pick;
                    seed_show    <= 2 * CLK_HZ;
                end else begin
                    run_req <= 1'b1;
                end
            end
        end
    end

    // ---- the last answer ----
    reg        have_result, has_cycles, trained;
    reg [1:0]  decision, used_engine;
    reg [15:0] cycles;
    reg [7:0]  run_seq;
    reg        train_busy_d;

    always @(posedge clk) begin
        if (reset) begin
            have_result <= 1'b0;  has_cycles <= 1'b0;  trained <= 1'b0;
            decision <= 2'd0;  used_engine <= 2'd0;  cycles <= 16'd0;  run_seq <= 8'd0;
            train_busy_d <= 1'b0;
        end else begin
            train_busy_d <= train_busy;
            if (train_busy && !train_busy_d) begin   // a new training forgets the old answer
                have_result <= 1'b0;  has_cycles <= 1'b0;  trained <= 1'b0;
            end
            if (train_done) trained <= 1'b1;
            if (result_valid) begin
                have_result <= 1'b1;
                decision    <= result_decision;
                has_cycles  <= result_has_cycles;
                cycles      <= result_cycles;
                used_engine <= result_engine;
                run_seq     <= run_seq + 1'b1;
            end
        end
    end

    assign state_out = {6'd0, used_engine, cycles,
                        trained, has_cycles, sw[13], sw[14], sw[15], have_result, decision,
                        run_seq, 6'd0, engine, 6'd0, sel,
                        tens[27 +: 8], tens[18 +: 8], tens[9 +: 8], tens[0 +: 8]};

    // ---- display ----
    // left half: tag and value
    wire        negative = t_sel[8];
    wire [8:0]  magnitude = negative ? -t_sel : t_sel;
    wire [3:0]  whole = magnitude / 10;
    wire [3:0]  frac  = magnitude % 10;
    reg  [4:0]  tag1, tag2;
    always @* begin
        tag1 = (sel[1]) ? C_P : C_S;
        tag2 = (sel[0]) ? C_LOWU : C_L;
    end
    wire [4:0] whole_char = negative ? C_DASH : {1'b0, whole};

    // right half
    function [4:0] hex_char;
        input [3:0] n;
        hex_char = (n < 10) ? {1'b0, n} : (C_A + (n - 4'd10));
    endfunction

    reg [15:0] shown_number;
    reg [4:0]  r3, r2, r1, r0;
    wire [3:0] n3 = (shown_number / 1000) % 10;
    wire [3:0] n2 = (shown_number / 100) % 10;
    wire [3:0] n1 = (shown_number / 10) % 10;
    wire [3:0] n0 = shown_number % 10;

    always @* begin
        shown_number = (MODE == 1 && train_busy) ? epoch : cycles;
        if (shown_number > 16'd9999) shown_number = 16'd9999;
        r3 = C_DASH; r2 = C_DASH; r1 = C_DASH; r0 = C_DASH;
        if (seed_show != 0) begin
            r3 = hex_char(train_seed[15:12]); r2 = hex_char(train_seed[11:8]);
            r1 = hex_char(train_seed[7:4]);   r0 = hex_char(train_seed[3:0]);
        end else if (MODE == 1 && train_busy) begin
            r3 = (shown_number >= 1000) ? {1'b0, n3} : C_BLANK;
            r2 = (shown_number >= 100)  ? {1'b0, n2} : C_BLANK;
            r1 = (shown_number >= 10)   ? {1'b0, n1} : C_BLANK;
            r0 = {1'b0, n0};
        end else if (sw[14]) begin
            if (has_cycles) begin
                r3 = (shown_number >= 1000) ? {1'b0, n3} : C_BLANK;
                r2 = (shown_number >= 100)  ? {1'b0, n2} : C_BLANK;
                r1 = (shown_number >= 10)   ? {1'b0, n1} : C_BLANK;
                r0 = {1'b0, n0};
            end
        end else if (have_result) begin
            case (decision)
                2'd0:    begin r3 = C_S; r2 = C_E; r1 = C_T; r0 = C_O; end   // setosa
                2'd1:    begin r3 = C_V; r2 = C_E; r1 = C_R; r0 = C_S; end   // versicolor
                default: begin r3 = C_V; r2 = C_I; r1 = C_R; r0 = C_G; end   // virginica
            endcase
        end
    end

    wire [39:0] chars = {tag1, tag2, whole_char, {1'b0, frac}, r3, r2, r1, r0};

    seven_seg_driver #(.CLK_HZ(CLK_HZ)) display (
        .clk(clk), .reset(reset), .chars(chars), .dots(8'b0010_0000),
        .seg_n(seg_n), .dp_n(dp_n), .an_n(an_n)
    );

    // ---- LEDs ----
    wire [3:0] bar_full = (epochs_total == 0) ? 4'd0 :
                          (trained && !train_busy) ? 4'd8 :
                          ((epoch * 8) / epochs_total);
    integer k;
    always @* begin
        led = 16'd0;
        led[2:0]  = have_result ? (3'b001 << decision) : 3'b000;
        led[3]    = busy;
        led[4]    = error;
        led[5]    = success;
        led[7:6]  = has_cycles ? used_engine : 2'd0;
        if (MODE == 1) begin
            for (k = 0; k < 8; k = k + 1) led[8 + k] = (k < bar_full);
        end else begin
            led[11:8] = 4'b0001 << sel;
        end
    end

endmodule
