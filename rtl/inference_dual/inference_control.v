`timescale 1ns/1ps

module inference_control (
    input wire clk,
    input wire reset,
    input wire [11:0] switches,
    input wire switches_ready,
    input wire switches_settled,
    input wire [4:0] press,
    input wire example_valid,
    input wire [31:0] example_inputs,
    input wire uart_idle,
    input wire [7:0] uart_error,
    input wire pc_request,
    input wire [31:0] pc_inputs,
    input wire [1:0] pc_engine,
    output reg pc_accept,
    output reg pc_result_done,
    input wire update_request,
    input wire [31:0] update_revision,
    input wire [7:0] update_engine,
    input wire [31:0] update_inputs,
    output reg [7:0] update_status,

    output wire core_start,
    output reg [31:0] run_inputs,
    output reg [1:0] run_engine,
    input wire core_done,
    input wire [127:0] core_hidden,
    input wire [95:0] core_scores,
    input wire [1:0] core_decision,
    input wire [1:0] core_engine_used,
    input wire [15:0] core_cycles_total, core_cycles_l1, core_cycles_l2,

    output reg [31:0] accepted_inputs,
    output reg [1:0] selected_engine,
    output reg board_active,
    output wire board_requested,
    output wire handoff_pending,
    output wire busy,
    output reg result_present,
    output reg result_current,
    output reg [7:0] error_code,
    output wire [31:0] state_revision,
    output reg [31:0] config_revision,
    output reg [31:0] result_id,
    output reg [31:0] result_inputs,
    output reg [127:0] result_hidden,
    output reg [95:0] result_scores,
    output reg [1:0] result_decision,
    output reg [1:0] result_engine,
    output reg [15:0] result_cycles_total, result_cycles_l1, result_cycles_l2,

    input wire display_has_low_page,
    output reg [1:0] feature,
    output reg [2:0] page,
    output reg low_page,
    output reg preview,
    output wire [15:0] leds
);
    localparam [1:0] IDLE = 0, LAUNCH = 1, RUNNING = 2;
    localparam [7:0] NO_ERROR = 0, INVALID_ENGINE = 1, INVALID_EXAMPLE = 2,
                     UNSETTLED = 3, INFERENCE_BUSY = 4, CONFLICT = 5,
                     WRONG_SOURCE = 6;
    localparam [2:0] CLASS_PAGE = 7;

    reg [1:0] run_state;
    reg run_from_pc;
    wire up = press[0], down = press[1], save = press[2],
         run = press[3], next_page = press[4];
    wire example_mode = switches[10];
    wire result_visible = result_current && !busy;

    assign core_start = run_state == LAUNCH;
    assign busy = run_state != IDLE;
    assign board_requested = switches_ready && switches[11];
    assign handoff_pending = switches_ready && board_active != board_requested;
    wire handoff = handoff_pending && !busy && uart_idle && !pc_request;
    wire pc_admit = pc_request && switches_ready && !board_active && !busy && pc_engine != 3;
    wire [7:0] update_check = (!switches_ready || board_active || handoff_pending) ? 8'd4 :
                              busy ? 8'd5 :
                              update_revision != config_revision ? 8'd6 :
                              update_engine > 2 ? 8'd7 : 8'd0;
    wire update_accept = update_request && update_check == 0;
    wire board_idle = board_active && !handoff_pending && !busy;
    wire board_save = board_idle && switches_settled && save && !run &&
                      (!example_mode || example_valid);
    wire board_run = board_idle && switches_settled && run && !save && switches[9:8] != 3;
    wire apply_board_engine = (!busy || core_done) && switches_settled &&
                              ((board_active && !handoff_pending) || (handoff && board_requested));

    reg [31:0] next_inputs;
    always @* begin
        next_inputs = accepted_inputs;
        if (pc_admit)
            next_inputs = pc_inputs;
        else if (update_accept)
            next_inputs = update_inputs;
        else if (board_save) begin
            if (example_mode)
                next_inputs = example_inputs;
            else
                next_inputs[8*feature +: 8] = switches[7:0];
        end
    end

    wire [1:0] next_engine = pc_admit ? pc_engine :
                             update_accept ? update_engine[1:0] :
                             apply_board_engine ? switches[9:8] : selected_engine;
    wire config_changed = next_inputs != accepted_inputs || next_engine != selected_engine;
    wire [2:0] prediction = result_visible ? (3'b001 << result_decision) : 3'b000;
    assign leds = {board_active, 9'b0, prediction, (error_code != NO_ERROR ||
                   (board_active && selected_engine == 3)), result_visible, busy};

    always @(posedge clk) begin
        if (reset) begin
            board_active <= 0;
            accepted_inputs <= 0;
            selected_engine <= 2;
            config_revision <= 0;
            result_present <= 0;
            result_current <= 0;
            result_id <= 0;
            result_inputs <= 0;
            result_hidden <= 0;
            result_scores <= 0;
            result_decision <= 0;
            result_engine <= 0;
            result_cycles_total <= 0;
            result_cycles_l1 <= 0;
            result_cycles_l2 <= 0;
            run_inputs <= 0;
            run_engine <= 2;
            run_from_pc <= 0;
            run_state <= IDLE;
            pc_accept <= 0;
            pc_result_done <= 0;
            update_status <= 0;
        end else begin
            pc_accept <= pc_admit;
            pc_result_done <= 0;
            if (update_request)
                update_status <= update_check;

            if (handoff)
                board_active <= board_requested;
            if (config_changed) begin
                accepted_inputs <= next_inputs;
                selected_engine <= next_engine;
                config_revision <= config_revision + 1'b1;
                result_current <= 0;
            end

            case (run_state)
                IDLE: if (pc_admit || board_run) begin
                    run_inputs <= next_inputs;
                    run_engine <= next_engine;
                    run_from_pc <= pc_admit;
                    run_state <= LAUNCH;
                end
                LAUNCH: run_state <= RUNNING;
                RUNNING: if (core_done) begin
                    result_present <= 1;
                    result_current <= !config_changed;
                    result_id <= result_id + 1'b1;
                    result_inputs <= run_inputs;
                    result_hidden <= core_hidden;
                    result_scores <= core_scores;
                    result_decision <= core_decision;
                    result_engine <= core_engine_used;
                    result_cycles_total <= core_cycles_total;
                    result_cycles_l1 <= core_cycles_l1;
                    result_cycles_l2 <= core_cycles_l2;
                    pc_result_done <= run_from_pc;
                    run_state <= IDLE;
                end
                default: run_state <= IDLE;
            endcase
        end
    end

    always @(posedge clk) begin
        if (reset)
            error_code <= NO_ERROR;
        else if (uart_error != NO_ERROR)
            error_code <= uart_error;
        else if (pc_request && (!switches_ready || board_active))
            error_code <= WRONG_SOURCE;
        else if (pc_request && busy)
            error_code <= INFERENCE_BUSY;
        else if (pc_request && pc_engine == 3)
            error_code <= INVALID_ENGINE;
        else if (board_active && (save || run)) begin
            if (handoff_pending)
                error_code <= WRONG_SOURCE;
            else if (busy)
                error_code <= INFERENCE_BUSY;
            else if (save && run)
                error_code <= CONFLICT;
            else if (!switches_settled)
                error_code <= UNSETTLED;
            else if (save && example_mode && !example_valid)
                error_code <= INVALID_EXAMPLE;
            else if (switches[9:8] == 3)
                error_code <= INVALID_ENGINE;
            else
                error_code <= NO_ERROR;
        end else if (pc_admit)
            error_code <= NO_ERROR;
        else if (apply_board_engine && switches[9:8] == 3 && selected_engine != 3)
            error_code <= INVALID_ENGINE;
        else if (apply_board_engine && switches[9:8] != 3 && error_code == INVALID_ENGINE)
            error_code <= NO_ERROR;
    end

    reg [8:0] last_editor_switches;
    wire [8:0] editor_switches = {example_mode, switches[7:0]};
    wire [1:0] feature_after_press = up ? feature + 2'd1 : feature - 2'd1;
    always @(posedge clk) begin
        if (reset) begin
            feature <= 0;
            page <= 0;
            low_page <= 0;
            preview <= 0;
            last_editor_switches <= 0;
        end else begin
            if (switches_settled)
                last_editor_switches <= editor_switches;
            if (run_state == RUNNING && core_done) begin
                page <= CLASS_PAGE;
                low_page <= 0;
                preview <= 0;
            end else if (handoff) begin
                preview <= 0;
                low_page <= 0;
            end else if (board_save) begin
                page <= {1'b0, feature};
                preview <= 0;
                low_page <= 0;
            end else if (board_idle && (up ^ down)) begin
                feature <= feature_after_press;
                page <= {1'b0, feature_after_press};
                preview <= 1;
                low_page <= 0;
            end else if (next_page) begin
                if (display_has_low_page && !low_page)
                    low_page <= 1;
                else begin
                    page <= page + 1'b1;
                    low_page <= 0;
                end
                preview <= 0;
            end else if (board_idle && switches_settled && editor_switches != last_editor_switches) begin
                page <= {1'b0, feature};
                preview <= 1;
                low_page <= 0;
            end
        end
    end

    // Account for all observable changes on the edge they become visible.
    wire [111:0] observable = {accepted_inputs, selected_engine, board_active,
        board_requested, handoff_pending, busy, result_present, result_current,
        error_code, config_revision, result_id};
    reg [111:0] previous_observable;
    reg [31:0] revision_base;
    assign state_revision = revision_base + {31'b0, (observable != previous_observable)};
    always @(posedge clk) begin
        if (reset) begin
            revision_base <= 0;
            previous_observable <= {32'd0, 2'd2, 78'd0};
        end else begin
            revision_base <= state_revision;
            previous_observable <= observable;
        end
    end
endmodule
