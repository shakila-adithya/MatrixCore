`timescale 1ns/1ps

// The board's own buttons, switches and display, so you can use the chip without the PC.
module board_panel #(
    parameter CLK_HZ = 100000000,
    parameter MODE   = 0
) (
    input  wire         clk,
    input  wire         reset,

    input  wire         btn_c, btn_u, btn_d, btn_l, btn_r,
    input  wire [15:0]  sw,

    output wire [31:0]  x,
    output wire [1:0]   engine,
    output reg          run_req,
    output reg          train_req,
    output reg  [15:0]  train_seed,
    output wire [15:0]  train_epochs,
    output wire         use_engines,

    input  wire         result_valid,
    input  wire [1:0]   result_decision,
    input  wire         result_has_cycles,
    input  wire [15:0]  result_cycles,
    input  wire [1:0]   result_engine,
    input  wire         train_busy,
    input  wire         train_done,
    input  wire         engines_loaded,

    output wire [127:0] state_out,
    output wire [6:0]   seg_n,
    output wire         dp_n,
    output wire [7:0]   an_n,
    output wire [15:0]  led
);

    // letter codes used on the display (the same numbers as in seven_seg_driver)
    localparam [4:0] C_BLANK = 5'd10, C_DASH = 5'd11, C_A = 5'd12, C_E = 5'd16, C_G = 5'd18,
                     C_I = 5'd19, C_L = 5'd20, C_O = 5'd21, C_P = 5'd22, C_R = 5'd23, C_S = 5'd24,
                     C_T = 5'd25, C_V = 5'd27, C_LOWU = 5'd29, C_Q = 5'd30, C_Y = 5'd31;

    // Buttons: left/right pick the measurement, up/down add or subtract 0.1 cm (hold to repeat),
    // centre classifies the flower (or trains if switch 15 is up). Switch 0: every flip picks the next engine.
    wire step_c, step_u, step_d, step_l, step_r;
    // one cleaner for each button (the up and down buttons repeat when held)
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(0)) f_c (.clk(clk), .reset(reset), .raw(btn_c), .step(step_c), .level());
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(1)) f_u (.clk(clk), .reset(reset), .raw(btn_u), .step(step_u), .level());
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(1)) f_d (.clk(clk), .reset(reset), .raw(btn_d), .step(step_d), .level());
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(0)) f_l (.clk(clk), .reset(reset), .raw(btn_l), .step(step_l), .level());
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(0)) f_r (.clk(clk), .reset(reset), .raw(btn_r), .step(step_r), .level());

    // switch 15 can change at any time, so it goes through two registers to be safe
    (* ASYNC_REG = "TRUE" *) reg [1:0] sw15_sync;
    wire sw15 = sw15_sync[1];
    always @(posedge clk) begin
        if (reset) sw15_sync <= 2'b00;
        else       sw15_sync <= {sw15_sync[0], sw[15]};
    end

    // switch 0: every flip (up or down) moves to the next engine
    wire engine_switch;
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(0)) f_engine (.clk(clk), .reset(reset), .raw(sw[0]), .step(), .level(engine_switch));
    reg        engine_switch_d;
    reg  [1:0] engine_sel;
    reg [31:0] engine_show;
    reg [31:0] boot_hold;
    wire       flipped = (engine_switch != engine_switch_d) && boot_hold == 0;

    // the flower's measurements are kept in tenths of a cm, and turned into 8-bit numbers one per clock
    wire [35:0] range_min, range_max, defaults;
    wire signed [7:0] q;
    reg  [35:0] tens;
    reg  [1:0]  sel;
    reg  [1:0]  rr;
    reg  [31:0] x_reg;

    // the value being converted (rr), the value being edited (sel), and its allowed range
    wire signed [8:0] t_rr  = tens[9*rr  +: 9];
    wire signed [8:0] t_sel = tens[9*sel +: 9];
    wire signed [8:0] lo    = range_min[9*sel +: 9];
    wire signed [8:0] hi    = range_max[9*sel +: 9];

    // table that gives the allowed range, starting values, and the 8-bit number for each measurement
    panel_features_rom rom (.feature(rr), .tenths(t_rr), .q(q),
                            .range_min(range_min), .range_max(range_max), .defaults(defaults));

    always @(posedge clk) begin
        if (reset) begin
            tens  <= defaults;
            sel   <= 2'd0;
            rr    <= 2'd0;
            x_reg <= 32'd0;
        end else begin
            // convert the four measurements in turn
            rr <= rr + 1'b1;
            x_reg[8*rr +: 8] <= q;
            // left/right pick the measurement, up/down change it (but stay inside its range)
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

    // what the centre button does. For training, the random seed comes from a counter that never stops,
    // so each press gives a different seed.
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
                // switch 15 up: start training
                if (MODE == 1 && sw15) begin
                    train_req  <= 1'b1;
                    train_seed <= (free_run == 16'd0) ? 16'hACE1 : free_run;
                    last_seed  <= (free_run == 16'd0) ? 16'hACE1 : free_run;
                    train_seq  <= train_seq + 1'b1;
                // otherwise classify, but only once the chip has trained
                end else if (MODE == 0 || trained) begin
                    run_req <= 1'b1;
                end
            end
        end
    end

    // remember the last answer (only answers to this panel's own requests)
    reg        have_result, has_cycles;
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
            // training just started: forget the old answer
            if (train_busy && !train_busy_d) begin
                have_result <= 1'b0;  has_cycles <= 1'b0;  trained <= 1'b0;
            end
            if (train_done) trained <= 1'b1;
            // a new answer arrived: keep it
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

    // a summary of the panel's state, for the PC to read (16 bytes)
    assign state_out = {train_seq, 16'd100, last_seed,
                        6'd0, used_engine, cycles,
                        trained, has_cycles, 2'b00, sw15, have_result, decision,
                        run_seq, 6'd0, engine, 6'd0, sel,
                        tens[27 +: 8], tens[18 +: 8], tens[9 +: 8], tens[0 +: 8]};

    // display: the left half shows the measurement (like PL 4.6), the right half shows the species number
    // (0 setosa, 1 versicolor, 2 virginica, - if no answer yet) or, after an engine flip, the engine name (SEq, PAr, SYS)
    // split the value into a sign, a whole number and one decimal digit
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

    // the four right-hand characters: the engine name for a moment after a flip, otherwise the species number
    reg [4:0] r3, r2, r1, r0;
    always @* begin
        r3 = C_DASH; r2 = C_DASH; r1 = C_DASH; r0 = C_DASH;
        if (engine_show != 0) begin
            r0 = C_BLANK;
            case (engine_sel)
                2'd0:    begin r3 = C_S; r2 = C_E; r1 = C_Q; end
                2'd1:    begin r3 = C_P; r2 = C_A; r1 = C_R; end
                default: begin r3 = C_S; r2 = C_Y; r1 = C_S; end
            endcase
        end else begin
            r3 = C_BLANK; r2 = C_BLANK; r1 = C_BLANK;
            r0 = have_result ? {3'b000, 2'b00, decision} : C_DASH;
        end
    end

    // all 8 characters put together, then shown by the display driver
    wire [39:0] chars = {tag1, tag2, whole_char, {1'b0, frac}, r3, r2, r1, r0};

    seven_seg_driver #(.CLK_HZ(CLK_HZ)) display (
        .clk(clk), .reset(reset), .chars(chars), .dots(8'b0010_0000),
        .seg_n(seg_n), .dp_n(dp_n), .an_n(an_n)
    );

    // the LEDs are not used
    assign led = 16'd0;

endmodule
