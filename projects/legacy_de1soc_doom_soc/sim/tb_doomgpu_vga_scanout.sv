module tb_doomgpu_vga_scanout;
    timeunit 1ns;
    timeprecision 1ps;

    localparam int SOURCE_LATENCY = 3;
    localparam int H_ACTIVE = 640;
    localparam int H_FRONT = 16;
    localparam int H_SYNC = 96;
    localparam int H_BACK = 48;
    localparam int H_TOTAL = H_ACTIVE + H_FRONT + H_SYNC + H_BACK;
    localparam int V_ACTIVE = 480;
    localparam int V_FRONT = 10;
    localparam int V_SYNC = 2;
    localparam int V_BACK = 33;
    localparam int V_TOTAL = V_ACTIVE + V_FRONT + V_SYNC + V_BACK;
    localparam int FRAME_CLOCKS = H_TOTAL * V_TOTAL;
    localparam int GAME_TOP = 40;
    localparam int GAME_BOTTOM = 440;

    logic pixel_clk;
    logic reset_n;

    logic source_request_valid;
    logic [8:0] source_request_x;
    logic [7:0] source_request_y;
    logic [15:0] source_request_address;
    logic source_response_valid;
    logic [7:0] source_response_index;

    logic palette_write_valid;
    logic [7:0] palette_write_index;
    logic [23:0] palette_write_rgb;

    logic [7:0] vga_r;
    logic [7:0] vga_g;
    logic [7:0] vga_b;
    logic vga_hsync;
    logic vga_vsync;
    logic vga_blank_n;
    logic vga_sync_n;
    logic vga_active;
    logic [9:0] scan_x;
    logic [9:0] scan_y;
    logic frame_start_pulse;
    logic vblank_pulse;
    logic scanout_underflow;

    logic [SOURCE_LATENCY-1:0] response_valid_pipeline;
    logic [8:0] response_x_pipeline [0:SOURCE_LATENCY-1];
    logic [7:0] response_y_pipeline [0:SOURCE_LATENCY-1];
    logic [15:0] response_address_pipeline [0:SOURCE_LATENCY-1];
    integer response_stage;

    always #20 pixel_clk = ~pixel_clk;

    function automatic logic [7:0] framebuffer_index(
        input logic [8:0] source_x,
        input logic [7:0] source_y
    );
        logic [10:0] index_sum;
        begin
            index_sum = source_x + (source_y * 3);
            framebuffer_index = index_sum[7:0];
        end
    endfunction

    function automatic logic [23:0] palette_color(
        input logic [7:0] palette_index
    );
        begin
            palette_color = {palette_index,
                             palette_index ^ 8'h5a,
                             ~palette_index};
        end
    endfunction

    doomgpu_vga_scanout #(
        .SOURCE_LATENCY(SOURCE_LATENCY)
    ) dut (
        .pixel_clk,
        .reset_n,
        .source_request_valid,
        .source_request_x,
        .source_request_y,
        .source_request_address,
        .source_response_valid,
        .source_response_index,
        .palette_write_valid,
        .palette_write_index,
        .palette_write_rgb,
        .vga_r,
        .vga_g,
        .vga_b,
        .vga_hsync,
        .vga_vsync,
        .vga_blank_n,
        .vga_sync_n,
        .vga_active,
        .scan_x,
        .scan_y,
        .frame_start_pulse,
        .vblank_pulse,
        .scanout_underflow
    );

    // Ordered, fixed-latency synchronous framebuffer model. Saving the
    // request coordinates alongside the response lets the scoreboard verify
    // both the request mapping and its alignment with the displayed pixel.
    always_ff @(posedge pixel_clk or negedge reset_n) begin
        if (!reset_n) begin
            response_valid_pipeline <= '0;
            for (response_stage = 0;
                 response_stage < SOURCE_LATENCY;
                 response_stage = response_stage + 1) begin
                response_x_pipeline[response_stage] <= '0;
                response_y_pipeline[response_stage] <= '0;
                response_address_pipeline[response_stage] <= '0;
            end
        end else begin
            response_valid_pipeline[0] <= source_request_valid;
            response_x_pipeline[0] <= source_request_x;
            response_y_pipeline[0] <= source_request_y;
            response_address_pipeline[0] <= source_request_address;

            for (response_stage = 1;
                 response_stage < SOURCE_LATENCY;
                 response_stage = response_stage + 1) begin
                response_valid_pipeline[response_stage] <=
                    response_valid_pipeline[response_stage-1];
                response_x_pipeline[response_stage] <=
                    response_x_pipeline[response_stage-1];
                response_y_pipeline[response_stage] <=
                    response_y_pipeline[response_stage-1];
                response_address_pipeline[response_stage] <=
                    response_address_pipeline[response_stage-1];
            end
        end
    end

    assign source_response_valid =
        response_valid_pipeline[SOURCE_LATENCY-1];
    assign source_response_index = framebuffer_index(
        response_x_pipeline[SOURCE_LATENCY-1],
        response_y_pipeline[SOURCE_LATENCY-1]
    );

    task automatic program_palette;
        integer palette_number;
        begin
            for (palette_number = 0;
                 palette_number < 256;
                 palette_number = palette_number + 1) begin
                @(negedge pixel_clk);
                palette_write_valid = 1'b1;
                palette_write_index = palette_number;
                palette_write_rgb = palette_color(palette_number);
            end
            @(negedge pixel_clk);
            palette_write_valid = 1'b0;
            palette_write_index = 8'd0;
            palette_write_rgb = 24'd0;
        end
    endtask

    task automatic check_frame(input integer frame_number);
        integer sample_number;
        integer expected_x;
        integer expected_y;
        integer expected_source_x;
        integer expected_source_y;
        integer expected_address;
        integer active_count;
        integer game_count;
        integer black_bar_count;
        integer hsync_low_count;
        integer vsync_low_count;
        integer frame_start_count;
        integer vblank_count;
        logic expected_active;
        logic expected_game;
        logic expected_hsync;
        logic expected_vsync;
        logic [7:0] expected_index;
        logic [23:0] expected_rgb;
        begin
            while (frame_start_pulse !== 1'b1)
                @(negedge pixel_clk);

            active_count = 0;
            game_count = 0;
            black_bar_count = 0;
            hsync_low_count = 0;
            vsync_low_count = 0;
            frame_start_count = 0;
            vblank_count = 0;

            for (sample_number = 0;
                 sample_number < FRAME_CLOCKS;
                 sample_number = sample_number + 1) begin
                expected_x = sample_number % H_TOTAL;
                expected_y = sample_number / H_TOTAL;
                expected_active = (expected_x < H_ACTIVE) &&
                                  (expected_y < V_ACTIVE);
                expected_game = expected_active &&
                                (expected_y >= GAME_TOP) &&
                                (expected_y < GAME_BOTTOM);
                expected_hsync = !((expected_x >= (H_ACTIVE + H_FRONT)) &&
                                   (expected_x <
                                    (H_ACTIVE + H_FRONT + H_SYNC)));
                expected_vsync = !((expected_y >= (V_ACTIVE + V_FRONT)) &&
                                   (expected_y <
                                    (V_ACTIVE + V_FRONT + V_SYNC)));

                if ((scan_x !== expected_x) || (scan_y !== expected_y))
                    $fatal(1,
                           "frame %0d timing coordinate mismatch sample=%0d got=(%0d,%0d) expected=(%0d,%0d)",
                           frame_number, sample_number, scan_x, scan_y,
                           expected_x, expected_y);
                if (vga_active !== expected_active)
                    $fatal(1, "frame %0d active mismatch at (%0d,%0d)",
                           frame_number, expected_x, expected_y);
                if (vga_blank_n !== expected_active)
                    $fatal(1, "frame %0d blank mismatch at (%0d,%0d)",
                           frame_number, expected_x, expected_y);
                if (vga_hsync !== expected_hsync)
                    $fatal(1, "frame %0d hsync mismatch at (%0d,%0d)",
                           frame_number, expected_x, expected_y);
                if (vga_vsync !== expected_vsync)
                    $fatal(1, "frame %0d vsync mismatch at (%0d,%0d)",
                           frame_number, expected_x, expected_y);
                if (vga_sync_n !== 1'b0)
                    $fatal(1, "frame %0d VGA_SYNC_N must remain low",
                           frame_number);

                if (expected_active)
                    active_count = active_count + 1;
                if (!expected_hsync)
                    hsync_low_count = hsync_low_count + 1;
                if (!expected_vsync)
                    vsync_low_count = vsync_low_count + 1;

                if (frame_start_pulse) begin
                    frame_start_count = frame_start_count + 1;
                    if ((expected_x != 0) || (expected_y != 0))
                        $fatal(1, "frame %0d misplaced frame-start pulse",
                               frame_number);
                end

                if (vblank_pulse) begin
                    vblank_count = vblank_count + 1;
                    if ((expected_x != 0) || (expected_y != V_ACTIVE))
                        $fatal(1, "frame %0d misplaced vblank pulse at (%0d,%0d)",
                               frame_number, expected_x, expected_y);
                end

                if (scanout_underflow)
                    $fatal(1, "frame %0d source underflow at (%0d,%0d)",
                           frame_number, expected_x, expected_y);

                if (expected_game) begin
                    game_count = game_count + 1;
                    expected_source_x = expected_x >> 1;
                    expected_source_y = (expected_y - GAME_TOP) >> 1;
                    expected_address = (expected_source_y * 320) +
                                       expected_source_x;
                    expected_index = framebuffer_index(expected_source_x,
                                                       expected_source_y);
                    expected_rgb = palette_color(expected_index);

                    if (!source_response_valid)
                        $fatal(1,
                               "frame %0d missing source response at VGA (%0d,%0d)",
                               frame_number, expected_x, expected_y);
                    if ((response_x_pipeline[SOURCE_LATENCY-1] !==
                         expected_source_x) ||
                        (response_y_pipeline[SOURCE_LATENCY-1] !==
                         expected_source_y))
                        $fatal(1,
                               "frame %0d source mapping mismatch at VGA (%0d,%0d)",
                               frame_number, expected_x, expected_y);
                    if (response_address_pipeline[SOURCE_LATENCY-1] !==
                        expected_address)
                        $fatal(1,
                               "frame %0d source address mismatch at VGA (%0d,%0d) got=%0d expected=%0d",
                               frame_number, expected_x, expected_y,
                               response_address_pipeline[SOURCE_LATENCY-1],
                               expected_address);
                    if (source_response_index !== expected_index)
                        $fatal(1,
                               "frame %0d index mismatch at VGA (%0d,%0d)",
                               frame_number, expected_x, expected_y);
                    if ({vga_r, vga_g, vga_b} !== expected_rgb)
                        $fatal(1,
                               "frame %0d RGB mismatch at VGA (%0d,%0d) got=%06x expected=%06x",
                               frame_number, expected_x, expected_y,
                               {vga_r, vga_g, vga_b}, expected_rgb);
                end else begin
                    if (expected_active)
                        black_bar_count = black_bar_count + 1;
                    if (source_response_valid)
                        $fatal(1,
                               "frame %0d source response leaked outside game area at (%0d,%0d)",
                               frame_number, expected_x, expected_y);
                    if ({vga_r, vga_g, vga_b} !== 24'h000000)
                        $fatal(1,
                               "frame %0d non-game pixel was not black at (%0d,%0d)",
                               frame_number, expected_x, expected_y);
                end

                @(negedge pixel_clk);
            end

            if (active_count != (H_ACTIVE * V_ACTIVE))
                $fatal(1, "frame %0d active pixel count mismatch: %0d",
                       frame_number, active_count);
            if (game_count != (H_ACTIVE * (GAME_BOTTOM - GAME_TOP)))
                $fatal(1, "frame %0d game pixel count mismatch: %0d",
                       frame_number, game_count);
            if (black_bar_count != (H_ACTIVE * 80))
                $fatal(1, "frame %0d black-bar pixel count mismatch: %0d",
                       frame_number, black_bar_count);
            if (hsync_low_count != (H_SYNC * V_TOTAL))
                $fatal(1, "frame %0d hsync width/count mismatch: %0d",
                       frame_number, hsync_low_count);
            if (vsync_low_count != (V_SYNC * H_TOTAL))
                $fatal(1, "frame %0d vsync width/count mismatch: %0d",
                       frame_number, vsync_low_count);
            if (frame_start_count != 1)
                $fatal(1, "frame %0d frame-start count mismatch: %0d",
                       frame_number, frame_start_count);
            if (vblank_count != 1)
                $fatal(1, "frame %0d vblank count mismatch: %0d",
                       frame_number, vblank_count);
        end
    endtask

    initial begin
        pixel_clk = 1'b0;
        reset_n = 1'b0;
        palette_write_valid = 1'b0;
        palette_write_index = 8'd0;
        palette_write_rgb = 24'd0;

        repeat (5) @(posedge pixel_clk);
        reset_n = 1'b1;

        // Palette initialization occurs in the first, intentionally skipped
        // frame. The following two frames are checked in their entirety.
        program_palette();
        check_frame(1);
        check_frame(2);

        $display("DOOMGPU_VGA_SCANOUT_PASS");
        $finish;
    end

    initial begin
        repeat (FRAME_CLOCKS * 5) @(posedge pixel_clk);
        $fatal(1, "timeout waiting for VGA scanout regression to finish");
    end
endmodule
