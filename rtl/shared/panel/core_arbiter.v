`timescale 1ns/1ps

// A traffic controller: the PC (side a) and the board buttons (side b) both want the network core,
// but it can do only one job at a time. A request waits until the core is free. The PC goes first.
module core_arbiter (
    input  wire clk, reset,
    input  wire a_req, input wire [31:0] a_inputs, input wire [1:0] a_engine, output wire a_done,   // side a (the PC)
    input  wire b_req, input wire [31:0] b_inputs, input wire [1:0] b_engine, output wire b_done,   // side b (the panel)
    input  wire core_busy, core_done,                                                               // the shared core
    output wire core_start, output wire [31:0] core_inputs, output wire [1:0] core_engine
);

    reg pend_a, pend_b;   // a request is waiting
    reg owner_b;          // who is using the core now (1 = side b)
    reg running;          // the core is working on a request

    wire grant_a = pend_a && !core_busy;                // a waiting request starts when the core is free
    wire grant_b = pend_b && !core_busy && !pend_a;     // (a wins if both wait)

    assign core_start  = grant_a || grant_b;
    assign core_inputs = grant_a ? a_inputs : b_inputs;
    assign core_engine = grant_a ? a_engine : b_engine;
    assign a_done = core_done && running && !owner_b;   // tell only the side that asked
    assign b_done = core_done && running && owner_b;

    always @(posedge clk) begin
        if (reset) begin
            pend_a <= 0;  pend_b <= 0;  owner_b <= 0;  running <= 0;
        end else begin
            if (a_req) pend_a <= 1;                     // remember requests until they get their turn
            if (b_req) pend_b <= 1;
            if (grant_a) begin pend_a <= 0;  owner_b <= 0;  running <= 1; end
            if (grant_b) begin pend_b <= 0;  owner_b <= 1;  running <= 1; end
            if (core_done) running <= 0;
        end
    end

endmodule
