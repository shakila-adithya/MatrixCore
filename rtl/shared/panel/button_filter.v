`timescale 1ns/1ps

// Turns a button into one short pulse (step) per press. If REPEAT is 1, holding it keeps pulsing every 0.2 s.
// level is the steady state of the pin (1 = pressed or switch up).
module button_filter #(parameter CLK_HZ = 100000000, REPEAT = 1) (
    input  wire clk, reset, raw,
    output wire step, level
);
    (* ASYNC_REG = "TRUE" *) reg [1:0] sync;   // the pin can change at any time, so it goes through two registers
    reg        prev;                            // the level one clock ago
    reg [31:0] held;                            // how long the button has been held

    wire again = REPEAT && held == CLK_HZ / 5;  // held long enough for the next repeat
    assign level = sync[1];
    assign step  = (level && !prev) || again;   // a new press, or a repeat

    always @(posedge clk) begin
        sync <= {sync[0], raw};
        prev <= level;
        held <= (reset || !level || again) ? 0 : held + 1;
    end
endmodule
