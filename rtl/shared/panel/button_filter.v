`timescale 1ns/1ps

// Cleans up a push button: removes the shaking when pressed, and gives one short pulse (step) per press.
// If REPEAT is 1, holding the button keeps pulsing, faster and faster. level is the steady state of the button.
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
    input  wire raw,     // the button pin, straight from the board
    output reg  step,    // one pulse per press
    output reg  level    // 1 while the button is held down
);

    // turn the times in milliseconds into counts of clock ticks
    localparam integer PER_MS     = CLK_HZ / 1000;
    localparam integer DEBOUNCE   = (PER_MS * DEBOUNCE_MS < 2) ? 2 : PER_MS * DEBOUNCE_MS;
    localparam integer DELAY      = PER_MS * REPEAT_DELAY_MS;
    localparam integer SLOW       = PER_MS * REPEAT_SLOW_MS;
    localparam integer FAST       = PER_MS * REPEAT_FAST_MS;

    // the button can change at any time, so it goes through two registers first to be safe
    (* ASYNC_REG = "TRUE" *) reg [1:0] sync;
    reg [31:0] stable_count;   // how long the button has looked different
    reg [31:0] hold_count;     // how long it has been held since the last repeat
    reg [4:0]  repeats;        // how many repeats so far (more repeats = faster)

    // time to wait before the next repeat: first a long wait, then slow, then fast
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

            // debounce: only accept a change if it stays the same for the whole debounce time
            if (sync[1] == level) begin
                stable_count <= 32'd0;
            end else if (stable_count >= DEBOUNCE - 1) begin
                stable_count <= 32'd0;
                level        <= sync[1];
                if (sync[1]) step <= 1'b1;   // a new press gives one pulse
            end else begin
                stable_count <= stable_count + 1'b1;
            end

            // while the button is held, give extra pulses at regular times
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
