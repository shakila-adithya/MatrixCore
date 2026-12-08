`timescale 1ns/1ps

module board_controls #(
    parameter integer SWITCH_CYCLES = 500000,
    parameter integer BUTTON_CYCLES = 1000000
) (
    input wire clk,
    input wire reset,
    input wire [11:0] switch_pins,
    input wire [4:0] button_pins,
    output reg [11:0] switches,
    output reg switches_ready,
    output wire switches_settled,
    output wire [4:0] press
);
    (* ASYNC_REG = "TRUE" *) reg [11:0] switch_meta, switch_sync;
    (* ASYNC_REG = "TRUE" *) reg [4:0] button_meta, button_sync;
    reg [1:0] sample_ready;
    always @(posedge clk) begin
        if (reset) begin
            switch_meta <= 0;
            switch_sync <= 0;
            button_meta <= 0;
            button_sync <= 0;
            sample_ready <= 0;
        end else begin
            switch_meta <= switch_pins;
            switch_sync <= switch_meta;
            button_meta <= button_pins;
            button_sync <= button_meta;
            sample_ready <= {sample_ready[0], 1'b1};
        end
    end

    localparam integer SW_COUNT_BITS = $clog2(SWITCH_CYCLES + 1);
    reg [SW_COUNT_BITS-1:0] stable_count;
    reg [11:0] candidate;
    assign switches_settled = switches_ready && switch_sync == switches &&
                              stable_count == SWITCH_CYCLES;

    always @(posedge clk) begin
        if (reset) begin
            switches <= 0;
            switches_ready <= 0;
            candidate <= 0;
            stable_count <= 0;
        end else if (sample_ready[1]) begin
            candidate <= switch_sync;
            if (switch_sync != candidate)
                stable_count <= 1;
            else if (stable_count < SWITCH_CYCLES)
                stable_count <= stable_count + 1'b1;

            if (SWITCH_CYCLES == 1 ||
                (switch_sync == candidate && stable_count >= SWITCH_CYCLES - 1)) begin
                switches <= switch_sync;
                switches_ready <= 1;
            end
        end
    end

    localparam integer BUTTON_COUNT_BITS = $clog2(BUTTON_CYCLES + 1);
    genvar i;
    generate
        for (i = 0; i < 5; i = i + 1) begin : debounce
            reg armed, pressed, event_pulse;
            reg [BUTTON_COUNT_BITS-1:0] count;
            assign press[i] = event_pulse;
            always @(posedge clk) begin
                event_pulse <= 0;
                if (reset) begin
                    armed <= 0;
                    pressed <= 0;
                    count <= 0;
                end else if (sample_ready[1]) begin
                    if ((!armed && button_sync[i]) || (armed && button_sync[i] == pressed))
                        count <= 0;
                    else if (count == BUTTON_CYCLES - 1) begin
                        count <= 0;
                        armed <= 1;
                        pressed <= button_sync[i];
                        event_pulse <= armed && button_sync[i];
                    end else
                        count <= count + 1'b1;
                end
            end
        end
    endgenerate
endmodule
