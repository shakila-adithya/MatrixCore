`timescale 1ns/1ps

// Lets two sources share one nn_inference_core: the PC (through the UART controller) and the
// board's own panel. Each source raises a one-clock request; the arbiter holds it until the core
// is idle, then starts the core with that source's inputs. The PC wins when both wait.
//
// The `done` pulse of a run only goes to the source that asked for it, so a controller waiting
// for its own answer can never be handed the answer to a button press.
module core_arbiter (
    input  wire         clk,
    input  wire         reset,

    // source A: the UART controller
    input  wire         a_req,
    input  wire [31:0]  a_inputs,
    input  wire [1:0]   a_engine,
    output wire         a_done,

    // source B: the panel
    input  wire         b_req,
    input  wire [31:0]  b_inputs,
    input  wire [1:0]   b_engine,
    output wire         b_done,

    // the core
    input  wire         core_busy,
    input  wire         core_done,
    output wire         core_start,
    output wire [31:0]  core_inputs,
    output wire [1:0]   core_engine
);

    reg pend_a, pend_b;
    reg owner_b;                 // who started the run in progress
    reg running;

    wire grant_a = pend_a && !core_busy;
    wire grant_b = pend_b && !core_busy && !pend_a;

    assign core_start  = grant_a || grant_b;
    assign core_inputs = grant_a ? a_inputs : b_inputs;
    assign core_engine = grant_a ? a_engine : b_engine;

    assign a_done = core_done && running && !owner_b;
    assign b_done = core_done && running && owner_b;

    always @(posedge clk) begin
        if (reset) begin
            pend_a <= 1'b0;  pend_b <= 1'b0;  owner_b <= 1'b0;  running <= 1'b0;
        end else begin
            if (a_req) pend_a <= 1'b1;
            if (b_req) pend_b <= 1'b1;
            if (grant_a) begin pend_a <= 1'b0; owner_b <= 1'b0; running <= 1'b1; end
            if (grant_b) begin pend_b <= 1'b0; owner_b <= 1'b1; running <= 1'b1; end
            if (core_done) running <= 1'b0;
        end
    end

endmodule
