`timescale 1ns/1ps

// The board's own buttons, switches and display, so you can use the chip without the PC.
//   left / right : pick a measurement (SL, Su, PL, Pu)       up / down : add / subtract 0.1 cm (hold to repeat)
//   centre       : classify the flower, or train if switch 15 is up
//   switch 0     : every flip picks the next matrix engine (SEq, PAr, SYS)
//   display      : the measurement on the left, the species (0, 1, 2) or - on the right (the engine name after a flip)
module board_panel #(parameter CLK_HZ = 100000000) (
    input  wire clk, reset,
    input  wire btn_c, btn_u, btn_d, btn_l, btn_r,
    input  wire [15:0] sw,
    output wire [31:0] x,                                     // the flower: 4 numbers of 8 bits
    output reg  run_req, train_req, output reg [15:0] train_seed, output wire [15:0] train_epochs,
    output wire [1:0] engine, output wire use_engines, input wire engines_loaded,
    input  wire result_valid, input wire [1:0] result_decision,   // the answer to our request
    input  wire train_busy, train_done,
    output wire [6:0] seg_n, output wire dp_n, output wire [7:0] an_n, output wire [15:0] led
);
    assign led = 0;
    assign train_epochs = 100;
    assign use_engines  = engines_loaded;

    // ---- the buttons and two switches
    wire step_c, step_u, step_d, step_l, step_r, sw0, sw15;
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(0)) f_c  (.clk(clk), .reset(reset), .raw(btn_c),  .step(step_c), .level());
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(1)) f_u  (.clk(clk), .reset(reset), .raw(btn_u),  .step(step_u), .level());
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(1)) f_d  (.clk(clk), .reset(reset), .raw(btn_d),  .step(step_d), .level());
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(0)) f_l  (.clk(clk), .reset(reset), .raw(btn_l),  .step(step_l), .level());
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(0)) f_r  (.clk(clk), .reset(reset), .raw(btn_r),  .step(step_r), .level());
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(0)) f_s0 (.clk(clk), .reset(reset), .raw(sw[0]),  .step(),       .level(sw0));
    button_filter #(.CLK_HZ(CLK_HZ), .REPEAT(0)) f_s15(.clk(clk), .reset(reset), .raw(sw[15]), .step(),       .level(sw15));

    // ---- switch 0: every flip picks the next engine, and its name is shown for 1.5 seconds
    reg       sw0_prev;
    reg [1:0] engine_sel;
    reg [31:0] show_name;
    assign engine = engine_sel;
    always @(posedge clk) begin
        sw0_prev <= sw0;
        if (show_name != 0) show_name <= show_name - 1;
        if (reset) begin
            engine_sel <= 2;  show_name <= 0;
        end else if (sw0 != sw0_prev) begin
            engine_sel <= (engine_sel == 2) ? 0 : engine_sel + 1;
            show_name  <= CLK_HZ * 3 / 2;
        end
    end

    // ---- the flower: 4 measurements in tenths of a cm (9 bits each), changed with the buttons
    reg  [35:0] tens;
    reg  [1:0]  sel;                              // the measurement being edited
    reg  [1:0]  rr;                               // the measurement being converted to 8 bits
    reg  [31:0] x_reg;
    wire [35:0] range_min, range_max, defaults;   // allowed range and starting value of each measurement
    wire signed [7:0] q;                          // the 8-bit number for measurement rr
    wire signed [8:0] t_rr  = tens[9*rr  +: 9];
    wire signed [8:0] t_sel = tens[9*sel +: 9];
    assign x = x_reg;

    // table: allowed ranges, starting values, and the tenths -> 8-bit conversion
    panel_features_rom rom (.feature(rr), .tenths(t_rr), .q(q),
                            .range_min(range_min), .range_max(range_max), .defaults(defaults));

    always @(posedge clk) begin
        if (reset) begin
            tens <= defaults;  sel <= 0;  rr <= 0;
        end else begin
            rr <= rr + 1;                          // convert the four measurements in turn, one per clock
            x_reg[8*rr +: 8] <= q;
            if (step_r) sel <= sel + 1;            // right / left pick the measurement
            if (step_l) sel <= sel - 1;
            if (step_u && t_sel < $signed(range_max[9*sel +: 9])) tens[9*sel +: 9] <= t_sel + 1;   // up / down,
            if (step_d && t_sel > $signed(range_min[9*sel +: 9])) tens[9*sel +: 9] <= t_sel - 1;   // inside the range
        end
    end

    // ---- the centre button: train (switch 15 up) or classify (only after training)
    reg [15:0] free_run;                           // never stops counting, so each press gives a different seed
    reg        trained, train_busy_d;
    always @(posedge clk) begin
        free_run     <= reset ? 1 : free_run + 1;
        train_busy_d <= train_busy;
        run_req      <= step_c && !sw15 && trained;
        train_req    <= step_c && sw15;
        if (step_c && sw15) train_seed <= free_run | 1;
        if (train_done) trained <= 1;
        if (reset || (train_busy && !train_busy_d)) trained <= 0;   // a new training has started
    end

    // ---- the last answer
    reg       have_result;
    reg [1:0] decision;
    always @(posedge clk) begin
        if (result_valid) begin have_result <= 1;  decision <= result_decision; end
        if (reset || (train_busy && !train_busy_d)) have_result <= 0;
    end

    // ---- the display: 8 characters (codes are in seven_seg_driver)
    localparam [4:0] BLANK = 10, DASH = 11, S = 12, P = 13, L = 14, U = 15, E = 16, Q = 17, A = 18, R = 19, Y = 20;
    wire       negative  = t_sel[8];
    wire [8:0] magnitude = negative ? -t_sel : t_sel;
    wire [4:0] whole     = negative ? DASH : magnitude / 10;      // shown like 5.1 (or -.2)
    wire [4:0] tenth     = magnitude % 10;
    wire [4:0] species   = have_result ? {3'b000, decision} : DASH;
    // the four right-hand characters: the engine name for a moment after a flip, otherwise the species
    wire [19:0] right = (show_name == 0)  ? {BLANK, BLANK, BLANK, species} :
                        (engine_sel == 0) ? {S, E, Q, BLANK} :
                        (engine_sel == 1) ? {P, A, R, BLANK} : {S, Y, S, BLANK};

    seven_seg_driver #(.CLK_HZ(CLK_HZ)) display (
        .clk(clk), .reset(reset),
        .chars({sel[1] ? P : S, sel[0] ? U : L, whole, tenth, right}),   // SL / Su / PL / Pu, then the number
        .dots(8'b0010_0000),                                              // the decimal point after the whole number
        .seg_n(seg_n), .dp_n(dp_n), .an_n(an_n)
    );
endmodule
