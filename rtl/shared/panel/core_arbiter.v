`timescale 1ns/1ps

// A traffic controller: the PC (side a) and the board buttons (side b) both want the network core, but it can do only one job at a time.
// A request waits until the core is free. The PC goes first. The done signal goes back only to whoever asked.
module core_arbiter (
    input  wire         clk,
    input  wire         reset,

    // side a (the PC)
    input  wire         a_req,
    input  wire [31:0]  a_inputs,
    input  wire [1:0]   a_engine,
    output wire         a_done,

    // side b (the board panel)
    input  wire         b_req,
    input  wire [31:0]  b_inputs,
    input  wire [1:0]   b_engine,
    output wire         b_done,

    // the shared core
    input  wire         core_busy,
    input  wire         core_done,
    output wire         core_start,
    output wire [31:0]  core_inputs,
    output wire [1:0]   core_engine
);

    reg pend_a, pend_b;   // a request is waiting
    reg owner_b;          // who is using the core now (1 = side b)
    reg running;          // the core is working on a request

    // a waiting request starts when the core is free (a wins if both wait)
    wire grant_a = pend_a && !core_busy;
    wire grant_b = pend_b && !core_busy && !pend_a;

    // send the winner's data to the core
    assign core_start  = grant_a || grant_b;
    assign core_inputs = grant_a ? a_inputs : b_inputs;
    assign core_engine = grant_a ? a_engine : b_engine;

    // tell only the side that asked that the work is finished
    assign a_done = core_done && running && !owner_b;
    assign b_done = core_done && running && owner_b;

    always @(posedge clk) begin
        if (reset) begin
            pend_a <= 1'b0;  pend_b <= 1'b0;  owner_b <= 1'b0;  running <= 1'b0;
        end else begin
            // remember new requests until they get their turn
            if (a_req) pend_a <= 1'b1;
            if (b_req) pend_b <= 1'b1;
            // when a request is granted, clear it and note who owns the core
            if (grant_a) begin pend_a <= 1'b0; owner_b <= 1'b0; running <= 1'b1; end
            if (grant_b) begin pend_b <= 1'b0; owner_b <= 1'b1; running <= 1'b1; end
            if (core_done) running <= 1'b0;
        end
    end

endmodule
