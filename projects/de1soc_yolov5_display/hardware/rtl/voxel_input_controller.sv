`timescale 1ns/1ps

/*
 * DE1-SoC pushbutton-only input controller.
 *
 * KEY inputs are asynchronous and active low.  Each key is synchronized,
 * debounced and exported through INPUT_STATE:
 *   bit 0  KEY0  forward
 *   bit 1  KEY1  backward
 *   bit 2  KEY2  turn left
 *   bit 3  KEY3  turn right
 *   bit 4  KEY0+KEY1  fire
 *   bit 5  KEY2+KEY3  use/open
 *
 * last_scan_code is retained at the shell boundary for register-layout
 * compatibility.  It now reports a button transition:
 *   bit 7 = released, bits 1:0 = KEY index.
 */
module voxel_input_controller #(
    parameter integer DEBOUNCE_BITS = 18
) (
    input  logic        clk,
    input  logic        reset_n,
    input  logic [3:0]  buttons_n,
    output logic [31:0] input_state,
    output logic [7:0]  last_scan_code,
    output logic [15:0] event_count,
    output logic [15:0] error_count
);
    logic [3:0] buttons_meta;
    logic [3:0] buttons_sync;
    logic [3:0] buttons_pressed;
    logic [DEBOUNCE_BITS-1:0] debounce_count [0:3];
    integer i;

    always_comb begin
        input_state = 32'b0;
        input_state[3:0] = buttons_pressed;
        input_state[4] = buttons_pressed[0] && buttons_pressed[1];
        input_state[5] = buttons_pressed[2] && buttons_pressed[3];
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            buttons_meta <= 4'hf;
            buttons_sync <= 4'hf;
            buttons_pressed <= 4'b0;
            last_scan_code <= 8'b0;
            event_count <= 16'b0;
            error_count <= 16'b0;
            for (i = 0; i < 4; i = i + 1)
                debounce_count[i] <= '0;
        end else begin
            buttons_meta <= buttons_n;
            buttons_sync <= buttons_meta;
            error_count <= 16'b0;

            for (i = 0; i < 4; i = i + 1) begin
                if ((!buttons_sync[i]) == buttons_pressed[i]) begin
                    debounce_count[i] <= '0;
                end else if (&debounce_count[i]) begin
                    buttons_pressed[i] <= !buttons_sync[i];
                    debounce_count[i] <= '0;
                    last_scan_code <= {
                        buttons_sync[i], 5'b0, i[1:0]
                    };
                    event_count <= event_count + 1'b1;
                end else begin
                    debounce_count[i] <= debounce_count[i] + 1'b1;
                end
            end
        end
    end
endmodule
