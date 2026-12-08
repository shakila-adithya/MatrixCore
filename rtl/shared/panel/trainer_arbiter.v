`timescale 1ns/1ps

// Lets the PC (UART controller) and the board's panel share trainer_core. Each source raises
// one-clock requests (train, classify); the arbiter holds them until the core is idle and starts
// the core with that source's arguments. Order when several wait: PC train, PC classify,
// panel train, panel classify.
//
// classify_done only goes to the source that asked, and train_started tells the controller
// about a training that began (from either side) so it can forget what the old network was.
module trainer_arbiter (
    input  wire         clk,
    input  wire         reset,

    input  wire         a_train,           // PC
    input  wire [15:0]  a_seed,
    input  wire [15:0]  a_epochs,
    input  wire         a_classify,
    input  wire [31:0]  a_x,
    output wire         a_classify_done,

    input  wire         b_train,           // panel
    input  wire [15:0]  b_seed,
    input  wire [15:0]  b_epochs,
    input  wire         b_classify,
    input  wire [31:0]  b_x,
    output wire         b_classify_done,

    input  wire         core_busy,
    input  wire         core_classify_done,
    output wire         core_start_train,
    output wire [15:0]  core_seed,
    output wire [15:0]  core_epochs,
    output wire         core_start_classify,
    output wire [31:0]  core_x,
    output wire         train_started
);

    reg pa_train, pa_class, pb_train, pb_class;
    reg owner_b, running;

    wire idle = !core_busy;
    wire g_at = pa_train && idle;
    wire g_ac = pa_class && idle && !pa_train;
    wire g_bt = pb_train && idle && !pa_train && !pa_class;
    wire g_bc = pb_class && idle && !pa_train && !pa_class && !pb_train;

    assign core_start_train    = g_at || g_bt;
    assign core_seed           = g_at ? a_seed : b_seed;
    assign core_epochs         = g_at ? a_epochs : b_epochs;
    assign core_start_classify = g_ac || g_bc;
    // trainer_core reads classify_x one clock after the start pulse, so it is held until the run ends
    reg [31:0] x_hold;
    assign core_x              = g_ac ? a_x : g_bc ? b_x : x_hold;
    assign train_started       = core_start_train;

    assign a_classify_done = core_classify_done && running && !owner_b;
    assign b_classify_done = core_classify_done && running && owner_b;

    always @(posedge clk) begin
        if (reset) begin
            pa_train <= 1'b0; pa_class <= 1'b0; pb_train <= 1'b0; pb_class <= 1'b0;
            owner_b <= 1'b0; running <= 1'b0; x_hold <= 32'd0;
        end else begin
            if (g_ac) x_hold <= a_x;
            if (g_bc) x_hold <= b_x;
            if (a_train)    pa_train <= 1'b1;
            if (a_classify) pa_class <= 1'b1;
            if (b_train)    pb_train <= 1'b1;
            if (b_classify) pb_class <= 1'b1;
            if (g_at) pa_train <= 1'b0;
            if (g_bt) pb_train <= 1'b0;
            if (g_ac) begin pa_class <= 1'b0; owner_b <= 1'b0; running <= 1'b1; end
            if (g_bc) begin pb_class <= 1'b0; owner_b <= 1'b1; running <= 1'b1; end
            if (core_classify_done) running <= 1'b0;
        end
    end

endmodule
