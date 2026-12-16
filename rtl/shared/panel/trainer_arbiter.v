`timescale 1ns/1ps

// The same traffic-controller idea as core_arbiter, but for the trainer (train and classify jobs).
// If several jobs wait, the order is: PC train, PC classify, board train, board classify.
module trainer_arbiter (
    input  wire         clk,
    input  wire         reset,

    // side a (the PC)
    input  wire         a_train,
    input  wire [15:0]  a_seed,
    input  wire [15:0]  a_epochs,
    input  wire         a_classify,
    input  wire [31:0]  a_x,
    output wire         a_classify_done,

    // side b (the board panel)
    input  wire         b_train,
    input  wire [15:0]  b_seed,
    input  wire [15:0]  b_epochs,
    input  wire         b_classify,
    input  wire [31:0]  b_x,
    output wire         b_classify_done,

    // the shared trainer
    input  wire         core_busy,
    input  wire         core_classify_done,
    output wire         core_start_train,
    output wire [15:0]  core_seed,
    output wire [15:0]  core_epochs,
    output wire         core_start_classify,
    output wire [31:0]  core_x,
    output wire         train_started
);

    reg pa_train, pa_class, pb_train, pb_class;   // jobs that are waiting
    reg owner_b, running;                         // who is using the trainer, and is it working

    // a job starts when the trainer is free and nothing with higher priority is waiting
    wire idle = !core_busy;
    wire g_at = pa_train && idle;
    wire g_ac = pa_class && idle && !pa_train;
    wire g_bt = pb_train && idle && !pa_train && !pa_class;
    wire g_bc = pb_class && idle && !pa_train && !pa_class && !pb_train;

    // pass the winner's settings to the trainer
    assign core_start_train    = g_at || g_bt;
    assign core_seed           = g_at ? a_seed : b_seed;
    assign core_epochs         = g_at ? a_epochs : b_epochs;
    assign core_start_classify = g_ac || g_bc;

    // keep the flower's numbers steady while the trainer works on them
    reg [31:0] x_hold;
    assign core_x              = g_ac ? a_x : g_bc ? b_x : x_hold;
    assign train_started       = core_start_train;

    // tell only the side that asked that the answer is ready
    assign a_classify_done = core_classify_done && running && !owner_b;
    assign b_classify_done = core_classify_done && running && owner_b;

    always @(posedge clk) begin
        if (reset) begin
            pa_train <= 1'b0; pa_class <= 1'b0; pb_train <= 1'b0; pb_class <= 1'b0;
            owner_b <= 1'b0; running <= 1'b0; x_hold <= 32'd0;
        end else begin
            if (g_ac) x_hold <= a_x;
            if (g_bc) x_hold <= b_x;
            // remember new requests until they get their turn
            if (a_train)    pa_train <= 1'b1;
            if (a_classify) pa_class <= 1'b1;
            if (b_train)    pb_train <= 1'b1;
            if (b_classify) pb_class <= 1'b1;
            // clear a request once it starts
            if (g_at) pa_train <= 1'b0;
            if (g_bt) pb_train <= 1'b0;
            if (g_ac) begin pa_class <= 1'b0; owner_b <= 1'b0; running <= 1'b1; end
            if (g_bc) begin pb_class <= 1'b0; owner_b <= 1'b1; running <= 1'b1; end
            if (core_classify_done) running <= 1'b0;
        end
    end

endmodule
