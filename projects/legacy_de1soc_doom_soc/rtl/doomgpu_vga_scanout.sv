module doomgpu_vga_scanout #(
    // The source must return one response, in order, exactly this many
    // pixel-clock edges after each asserted request. A value of one models a
    // conventional synchronous single-port memory read.
    parameter int unsigned SOURCE_LATENCY = 2
) (
    input  logic        pixel_clk,
    input  logic        reset_n,

    // Synchronous indexed-framebuffer source. Coordinates and address are
    // valid only while source_request_valid is asserted. Repeated coordinates
    // are intentional: every 320x200 source pixel drives a 2x2 VGA block.
    output logic        source_request_valid,
    output logic [8:0]  source_request_x,
    output logic [7:0]  source_request_y,
    output logic [15:0] source_request_address,
    input  logic        source_response_valid,
    input  logic [7:0]  source_response_index,

    // Palette writes are synchronous to pixel_clk. Unwritten entries produce
    // black, which keeps the DAC outputs deterministic during bring-up.
    input  logic        palette_write_valid,
    input  logic [7:0]  palette_write_index,
    input  logic [23:0] palette_write_rgb,

    output logic [7:0]  vga_r,
    output logic [7:0]  vga_g,
    output logic [7:0]  vga_b,
    output logic        vga_hsync,
    output logic        vga_vsync,
    output logic        vga_blank_n,
    output logic        vga_sync_n,
    output logic        vga_active,

    // Delayed scan coordinates and one-cycle events are exported for CSR
    // accounting, frame swaps, and deterministic verification.
    output logic [9:0]  scan_x,
    output logic [9:0]  scan_y,
    output logic        frame_start_pulse,
    output logic        vblank_pulse,
    output logic        scanout_underflow
);
    timeunit 1ns;
    timeprecision 1ps;

    localparam int unsigned VGA_WIDTH = 640;
    localparam int unsigned VGA_HEIGHT = 480;
    localparam int unsigned GAME_WIDTH = 320;
    localparam int unsigned GAME_HEIGHT = 200;
    localparam int unsigned GAME_TOP = 40;
    localparam int unsigned GAME_BOTTOM = GAME_TOP + (GAME_HEIGHT * 2);
    localparam int unsigned LAST_STAGE = SOURCE_LATENCY - 1;

    logic [9:0] timing_x;
    logic [9:0] timing_y;
    logic timing_active;
    logic timing_hsync;
    logic timing_vsync;
    logic timing_frame_start;
    logic timing_vblank_start;

    logic raw_game_active;
    logic [8:0] mapped_x;
    logic [7:0] mapped_y;
    logic [16:0] mapped_address;

    logic [9:0] x_pipeline [0:SOURCE_LATENCY-1];
    logic [9:0] y_pipeline [0:SOURCE_LATENCY-1];
    logic active_pipeline [0:SOURCE_LATENCY-1];
    logic game_pipeline [0:SOURCE_LATENCY-1];
    logic hsync_pipeline [0:SOURCE_LATENCY-1];
    logic vsync_pipeline [0:SOURCE_LATENCY-1];
    logic frame_start_pipeline [0:SOURCE_LATENCY-1];
    logic vblank_start_pipeline [0:SOURCE_LATENCY-1];

    logic [23:0] palette [0:255];
    logic [255:0] palette_valid;
    logic [23:0] selected_rgb;
    integer stage;

    initial begin
        if (SOURCE_LATENCY < 1)
            $error("doomgpu_vga_scanout SOURCE_LATENCY must be at least one");
    end

    doomgpu_vga_timing timing (
        .pixel_clk,
        .reset_n,
        .x(timing_x),
        .y(timing_y),
        .active(timing_active),
        .hsync(timing_hsync),
        .vsync(timing_vsync),
        .line_start(),
        .frame_start(timing_frame_start),
        .vblank(),
        .vblank_start(timing_vblank_start)
    );

    always_comb begin
        raw_game_active = timing_active &&
                          (timing_y >= GAME_TOP) &&
                          (timing_y < GAME_BOTTOM);
        mapped_x = timing_x[9:1];
        mapped_y = timing_y[8:1] - 8'd20;
        mapped_address = {1'b0, mapped_y, 8'b0} +
                         {3'b000, mapped_y, 6'b0} +
                         {8'b0, mapped_x};

        source_request_valid = raw_game_active;
        source_request_x = raw_game_active ? mapped_x : 9'd0;
        source_request_y = raw_game_active ? mapped_y : 8'd0;
        source_request_address = raw_game_active ? mapped_address[15:0] : 16'd0;
    end

    // Delay every timing qualifier by the framebuffer's synchronous read
    // latency. RGB is selected only when the delayed game qualifier and the
    // matching response are both valid, so neither blanking nor the 40-line
    // letterbox bars can consume a stale framebuffer response.
    always_ff @(posedge pixel_clk or negedge reset_n) begin
        if (!reset_n) begin
            for (stage = 0; stage < SOURCE_LATENCY; stage = stage + 1) begin
                x_pipeline[stage] <= 10'd0;
                y_pipeline[stage] <= 10'd0;
                active_pipeline[stage] <= 1'b0;
                game_pipeline[stage] <= 1'b0;
                hsync_pipeline[stage] <= 1'b1;
                vsync_pipeline[stage] <= 1'b1;
                frame_start_pipeline[stage] <= 1'b0;
                vblank_start_pipeline[stage] <= 1'b0;
            end
        end else begin
            x_pipeline[0] <= timing_x;
            y_pipeline[0] <= timing_y;
            active_pipeline[0] <= timing_active;
            game_pipeline[0] <= raw_game_active;
            hsync_pipeline[0] <= timing_hsync;
            vsync_pipeline[0] <= timing_vsync;
            frame_start_pipeline[0] <= timing_frame_start;
            vblank_start_pipeline[0] <= timing_vblank_start;

            for (stage = 1; stage < SOURCE_LATENCY; stage = stage + 1) begin
                x_pipeline[stage] <= x_pipeline[stage-1];
                y_pipeline[stage] <= y_pipeline[stage-1];
                active_pipeline[stage] <= active_pipeline[stage-1];
                game_pipeline[stage] <= game_pipeline[stage-1];
                hsync_pipeline[stage] <= hsync_pipeline[stage-1];
                vsync_pipeline[stage] <= vsync_pipeline[stage-1];
                frame_start_pipeline[stage] <= frame_start_pipeline[stage-1];
                vblank_start_pipeline[stage] <= vblank_start_pipeline[stage-1];
            end
        end
    end

    always_ff @(posedge pixel_clk or negedge reset_n) begin
        if (!reset_n) begin
            palette_valid <= '0;
        end else if (palette_write_valid) begin
            palette[palette_write_index] <= palette_write_rgb;
            palette_valid[palette_write_index] <= 1'b1;
        end
    end

    always_comb begin
        selected_rgb = 24'h000000;
        if (game_pipeline[LAST_STAGE] && source_response_valid &&
            palette_valid[source_response_index]) begin
            selected_rgb = palette[source_response_index];
        end

        vga_r = selected_rgb[23:16];
        vga_g = selected_rgb[15:8];
        vga_b = selected_rgb[7:0];
    end

    assign scan_x = x_pipeline[LAST_STAGE];
    assign scan_y = y_pipeline[LAST_STAGE];
    assign vga_active = active_pipeline[LAST_STAGE];
    assign vga_hsync = hsync_pipeline[LAST_STAGE];
    assign vga_vsync = vsync_pipeline[LAST_STAGE];
    assign vga_blank_n = active_pipeline[LAST_STAGE];
    // The ADV7123 composite-sync input is unused; separate H/V sync is used.
    assign vga_sync_n = 1'b0;
    assign frame_start_pulse = frame_start_pipeline[LAST_STAGE];
    assign vblank_pulse = vblank_start_pipeline[LAST_STAGE];
    assign scanout_underflow = game_pipeline[LAST_STAGE] &&
                               !source_response_valid;

endmodule
