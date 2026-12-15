`timescale 1ns/1ps

// Lets the PC and the board panel share one network core.
// Each side raises a one-clock request, which waits until the core is idle. The PC goes first.
// The done pulse goes back only to the side that asked.
module core_arbiter (
    input  wire         clk,
    input  wire         reset,

    input  wire         a_req,
    input  wire [31:0]  a_inputs,
    input  wire [1:0]   a_engine,
    output wire         a_done,

    input  wire         b_req,
    input  wire [31:0]  b_inputs,
    input  wire [1:0]   b_engine,
    output wire         b_done,

    input  wire         core_busy,
    input  wire         core_done,
    output wire         core_start,
    output wire [31:0]  core_inputs,
    output wire [1:0]   core_engine
);

    reg pend_a, pend_b;
    reg owner_b;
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
