module doomgpu_raster_core #(
    parameter int unsigned FRAME_WIDTH = 320,
    parameter int unsigned FRAME_HEIGHT = 200,
    parameter int unsigned ADDR_WIDTH = $clog2(FRAME_WIDTH * FRAME_HEIGHT)
) (
    input  logic                  clk,
    input  logic                  reset_n,
    input  logic                  clear,

    input  logic                  command_valid,
    output logic                  command_ready,
    input  logic [511:0]          command_data,

    output logic                  pixel_valid,
    input  logic                  pixel_ready,
    output logic [ADDR_WIDTH-1:0] pixel_address,
    output logic [7:0]            pixel_data,
    output logic                  pixel_buffer_select,

    output logic                  completion_valid,
    input  logic                  completion_ready,
    output logic [31:0]           completion_fence,
    output logic [31:0]           completion_pixels,
    output logic [7:0]            completion_error,
    output logic                  completion_irq,
    output logic                  busy,
    output logic                  halted
);
    timeunit 1ns;
    timeprecision 1ps;

    import doomgpu_pkg::*;

    localparam logic [15:0] FRAME_WIDTH_U16 = 16'(FRAME_WIDTH);
    localparam logic [15:0] FRAME_HEIGHT_U16 = 16'(FRAME_HEIGHT);
    localparam logic [16:0] FRAME_WIDTH_U17 = 17'(FRAME_WIDTH);
    localparam logic [16:0] FRAME_HEIGHT_U17 = 17'(FRAME_HEIGHT);
    localparam logic [31:0] FRAME_PIXELS_U32 = 32'(FRAME_WIDTH * FRAME_HEIGHT);

    localparam logic [15:0] USED_NOP_OR_FENCE = 16'h0003;
    localparam logic [15:0] USED_CLEAR        = 16'h1003;
    localparam logic [15:0] USED_FILL_RECT    = 16'h1033;

    typedef enum logic [2:0] {
        STATE_IDLE,
        STATE_CLEAR,
        STATE_RECT,
        STATE_COMPLETE,
        STATE_HALTED
    } state_t;

    state_t state;
    logic [15:0] start_x;
    logic [15:0] current_x;
    logic [15:0] current_y;
    logic [15:0] end_x;
    logic [15:0] end_y;
    logic [7:0] draw_color;
    logic active_buffer_select;
    logic [31:0] pixels_written;

    logic [31:0] header_word;
    logic [31:0] fence_word;
    logic [31:0] xy_word;
    logic [31:0] wh_word;
    logic [31:0] aux0_word;
    logic [7:0] command_flags;
    logic [16:0] unclipped_end_x;
    logic [16:0] unclipped_end_y;
    logic [31:0] pixel_address_wide;

    initial begin
        if ((FRAME_WIDTH == 0) || (FRAME_HEIGHT == 0) ||
            (FRAME_WIDTH > 16'hffff) || (FRAME_HEIGHT > 16'hffff))
            $error("doomgpu_raster_core frame dimensions must be 1..65535");
        if ((1 << ADDR_WIDTH) < (FRAME_WIDTH * FRAME_HEIGHT))
            $error("doomgpu_raster_core ADDR_WIDTH is too small");
    end

    assign header_word = cmd_word(command_data, 0);
    assign fence_word = cmd_word(command_data, 1);
    assign xy_word = cmd_word(command_data, 4);
    assign wh_word = cmd_word(command_data, 5);
    assign aux0_word = cmd_word(command_data, 12);
    assign command_flags = header_word[15:8];
    assign unclipped_end_x = {1'b0, packed_x(xy_word)} +
                             {1'b0, packed_x(wh_word)};
    assign unclipped_end_y = {1'b0, packed_y(xy_word)} +
                             {1'b0, packed_y(wh_word)};

    assign command_ready = (state == STATE_IDLE);
    assign busy = (state == STATE_CLEAR) || (state == STATE_RECT);
    assign halted = (state == STATE_HALTED);
    assign pixel_valid = (state == STATE_CLEAR) || (state == STATE_RECT);
    assign pixel_address_wide = (32'(current_y) * FRAME_WIDTH) + 32'(current_x);
    assign pixel_address = pixel_address_wide[ADDR_WIDTH-1:0];
    assign pixel_data = draw_color;
    assign pixel_buffer_select = active_buffer_select;
    assign completion_valid = (state == STATE_COMPLETE);

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state <= STATE_IDLE;
            start_x <= '0;
            current_x <= '0;
            current_y <= '0;
            end_x <= '0;
            end_y <= '0;
            draw_color <= '0;
            active_buffer_select <= 1'b0;
            pixels_written <= '0;
            completion_fence <= '0;
            completion_pixels <= '0;
            completion_error <= ERR_NONE;
            completion_irq <= 1'b0;
        end else if (clear) begin
            state <= STATE_IDLE;
            start_x <= '0;
            current_x <= '0;
            current_y <= '0;
            end_x <= '0;
            end_y <= '0;
            draw_color <= '0;
            active_buffer_select <= 1'b0;
            pixels_written <= '0;
            completion_fence <= '0;
            completion_pixels <= '0;
            completion_error <= ERR_NONE;
            completion_irq <= 1'b0;
        end else begin
            unique case (state)
                STATE_IDLE: begin
                    pixels_written <= '0;
                    completion_pixels <= '0;
                    completion_error <= ERR_NONE;
                    completion_irq <= 1'b0;

                    if (command_valid && command_ready) begin
                        completion_fence <= fence_word;
                        active_buffer_select <= 1'b0;

                        if (header_word[31:16] != 16'h0000) begin
                            completion_error <= ERR_BAD_RESERVED;
                            state <= STATE_COMPLETE;
                        end else begin
                            unique case (doomgpu_opcode_t'(header_word[7:0]))
                                OP_NOP,
                                OP_FENCE: begin
                                    if ((command_flags &
                                         ~CMD_FLAG_IRQ_ON_COMPLETE) != 8'h00) begin
                                        completion_error <= ERR_BAD_FLAGS;
                                    end else if (unused_command_words_nonzero(
                                                     command_data,
                                                     USED_NOP_OR_FENCE)) begin
                                        completion_error <= ERR_BAD_RESERVED;
                                    end else begin
                                        completion_irq <= command_flags[2];
                                    end
                                    state <= STATE_COMPLETE;
                                end

                                OP_CLEAR: begin
                                    if ((command_flags &
                                         ~(CMD_FLAG_DST_BACK_BUFFER |
                                           CMD_FLAG_IRQ_ON_COMPLETE)) != 8'h00) begin
                                        completion_error <= ERR_BAD_FLAGS;
                                        state <= STATE_COMPLETE;
                                    end else if (unused_command_words_nonzero(
                                                     command_data,
                                                     USED_CLEAR) ||
                                                (aux0_word[31:8] != 24'h0)) begin
                                        completion_error <= ERR_BAD_RESERVED;
                                        state <= STATE_COMPLETE;
                                    end else begin
                                        active_buffer_select <= command_flags[0];
                                        completion_irq <= command_flags[2];
                                        start_x <= 16'd0;
                                        current_x <= 16'd0;
                                        current_y <= 16'd0;
                                        end_x <= FRAME_WIDTH_U16;
                                        end_y <= FRAME_HEIGHT_U16;
                                        draw_color <= aux0_word[7:0];
                                        state <= STATE_CLEAR;
                                    end
                                end

                                OP_FILL_RECT: begin
                                    if ((command_flags &
                                         ~(CMD_FLAG_DST_BACK_BUFFER |
                                           CMD_FLAG_IRQ_ON_COMPLETE)) != 8'h00) begin
                                        completion_error <= ERR_BAD_FLAGS;
                                        state <= STATE_COMPLETE;
                                    end else if (unused_command_words_nonzero(
                                                     command_data,
                                                     USED_FILL_RECT) ||
                                                (aux0_word[31:8] != 24'h0)) begin
                                        completion_error <= ERR_BAD_RESERVED;
                                        state <= STATE_COMPLETE;
                                    end else if ((packed_x(wh_word) == 0) ||
                                                 (packed_y(wh_word) == 0) ||
                                                 (packed_x(xy_word) >= FRAME_WIDTH_U16) ||
                                                 (packed_y(xy_word) >= FRAME_HEIGHT_U16)) begin
                                        completion_error <= ERR_BAD_DIMENSION;
                                        state <= STATE_COMPLETE;
                                    end else begin
                                        active_buffer_select <= command_flags[0];
                                        completion_irq <= command_flags[2];
                                        draw_color <= aux0_word[7:0];
                                        start_x <= packed_x(xy_word);
                                        current_x <= packed_x(xy_word);
                                        current_y <= packed_y(xy_word);
                                        end_x <= (unclipped_end_x > FRAME_WIDTH_U17) ?
                                                 FRAME_WIDTH_U16 :
                                                 unclipped_end_x[15:0];
                                        end_y <= (unclipped_end_y > FRAME_HEIGHT_U17) ?
                                                 FRAME_HEIGHT_U16 :
                                                 unclipped_end_y[15:0];
                                        state <= STATE_RECT;
                                    end
                                end

                                default: begin
                                    completion_error <= ERR_BAD_OPCODE;
                                    state <= STATE_COMPLETE;
                                end
                            endcase
                        end
                    end
                end

                STATE_CLEAR,
                STATE_RECT: begin
                    if (pixel_valid && pixel_ready) begin
                        pixels_written <= pixels_written + 1'b1;

                        if ((current_x + 1'b1) >= end_x) begin
                            current_x <= start_x;
                            if ((current_y + 1'b1) >= end_y) begin
                                completion_pixels <= pixels_written + 1'b1;
                                state <= STATE_COMPLETE;
                            end else begin
                                current_y <= current_y + 1'b1;
                            end
                        end else begin
                            current_x <= current_x + 1'b1;
                        end
                    end
                end

                STATE_COMPLETE: begin
                    if (completion_valid && completion_ready) begin
                        if (completion_error == ERR_NONE)
                            state <= STATE_IDLE;
                        else
                            state <= STATE_HALTED;
                    end
                end

                STATE_HALTED: begin
                    state <= STATE_HALTED;
                end

                default: state <= STATE_HALTED;
            endcase
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge clk) begin
        if (reset_n && !clear) begin
            if (pixel_valid) begin
                assert ((current_x < FRAME_WIDTH_U16) &&
                        (current_y < FRAME_HEIGHT_U16))
                    else $fatal(1, "raster generated an out-of-range coordinate");
                assert (pixel_address_wide < FRAME_PIXELS_U32)
                    else $fatal(1, "raster generated an out-of-range address");
            end
            if (halted)
                assert (!command_ready && !busy && !completion_valid)
                    else $fatal(1, "halted raster exposed an active handshake");
        end
    end
`endif
endmodule
