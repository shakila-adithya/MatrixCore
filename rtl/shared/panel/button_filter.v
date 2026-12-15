`timescale 1ns/1ps

// Cleans up one push button: synchronises it, removes bounce, and gives a one-clock pulse (step) per press.
// With REPEAT = 1 it keeps pulsing while the button is held. level is the stable button state.
module button_filter #(
    parameter CLK_HZ          = 100000000,
    parameter DEBOUNCE_MS     = 20,
    parameter REPEAT          = 1,
    parameter REPEAT_DELAY_MS = 400,
    parameter REPEAT_SLOW_MS  = 125,
    parameter REPEAT_FAST_MS  = 50,
    parameter SLOW_STEPS      = 10
) (
    input  wire clk,
    input  wire reset,
    input  wire raw,
    output reg  step,
    output reg  level
);

    localparam integer PER_MS     = CLK_HZ / 1000;
    localparam integer DEBOUNCE   = (PER_MS * DEBOUNCE_MS < 2) ? 2 : PER_MS * DEBOUNCE_MS;
    localparam integer DELAY      = PER_MS * REPEAT_DELAY_MS;
    localparam integer SLOW       = PER_MS * REPEAT_SLOW_MS;
    localparam integer FAST       = PER_MS * REPEAT_FAST_MS;

    // two flip-flops to bring the pin into the clock domain
    (* ASYNC_REG = "TRUE" *) reg [1:0] sync;
    reg [31:0] stable_count;
    reg [31:0] hold_count;
    reg [4:0]  repeats;

    wire [31:0] limit = (repeats == 0) ? DELAY : (repeats < SLOW_STEPS) ? SLOW : FAST;

    always @(posedge clk) begin
        if (reset) begin
            sync         <= 2'b00;
            stable_count <= 32'd0;
            hold_count   <= 32'd0;
            repeats      <= 5'd0;
            level        <= 1'b0;
            step         <= 1'b0;
        end else begin
            step <= 1'b0;
            sync <= {sync[0], raw};

            // the pin must stay different from level for the whole debounce time
            if (sync[1] == level) begin
                stable_count <= 32'd0;
            end else if (stable_count >= DEBOUNCE - 1) begin
                stable_count <= 32'd0;
                level        <= sync[1];
                if (sync[1]) step <= 1'b1;
            end else begin
                stable_count <= stable_count + 1'b1;
            end

            // auto-repeat while held
            if (!level || !REPEAT) begin
                hold_count <= 32'd0;
                repeats    <= 5'd0;
            end else if (hold_count >= limit - 1) begin
                hold_count <= 32'd0;
                step       <= 1'b1;
                if (repeats != 5'd31) repeats <= repeats + 1'b1;
            end else begin
                hold_count <= hold_count + 1'b1;
            end
        end
    end

endmodule
