`timescale 1ns/1ps

// The same traffic-controller idea as core_arbiter, but for the trainer (train and classify jobs).
// If several jobs wait, the order is: PC train, PC classify, board train, board classify.
module trainer_arbiter (
    input  wire clk, reset,
    input  wire a_train, input wire [15:0] a_seed, a_epochs, input wire a_classify, input wire [31:0] a_x,   // side a (the PC)
    output wire a_classify_done,
    input  wire b_train, input wire [15:0] b_seed, b_epochs, input wire b_classify, input wire [31:0] b_x,   // side b (the panel)
    output wire b_classify_done,
    input  wire core_busy, core_classify_done,                                                               // the shared trainer
    output wire core_start_train, output wire [15:0] core_seed, core_epochs,
    output wire core_start_classify, output wire [31:0] core_x, output wire train_started
);

    reg pa_train, pa_class, pb_train, pb_class;   // jobs that are waiting
    reg owner_b, running;                         // who is using the trainer, and is it working
    reg [31:0] x_hold;                            // keeps the flower steady while the trainer works

    // a job starts when the trainer is free and nothing with higher priority is waiting
    wire idle = !core_busy;
    wire g_at = pa_train && idle;
    wire g_ac = pa_class && idle && !pa_train;
    wire g_bt = pb_train && idle && !pa_train && !pa_class;
    wire g_bc = pb_class && idle && !pa_train && !pa_class && !pb_train;

    assign core_start_train    = g_at || g_bt;
    assign core_seed           = g_at ? a_seed : b_seed;
    assign core_epochs         = g_at ? a_epochs : b_epochs;
    assign core_start_classify = g_ac || g_bc;
    assign core_x              = g_ac ? a_x : g_bc ? b_x : x_hold;
    assign train_started       = core_start_train;
    assign a_classify_done     = core_classify_done && running && !owner_b;   // tell only the side that asked
    assign b_classify_done     = core_classify_done && running && owner_b;

    always @(posedge clk) begin
        if (reset) begin
            pa_train <= 0;  pa_class <= 0;  pb_train <= 0;  pb_class <= 0;
            owner_b <= 0;  running <= 0;  x_hold <= 0;
        end else begin
            if (a_train)    pa_train <= 1;        // remember requests until they get their turn
            if (a_classify) pa_class <= 1;
            if (b_train)    pb_train <= 1;
            if (b_classify) pb_class <= 1;
            if (g_at) pa_train <= 0;              // clear a request once it starts
            if (g_bt) pb_train <= 0;
            if (g_ac) begin pa_class <= 0;  owner_b <= 0;  running <= 1;  x_hold <= a_x; end
            if (g_bc) begin pb_class <= 0;  owner_b <= 1;  running <= 1;  x_hold <= b_x; end
            if (core_classify_done) running <= 0;
        end
    end

endmodule
