`timescale 1ns/1ps

// The board's front panel, the same for Mode A (fixed weights) and Mode B (the chip trains itself).
//
//   BTNL / BTNR   previous / next measurement (sepal length, sepal width, petal length, petal width)
//   BTNU / BTND   +0.1 / -0.1 cm on the selected one (hold to repeat), within the page's slider range
//   BTNC          Play: classify the flower.  Mode B with SW15 up: train instead.
//   SW0           engine: every flip moves to the next matrix engine (sequential, parallel, systolic, ...)
//   SW15          Mode B: BTNC trains (up) or classifies (down)
//
// The 7-segment display shows, on the left, the measurement being edited with its value ("PL 4.6" =
// petal length 4.6 cm; L = length, u = width) and, on the right, the species number: 0 setosa,
// 1 versicolor, 2 virginica, or "-" before the first answer. The LEDs are not used. For 1.5 s after an engine flip the right half names the engine instead:
// SEq (sequential), PAr (parallel), SYS (systolic).
//
// The panel only raises requests (one clock pulse); whoever owns the core (core_arbiter,
// trainer_arbiter) decides when they run. Mode B Play is ignored until the chip has been trained,
// and uses the 8-bit matrix engines as soon as the PC has loaded them (else the chip's own network).
// The measurements are kept in tenths of a cm, like the page's sliders, and panel_features_rom
// (generated from the model file) turns them into the network's int8 inputs. A training started here
// uses a seed taken from a free-running counter at the press, and 100 epochs.
//
// state_out (16 bytes, little endian) is what the PC reads with its PANEL request:
//   byte 0..3 the four measurements in tenths of a cm (int8), 4 selected measurement,
//   5 engine, 6 count of answers (wraps), 7 flags {trained, has_cycles, 0, 0, SW15, has_result,
//   decision[1:0]}, 8..9 cycles of the last answer, 10 engine that ran it,
//   11..12 seed of the last training started here, 13..14 its epochs, 15 count of trainings started here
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
    output wire [15:0]  train_epochs,
    output wire         use_engines,       // classify on the 8-bit matrix engines

    // what happened (from whichever side asked)
    input  wire         result_valid,      // pulse: an answer is ready
    input  wire [1:0]   result_decision,
    input  wire         result_from_panel, // only a local Play updates the UART panel snapshot
    input  wire         result_has_cycles,
    input  wire [15:0]  result_cycles,
    input  wire [1:0]   result_engine,
    input  wire         train_busy,
    input  wire         train_done,        // pulse
    input  wire         engines_loaded,

    output wire [127:0] state_out,
    output wire [6:0]   seg_n,
    output wire         dp_n,
    output wire [7:0]   an_n,
    output wire [15:0]  led
);

    // ---- character codes (same as seven_seg_driver) ----
    localparam [4:0] C_BLANK = 5'd10, C_DASH = 5'd11, C_A = 5'd12, C_E = 5'd16, C_G = 5'd18,
                     C_I = 5'd19, C_L = 5'd20, C_O = 5'd21, C_P = 5'd22, C_R = 5'd23, C_S = 5'd24,
                     C_T = 5'd25, C_V = 5'd27, C_LOWU = 5'd29, C_Q = 5'd30, C_Y = 5'd31;

    // ---- buttons ----
    wire step_c, step_u, step_d, step_l, step_r;
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(0)) f_c (.clk(clk), .reset(reset), .raw(btn_c), .step(step_c), .level());
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(1)) f_u (.clk(clk), .reset(reset), .raw(btn_u), .step(step_u), .level());
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(1)) f_d (.clk(clk), .reset(reset), .raw(btn_d), .step(step_d), .level());
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(0)) f_l (.clk(clk), .reset(reset), .raw(btn_l), .step(step_l), .level());
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(0)) f_r (.clk(clk), .reset(reset), .raw(btn_r), .step(step_r), .level());

    // ---- the engine switch: every flip (up or down) moves to the next engine ----
    wire engine_switch;
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(0)) f_engine (.clk(clk), .reset(reset), .raw(sw[0]), .step(), .level(engine_switch));
    reg        engine_switch_d;
    reg  [1:0] engine_sel;            // 0 sequential, 1 parallel, 2 systolic
    reg [31:0] engine_show;           // clocks left to name the engine on the display
    reg [31:0] boot_hold;             // the first flip after power-up is the switch's position, not a flip
    wire       flipped = (engine_switch != engine_switch_d) && boot_hold == 0;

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
    assign engine = engine_sel;
    assign use_engines = (MODE == 1) && engines_loaded;
    assign train_epochs = 16'd100;

    always @(posedge clk) begin
        if (reset) begin
            engine_switch_d <= 1'b0;
            engine_sel      <= 2'd2;
            engine_show     <= 32'd0;
            boot_hold       <= CLK_HZ / 20;
        end else begin
            engine_switch_d <= engine_switch;
            if (boot_hold != 0) boot_hold <= boot_hold - 1'b1;
            if (engine_show != 0) engine_show <= engine_show - 1'b1;
            if (flipped) begin
                engine_sel  <= (engine_sel == 2'd2) ? 2'd0 : engine_sel + 1'b1;
                engine_show <= (3 * CLK_HZ) / 2;
            end
        end
    end

    // ---- requests ----
    reg [15:0] free_run;
    reg [7:0]  train_seq;
    reg [15:0] last_seed;
    reg        trained;

    always @(posedge clk) begin
        if (reset) begin
            free_run <= 16'd1;
            run_req <= 1'b0;  train_req <= 1'b0;
            train_seed <= 16'hACE1;  train_seq <= 8'd0;  last_seed <= 16'hACE1;
        end else begin
            free_run <= free_run + 1'b1;
            run_req <= 1'b0;
            train_req <= 1'b0;
            if (step_c) begin
                if (MODE == 1 && sw[15]) begin
                    train_req  <= 1'b1;
                    train_seed <= (free_run == 16'd0) ? 16'hACE1 : free_run;
                    last_seed  <= (free_run == 16'd0) ? 16'hACE1 : free_run;
                    train_seq  <= train_seq + 1'b1;
                end else if (MODE == 0 || trained) begin
                    run_req <= 1'b1;       // Mode B: nothing to classify with until the chip has trained
                end
            end
        end
    end

    // ---- the last answer ----
    reg        have_result, has_cycles;
    reg [1:0]  decision, used_engine;
    reg        display_has_result;
    reg [1:0]  display_decision;
    reg [15:0] cycles;
    reg [7:0]  run_seq;
    reg        train_busy_d;

    always @(posedge clk) begin
        if (reset) begin
            have_result <= 1'b0;  has_cycles <= 1'b0;  trained <= 1'b0;
            display_has_result <= 1'b0; display_decision <= 2'd0;
            decision <= 2'd0;  used_engine <= 2'd0;  cycles <= 16'd0;  run_seq <= 8'd0;
            train_busy_d <= 1'b0;
        end else begin
            train_busy_d <= train_busy;
            if (train_busy && !train_busy_d) begin   // a new training forgets the old answer
                have_result <= 1'b0;  has_cycles <= 1'b0;  trained <= 1'b0;
                display_has_result <= 1'b0;
            end
            if (train_done) trained <= 1'b1;
            if (result_valid) begin
                display_has_result <= 1'b1;
                display_decision <= result_decision;
            end
            if (result_valid && result_from_panel) begin
                have_result <= 1'b1;
                decision    <= result_decision;
                has_cycles  <= result_has_cycles;
                cycles      <= result_cycles;
                used_engine <= result_engine;
                run_seq     <= run_seq + 1'b1;
            end
        end
    end

    assign state_out = {train_seq, 16'd100, last_seed,
                        6'd0, used_engine, cycles,
                        trained, has_cycles, 2'b00, sw[15], have_result, decision,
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

    // right half: the engine for a moment after a flip, else the species
    reg [4:0] r3, r2, r1, r0;
    always @* begin
        r3 = C_DASH; r2 = C_DASH; r1 = C_DASH; r0 = C_DASH;
        if (engine_show != 0) begin
            r0 = C_BLANK;
            case (engine_sel)
                2'd0:    begin r3 = C_S; r2 = C_E; r1 = C_Q; end   // SEq
                2'd1:    begin r3 = C_P; r2 = C_A; r1 = C_R; end   // PAr
                default: begin r3 = C_S; r2 = C_Y; r1 = C_S; end   // SYS
            endcase
        end else begin
            r3 = C_BLANK; r2 = C_BLANK; r1 = C_BLANK;
            r0 = display_has_result ? {3'b000, 2'b00, display_decision} : C_DASH;
        end
    end

    wire [39:0] chars = {tag1, tag2, whole_char, {1'b0, frac}, r3, r2, r1, r0};

    seven_seg_driver #(.CLK_HZ(CLK_HZ)) display (
        .clk(clk), .reset(reset), .chars(chars), .dots(8'b0010_0000),
        .seg_n(seg_n), .dp_n(dp_n), .an_n(an_n)
    );

    // ---- LEDs: not used ----
    assign led = 16'd0;

endmodule
