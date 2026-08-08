`timescale 1ns/1ps

/*
 * Four-lane banked tile rasterizer.
 *
 * Linear pixels are interleaved over four independent color and depth RAM
 * banks.  CLEAR writes four pixels per clock.  TRIANGLE and the Doom-style
 * RECT/COLUMN/SPAN primitives test four adjacent pixels in parallel.  VGX4
 * issues one group every clock into a streaming edge/depth pipeline.  The
 * perspective shader is independently pipelined and accepts one covered
 * group every clock; an early-Z stage prevents hidden groups from entering
 * the texture and lighting stages.
 *
 * Command formats:
 *   CLEAR    0x03, 16 B: word1 = {depth16, color16}
 *   TRIANGLE 0x20, 32 B: legacy v1 triangle format
 *   RECT     0x21, 16 B: word1={y0,x0}, word2={y1,x1},
 *                         word3={depth,color}; inclusive bounds
 *   COLUMN   0x22, 16 B: same, uses x0 and y0..y1
 *   SPAN     0x23, 16 B: same, uses y0 and x0..x1
 *   CIRCLE   0x24, 16 B: word1={cy,cx}, word2={unused,radius},
 *                         word3={depth,color}; filled circle
 */
module voxel_raster_core #(
    parameter integer WIDTH = 160,
    parameter integer HEIGHT = 96
) (
    input  logic         clk,
    input  logic         reset_n,
    input  logic         command_valid,
    output logic         command_ready,
    input  logic [7:0]   command_opcode,
    input  logic [15:0]  command_length_bytes,
    input  logic [511:0] command_data,
    output logic         busy,
    output logic [31:0]  pixels_written,
    input  logic [16:0]  debug_address,
    input  logic         debug_read_enable,
    output logic [15:0]  debug_color,
    output logic [15:0]  debug_depth,
    input  logic [14:0]  scanout_group_address,
    output logic [63:0]  scanout_group_colors
);
    localparam integer PIXELS = WIDTH * HEIGHT;
    localparam integer GROUPS_PER_ROW = WIDTH / 4;
    localparam integer BANK_PIXELS = PIXELS / 4;
    localparam logic signed [15:0] X_MAX = WIDTH - 1;
    localparam logic signed [15:0] Y_MAX = HEIGHT - 1;

    localparam logic [7:0] OP_CLEAR    = 8'h03;
    localparam logic [7:0] OP_TRIANGLE = 8'h20;
    localparam logic [7:0] OP_RECT     = 8'h21;
    localparam logic [7:0] OP_COLUMN   = 8'h22;
    localparam logic [7:0] OP_SPAN     = 8'h23;
    localparam logic [7:0] OP_CIRCLE   = 8'h24;
    localparam logic [7:0] OP_SET_SHADER = 8'h40;
    localparam logic [7:0] OP_TEX_TRI    = 8'h41;

    typedef enum logic [4:0] {
        S_IDLE, S_DECODE, S_CLEAR, S_TRIANGLE_SETUP, S_PRIMITIVE_SETUP,
        S_PRIMITIVE_DEPTH,
        S_PRIMITIVE_EDGE, S_PRIMITIVE_READ, S_PRIMITIVE_WRITE,
        S_TEXTURE_ATTR, S_TEXTURE_RESOLVE, S_TEXTURE_SAMPLE, S_TEXTURE_DIV,
        S_TEXTURE_LIGHT, S_TEXTURE_FOG, S_TEXTURE_SHADE, S_TEXTURE_FINAL,
        S_TEXTURE_BLEND, S_TEXTURE_WRITE, S_STREAM, S_STREAM_DRAIN
    } state_t;
    state_t state;
    logic [7:0] captured_opcode;
    logic [15:0] captured_length_bytes;
    logic [511:0] captured_data;

    logic [15:0] color_mem0 [0:BANK_PIXELS-1];
    logic [15:0] color_mem1 [0:BANK_PIXELS-1];
    logic [15:0] color_mem2 [0:BANK_PIXELS-1];
    logic [15:0] color_mem3 [0:BANK_PIXELS-1];
    logic [15:0] depth_mem0 [0:BANK_PIXELS-1];
    logic [15:0] depth_mem1 [0:BANK_PIXELS-1];
    logic [15:0] depth_mem2 [0:BANK_PIXELS-1];
    logic [15:0] depth_mem3 [0:BANK_PIXELS-1];

    logic [14:0] clear_group;
    logic [15:0] clear_color;
    logic [15:0] clear_depth;

    logic primitive_triangle;
    logic primitive_circle;
    logic signed [15:0] circle_center_x, circle_center_y;
    logic signed [15:0] circle_radius;
    logic signed [15:0] x0, y0, x1, y1, x2, y2;
    logic signed [15:0] min_x, max_x, max_y;
    logic signed [15:0] current_group_x, current_y;
    logic signed [35:0] signed_area;
    logic signed [31:0] depth_origin;
    logic signed [31:0] depth_dx;
    logic signed [31:0] depth_dy;
    logic signed [63:0] depth_x_term;
    logic signed [63:0] depth_y_term;
    logic signed [35:0] edge_product_a0, edge_product_b0;
    logic signed [35:0] edge_product_a1, edge_product_b1;
    logic signed [35:0] edge_product_a2, edge_product_b2;
    logic [15:0] primitive_color;
    logic primitive_textured;

    logic [7:0] shader_texture_id;
    logic [7:0] shader_flags;
    logic [7:0] shader_alpha_ref;
    logic [7:0] shader_base_light;
    logic [15:0] shader_fog_color;
    logic [7:0] shader_fog_amount;
    logic signed [15:0] shader_light_dx;
    logic signed [15:0] shader_light_dy;

    logic signed [31:0] uow_origin, uow_dx, uow_dy;
    logic signed [31:0] vow_origin, vow_dx, vow_dy;
    logic signed [31:0] invw_origin, invw_dx, invw_dy;
    logic signed [63:0] uow_x_term, uow_y_term;
    logic signed [63:0] vow_x_term, vow_y_term;
    logic signed [63:0] invw_x_term, invw_y_term;
    logic signed [47:0] light_x_term, light_y_term;
    logic signed [63:0] lane_uow [0:3];
    logic signed [63:0] lane_vow [0:3];
    logic signed [63:0] lane_invw [0:3];
    logic signed [47:0] lane_light [0:3];
    logic [127:0] shader_uow_bus;
    logic [127:0] shader_vow_bus;
    logic [127:0] shader_invw_bus;
    logic [31:0] shader_light_bus;
    logic [63:0] shader_destination_bus;
    logic [63:0] shader_color_bus;
    logic [3:0] shader_write_mask;
    logic shader_output_valid;
    logic [127:0] shader_uow_input;
    logic [127:0] shader_vow_input;
    logic [127:0] shader_invw_input;
    logic [31:0] shader_light_input;
    logic [63:0] shader_destination_input;
    logic [15:0] pending_color [0:3];
    logic [3:0] texture_inside_reg;
    logic [15:0] texture_depth_reg [0:3];
    /*
     * Keep one write counter per pixel lane.  A single counter fed by the
     * four-bit depth-test mask placed the depth RAM output, a population
     * count, and a 17-bit incrementer on one 100 MHz path.  Per-lane
     * counters retain the exact diagnostic value while removing that
     * population-count stage from the framebuffer write path.
     */
    logic [16:0] pixel_count_lane [0:3];
    logic [18:0] pixel_count_sum;

    always_comb begin
        pixel_count_sum = {2'b0, pixel_count_lane[0]} +
                          {2'b0, pixel_count_lane[1]} +
                          {2'b0, pixel_count_lane[2]} +
                          {2'b0, pixel_count_lane[3]};
    end
    assign pixels_written = {15'd0, pixel_count_sum[16:0]};

    logic [14:0] raster_group_address;
    logic [31:0] raster_group_address_full;
    logic [3:0] pending_inside;
    logic [15:0] pending_depth [0:3];
    logic pending_last;
    logic [3:0] resolved_inside;
    logic [15:0] resolved_depth [0:3];

    logic signed [35:0] edge_base0, edge_base1, edge_base2;
    logic signed [16:0] edge_step0, edge_step1, edge_step2;
    logic signed [16:0] edge_dx0, edge_dy0;
    logic signed [16:0] edge_dx1, edge_dy1;
    logic signed [16:0] edge_dx2, edge_dy2;
    logic signed [16:0] point_dx0, point_dy0;
    logic signed [16:0] point_dx1, point_dy1;
    logic signed [16:0] point_dx2, point_dy2;
    logic signed [63:0] depth_base;
    logic signed [63:0] lane_depth [0:3];
    logic signed [35:0] lane_edge0 [0:3];
    logic signed [35:0] lane_edge1 [0:3];
    logic signed [35:0] lane_edge2 [0:3];
    logic [3:0] lane_inside;
    logic [15:0] lane_candidate_depth [0:3];
    logic signed [16:0] lane_circle_dx [0:3];
    logic signed [16:0] lane_circle_dy [0:3];
    logic signed [33:0] lane_circle_distance [0:3];
    logic signed [33:0] circle_distance_stage [0:3];
    logic signed [33:0] circle_radius_squared_reg;
    logic [3:0] circle_lane_inside;

    logic [14:0] color_read_group;
    logic [1:0] color_read_select;
    logic [1:0] color_read_select_q;
    logic [15:0] color_read_bank0, color_read_bank1;
    logic [15:0] color_read_bank2, color_read_bank3;
    logic [15:0] color_read_data;
    logic debug_read_pending;

    logic [14:0] depth_read_group;
    logic [1:0] depth_read_select;
    logic [1:0] depth_read_select_q;
    logic [15:0] depth_read_bank0, depth_read_bank1;
    logic [15:0] depth_read_bank2, depth_read_bank3;
    logic [15:0] depth_read_data;

    logic [3:0] write_enable;
    logic [14:0] write_group;
    logic [15:0] write_color [0:3];
    logic [15:0] write_depth [0:3];
    logic [3:0] commit_enable;
    logic [14:0] commit_group;
    logic [15:0] commit_color [0:3];
    logic [15:0] commit_depth [0:3];
    integer lane;
    integer stage_index;

    /*
     * VGX4 streaming front end.  Stage S1 receives the synchronous color/Z
     * RAM result for the group issued on the preceding clock.  Flat groups
     * retire through a one-entry write stage.  Textured groups carry their
     * address, early-Z mask and candidate depth alongside the six-cycle
     * shader pipeline.
     */
    logic stream_s1_valid;
    logic stream_s1_textured;
    logic stream_s1_last;
    logic stream_s1_triangle;
    logic [14:0] stream_s1_group;
    logic signed [15:0] stream_s1_x;
    logic signed [15:0] stream_s1_y;
    logic signed [35:0] stream_s1_epa0, stream_s1_epb0;
    logic signed [35:0] stream_s1_epa1, stream_s1_epb1;
    logic signed [35:0] stream_s1_epa2, stream_s1_epb2;
    logic signed [63:0] stream_s1_depth_x;
    logic signed [63:0] stream_s1_depth_y;
    logic signed [63:0] stream_s1_uow_x, stream_s1_uow_y;
    logic signed [63:0] stream_s1_vow_x, stream_s1_vow_y;
    logic signed [63:0] stream_s1_invw_x, stream_s1_invw_y;
    logic signed [47:0] stream_s1_light_x, stream_s1_light_y;
    /*
     * S0 captures coordinates and command state next to the raster walker.
     * S1 performs all DSP products from these dedicated registers while it
     * captures the matching synchronous color/Z RAM result.
     */
    logic stream_s0_valid;
    logic stream_s0_textured;
    logic stream_s0_last;
    logic stream_s0_triangle;
    logic [14:0] stream_s0_group;
    logic signed [15:0] stream_s0_x;
    logic signed [15:0] stream_s0_y;
    logic [15:0] stream_s1_destination_depth [0:3];
    logic [63:0] stream_s1_destination_color;

    logic signed [35:0] stream_edge0 [0:3];
    logic signed [35:0] stream_edge1 [0:3];
    logic signed [35:0] stream_edge2 [0:3];
    logic signed [63:0] stream_depth_value [0:3];
    logic [15:0] stream_depth16 [0:3];
    logic [3:0] stream_coverage;
    logic [3:0] stream_early_mask;
    logic [127:0] stream_shader_uow;
    logic [127:0] stream_shader_vow;
    logic [127:0] stream_shader_invw;
    logic [31:0] stream_shader_light;

    /*
     * S2 is an ALM-register boundary between edge/depth resolution and the
     * write/shader issue logic. Keeping this as ordinary registers (rather
     * than a short M10K shift register) breaks the multiplier -> coverage ->
     * early-Z -> shader-enable path and duplicates four-lane controls close
     * to their consumers.
     */
    (* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF" *)
    logic stream_s2_valid;
    logic stream_s2_textured;
    logic stream_s2_last;
    logic stream_s2_triangle;
    logic stream_s2_area_negative;
    logic stream_s2_area_nonzero;
    logic [14:0] stream_s2_group;
    /* S2 mask is geometric coverage; S3 adds the registered Z test. */
    logic [3:0] stream_s2_mask;
    logic [15:0] stream_s2_depth [0:3];
    logic [15:0] stream_s2_destination_depth [0:3];
    logic [63:0] stream_s2_destination_color;
    logic [127:0] stream_s2_uow;
    logic [127:0] stream_s2_vow;
    logic [127:0] stream_s2_invw;
    logic [31:0] stream_s2_light;
    logic signed [35:0] stream_s2_edge0 [0:3];
    logic signed [35:0] stream_s2_edge1 [0:3];
    logic signed [35:0] stream_s2_edge2 [0:3];

    (* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF" *)
    logic stream_s3_valid;
    logic stream_s3_textured;
    logic stream_s3_last;
    logic [14:0] stream_s3_group;
    logic [3:0] stream_s3_mask;
    logic [15:0] stream_s3_depth [0:3];
    logic [63:0] stream_s3_destination_color;
    logic [127:0] stream_s3_uow;
    logic [127:0] stream_s3_vow;
    logic [127:0] stream_s3_invw;
    logic [31:0] stream_s3_light;

    logic flat_write_valid;
    logic flat_write_last;
    logic [14:0] flat_write_group;
    logic [3:0] flat_write_mask;
    logic [15:0] flat_write_depth [0:3];

    (* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF" *)
    logic [7:0] tex_tag_valid;
    (* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF" *)
    logic [7:0] tex_tag_last;
    (* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF" *)
    logic [14:0] tex_tag_group [0:7];
    (* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF" *)
    logic [3:0] tex_tag_mask [0:7];
    (* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF" *)
    logic [15:0] tex_tag_depth0 [0:7];
    (* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF" *)
    logic [15:0] tex_tag_depth1 [0:7];
    (* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF" *)
    logic [15:0] tex_tag_depth2 [0:7];
    (* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF" *)
    logic [15:0] tex_tag_depth3 [0:7];
    (* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF" *)
    logic [7:0] tex_retire_valid;
    (* altera_attribute = "-name AUTO_SHIFT_REGISTER_RECOGNITION OFF" *)
    logic [7:0] tex_retire_last;
    logic tex_done_pending;
    logic stream_shader_fire;

    function automatic logic signed [35:0] edge_value(
        input logic signed [15:0] ax,
        input logic signed [15:0] ay,
        input logic signed [15:0] bx,
        input logic signed [15:0] by,
        input logic signed [15:0] px,
        input logic signed [15:0] py
    );
        logic signed [16:0] dx0, dy0, dx1, dy1;
        begin
            dx0 = px - ax;
            dy0 = py - ay;
            dx1 = bx - ax;
            dy1 = by - ay;
            edge_value = dx0 * dy1 - dy0 * dx1;
        end
    endfunction

    function automatic logic signed [15:0] min3(
        input logic signed [15:0] a,
        input logic signed [15:0] b,
        input logic signed [15:0] c
    );
        min3 = (a < b) ? ((a < c) ? a : c) :
                         ((b < c) ? b : c);
    endfunction

    function automatic logic signed [15:0] max3(
        input logic signed [15:0] a,
        input logic signed [15:0] b,
        input logic signed [15:0] c
    );
        max3 = (a > b) ? ((a > c) ? a : c) :
                         ((b > c) ? b : c);
    endfunction

    function automatic logic signed [15:0] clamp_x(
        input logic signed [15:0] value
    );
        if (value < 0)
            clamp_x = 0;
        else if (value >= WIDTH)
            clamp_x = X_MAX;
        else
            clamp_x = value;
    endfunction

    function automatic logic signed [15:0] clamp_y(
        input logic signed [15:0] value
    );
        if (value < 0)
            clamp_y = 0;
        else if (value >= HEIGHT)
            clamp_y = Y_MAX;
        else
            clamp_y = value;
    endfunction

    voxel_pixel_shader pixel_shader (
        .clk(clk),
        .reset_n(reset_n),
        .sample_enable(stream_shader_fire),
        .u_over_w(stream_s3_uow),
        .v_over_w(stream_s3_vow),
        .inv_w(stream_s3_invw),
        .destination_color(stream_s3_destination_color),
        .light_q8(stream_s3_light),
        .texture_id(shader_texture_id),
        .state_flags(shader_flags),
        .alpha_ref(shader_alpha_ref),
        .fog_color(shader_fog_color),
        .fog_amount(shader_fog_amount),
        .shaded_color(shader_color_bus),
        .shader_write(shader_write_mask),
        .output_valid(shader_output_valid)
    );

    always_comb begin : stream_resolve
        logic signed [63:0] stream_depth_base;
        logic signed [63:0] stream_uow_base;
        logic signed [63:0] stream_vow_base;
        logic signed [63:0] stream_invw_base;
        logic signed [47:0] stream_light_base;
        logic signed [35:0] stream_edge_base0;
        logic signed [35:0] stream_edge_base1;
        logic signed [35:0] stream_edge_base2;
        logic signed [47:0] stream_light_value;

        stream_depth_base = depth_origin + stream_s1_depth_x +
                            stream_s1_depth_y;
        stream_uow_base = uow_origin + stream_s1_uow_x +
                          stream_s1_uow_y;
        stream_vow_base = vow_origin + stream_s1_vow_x +
                          stream_s1_vow_y;
        stream_invw_base = invw_origin + stream_s1_invw_x +
                           stream_s1_invw_y;
        stream_light_base = {shader_base_light, 8'b0} +
                            stream_s1_light_x + stream_s1_light_y;
        stream_edge_base0 = stream_s1_epa0 - stream_s1_epb0;
        stream_edge_base1 = stream_s1_epa1 - stream_s1_epb1;
        stream_edge_base2 = stream_s1_epa2 - stream_s1_epb2;

        stream_coverage = 4'b0;
        stream_early_mask = 4'b0;
        stream_shader_uow = 0;
        stream_shader_vow = 0;
        stream_shader_invw = 0;
        stream_shader_light = 0;
        for (lane = 0; lane < 4; lane = lane + 1) begin
            stream_edge0[lane] =
                stream_edge_base0 + lane * (y1 - y0);
            stream_edge1[lane] =
                stream_edge_base1 + lane * (y2 - y1);
            stream_edge2[lane] =
                stream_edge_base2 + lane * (y0 - y2);
            stream_depth_value[lane] =
                stream_depth_base + lane * depth_dx;
            if (stream_depth_value[lane] < 0)
                stream_depth16[lane] = 16'h0000;
            else if (stream_depth_value[lane] >
                     64'sh0000_0000_ffff_ffff)
                stream_depth16[lane] = 16'hffff;
            else
                stream_depth16[lane] =
                    stream_depth_value[lane][31:16];

            stream_coverage[lane] =
                (stream_s1_x + lane >= min_x) &&
                (stream_s1_x + lane <= max_x) &&
                (stream_s1_x + lane < WIDTH);
            case (lane)
                0: stream_early_mask[lane] =
                    stream_coverage[lane] &&
                    stream_depth16[lane] < depth_read_bank0;
                1: stream_early_mask[lane] =
                    stream_coverage[lane] &&
                    stream_depth16[lane] < depth_read_bank1;
                2: stream_early_mask[lane] =
                    stream_coverage[lane] &&
                    stream_depth16[lane] < depth_read_bank2;
                default: stream_early_mask[lane] =
                    stream_coverage[lane] &&
                    stream_depth16[lane] < depth_read_bank3;
            endcase

            stream_shader_uow[lane*32 +: 32] =
                stream_uow_base + lane * uow_dx;
            stream_shader_vow[lane*32 +: 32] =
                stream_vow_base + lane * vow_dx;
            stream_shader_invw[lane*32 +: 32] =
                stream_invw_base + lane * invw_dx;
            stream_light_value =
                stream_light_base + lane * shader_light_dx;
            if (stream_light_value <= 0)
                stream_shader_light[lane*8 +: 8] = 0;
            else if (stream_light_value >= 48'sh0000_0000_ff00)
                stream_shader_light[lane*8 +: 8] = 8'hff;
            else
                stream_shader_light[lane*8 +: 8] =
                    stream_light_value[15:8];
        end
        stream_shader_fire = stream_s3_valid &&
                             stream_s3_textured &&
                             (|stream_s3_mask);
    end

    always_comb begin
        /*
         * A command is complete only after the final bank-local commit has
         * physically reached color/Z RAM.  This keeps debug/JTAG/CPU reads
         * coherent without software delay loops.
         */
        command_ready = (state == S_IDLE) && !(|commit_enable);
        busy = !command_ready;

        raster_group_address_full = current_y * GROUPS_PER_ROW +
                                    (current_group_x >>> 2);
        raster_group_address = raster_group_address_full[14:0];
        edge_base0 = edge_product_a0 - edge_product_b0;
        edge_base1 = edge_product_a1 - edge_product_b1;
        edge_base2 = edge_product_a2 - edge_product_b2;
        edge_step0 = y1 - y0;
        edge_step1 = y2 - y1;
        edge_step2 = y0 - y2;
        edge_dx0 = x1 - x0;
        edge_dy0 = y1 - y0;
        edge_dx1 = x2 - x1;
        edge_dy1 = y2 - y1;
        edge_dx2 = x0 - x2;
        edge_dy2 = y0 - y2;
        point_dx0 = current_group_x - x0;
        point_dy0 = current_y - y0;
        point_dx1 = current_group_x - x1;
        point_dy1 = current_y - y1;
        point_dx2 = current_group_x - x2;
        point_dy2 = current_y - y2;
        depth_base = depth_origin + depth_x_term + depth_y_term;
        for (lane = 0; lane < 4; lane = lane + 1) begin
            lane_edge0[lane] = edge_base0 + lane * edge_step0;
            lane_edge1[lane] = edge_base1 + lane * edge_step1;
            lane_edge2[lane] = edge_base2 + lane * edge_step2;
            lane_depth[lane] = depth_base + lane * depth_dx;
            lane_circle_dx[lane] =
                current_group_x + lane - circle_center_x;
            lane_circle_dy[lane] = current_y - circle_center_y;
            lane_circle_distance[lane] =
                lane_circle_dx[lane] * lane_circle_dx[lane] +
                lane_circle_dy[lane] * lane_circle_dy[lane];
            if (lane_depth[lane] < 0)
                lane_candidate_depth[lane] = 16'h0000;
            else if (lane_depth[lane] > 64'sh0000_0000_ffff_ffff)
                lane_candidate_depth[lane] = 16'hffff;
            else
                lane_candidate_depth[lane] = lane_depth[lane][31:16];

            lane_inside[lane] =
                (current_group_x + lane >= min_x) &&
                (current_group_x + lane <= max_x) &&
                (current_group_x + lane < WIDTH);
            circle_lane_inside[lane] =
                (current_group_x + lane >= min_x) &&
                (current_group_x + lane <= max_x) &&
                (current_group_x + lane < WIDTH) &&
                (circle_distance_stage[lane] <=
                 circle_radius_squared_reg);
            lane_uow[lane] = uow_origin + uow_x_term + uow_y_term +
                             lane * uow_dx;
            lane_vow[lane] = vow_origin + vow_x_term + vow_y_term +
                             lane * vow_dx;
            lane_invw[lane] = invw_origin + invw_x_term + invw_y_term +
                              lane * invw_dx;
            lane_light[lane] = {shader_base_light, 8'b0} +
                               light_x_term + light_y_term +
                               lane * shader_light_dx;
            shader_uow_bus[lane*32 +: 32] = lane_uow[lane][31:0];
            shader_vow_bus[lane*32 +: 32] = lane_vow[lane][31:0];
            shader_invw_bus[lane*32 +: 32] = lane_invw[lane][31:0];
            if (lane_light[lane] <= 0)
                shader_light_bus[lane*8 +: 8] = 0;
            else if (lane_light[lane] >= 48'sh0000_0000_ff00)
                shader_light_bus[lane*8 +: 8] = 8'hff;
            else
                shader_light_bus[lane*8 +: 8] = lane_light[lane][15:8];
            if (primitive_triangle) begin
                if (signed_area < 0)
                    lane_inside[lane] = lane_inside[lane] &&
                        (signed_area != 0) &&
                        (lane_edge0[lane] <= 0) &&
                        (lane_edge1[lane] <= 0) &&
                        (lane_edge2[lane] <= 0);
                else
                    lane_inside[lane] = lane_inside[lane] &&
                        (signed_area != 0) &&
                        (lane_edge0[lane] >= 0) &&
                        (lane_edge1[lane] >= 0) &&
                        (lane_edge2[lane] >= 0);
            end
        end
        shader_destination_bus = {
            color_read_bank3, color_read_bank2,
            color_read_bank1, color_read_bank0
        };

        color_read_group = ((state == S_STREAM) ||
                            (state == S_TEXTURE_ATTR) ||
                            (state == S_TEXTURE_RESOLVE) ||
                            (state == S_TEXTURE_SAMPLE))
                         ? raster_group_address
                         : debug_read_enable
                         ? ((debug_address < PIXELS)
                            ? debug_address[16:2] : 15'b0)
                         : scanout_group_address;
        color_read_select = (debug_address < PIXELS)
                          ? debug_address[1:0] : 2'b00;
        depth_read_group = ((state == S_STREAM) ||
                            (state == S_PRIMITIVE_READ) ||
                            (state == S_TEXTURE_ATTR) ||
                            (state == S_TEXTURE_RESOLVE) ||
                            (state == S_TEXTURE_SAMPLE) ||
                            (state == S_TEXTURE_LIGHT) ||
                            (state == S_TEXTURE_FOG) ||
                            (state == S_TEXTURE_SHADE) ||
                            (state == S_TEXTURE_FINAL) ||
                            (state == S_TEXTURE_BLEND))
                         ? raster_group_address
                         : ((debug_address < PIXELS)
                            ? debug_address[16:2] : 15'b0);
        depth_read_select = ((state == S_STREAM) ||
                             (state == S_PRIMITIVE_READ) ||
                             (state == S_TEXTURE_ATTR) ||
                             (state == S_TEXTURE_RESOLVE) ||
                             (state == S_TEXTURE_SAMPLE) ||
                             (state == S_TEXTURE_LIGHT) ||
                             (state == S_TEXTURE_FOG) ||
                             (state == S_TEXTURE_SHADE) ||
                             (state == S_TEXTURE_FINAL) ||
                             (state == S_TEXTURE_BLEND))
                           ? 2'b00 : debug_address[1:0];

        case (color_read_select_q)
            2'd0: color_read_data = color_read_bank0;
            2'd1: color_read_data = color_read_bank1;
            2'd2: color_read_data = color_read_bank2;
            default: color_read_data = color_read_bank3;
        endcase
        case (depth_read_select_q)
            2'd0: depth_read_data = depth_read_bank0;
            2'd1: depth_read_data = depth_read_bank1;
            2'd2: depth_read_data = depth_read_bank2;
            default: depth_read_data = depth_read_bank3;
        endcase

        write_enable = 4'b0;
        write_group = clear_group;
        for (lane = 0; lane < 4; lane = lane + 1) begin
            write_color[lane] = clear_color;
            write_depth[lane] = clear_depth;
        end

        if (state == S_CLEAR) begin
            write_enable = 4'b1111;
        end else if (flat_write_valid) begin
            write_group = flat_write_group;
            write_enable = flat_write_mask;
            for (lane = 0; lane < 4; lane = lane + 1) begin
                write_color[lane] = primitive_color;
                write_depth[lane] = flat_write_depth[lane];
            end
        end else if (tex_tag_valid[7] && shader_output_valid) begin
            write_group = tex_tag_group[7];
            write_enable = tex_tag_mask[7] & shader_write_mask;
            write_color[0] = shader_color_bus[15:0];
            write_color[1] = shader_color_bus[31:16];
            write_color[2] = shader_color_bus[47:32];
            write_color[3] = shader_color_bus[63:48];
            write_depth[0] = tex_tag_depth0[7];
            write_depth[1] = tex_tag_depth1[7];
            write_depth[2] = tex_tag_depth2[7];
            write_depth[3] = tex_tag_depth3[7];
        end else if (state == S_PRIMITIVE_WRITE) begin
            write_group = raster_group_address;
            for (lane = 0; lane < 4; lane = lane + 1) begin
                write_color[lane] = primitive_color;
                write_depth[lane] = pending_depth[lane];
                case (lane)
                    0: write_enable[lane] = pending_inside[lane] &&
                                             pending_depth[lane] <
                                             depth_read_bank0;
                    1: write_enable[lane] = pending_inside[lane] &&
                                             pending_depth[lane] <
                                             depth_read_bank1;
                    2: write_enable[lane] = pending_inside[lane] &&
                                             pending_depth[lane] <
                                             depth_read_bank2;
                    3: write_enable[lane] = pending_inside[lane] &&
                                             pending_depth[lane] <
                                             depth_read_bank3;
                endcase
            end
        end else if (state == S_TEXTURE_WRITE) begin
            write_group = raster_group_address;
            for (lane = 0; lane < 4; lane = lane + 1) begin
                write_color[lane] = pending_color[lane];
                write_depth[lane] = pending_depth[lane];
                case (lane)
                    0: write_enable[lane] = pending_inside[lane] &&
                                             shader_write_mask[lane] &&
                                             pending_depth[lane] <
                                             depth_read_bank0;
                    1: write_enable[lane] = pending_inside[lane] &&
                                             shader_write_mask[lane] &&
                                             pending_depth[lane] <
                                             depth_read_bank1;
                    2: write_enable[lane] = pending_inside[lane] &&
                                             shader_write_mask[lane] &&
                                             pending_depth[lane] <
                                             depth_read_bank2;
                    3: write_enable[lane] = pending_inside[lane] &&
                                             shader_write_mask[lane] &&
                                             pending_depth[lane] <
                                             depth_read_bank3;
                endcase
            end
        end
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            commit_enable <= 0;
            commit_group <= 0;
            color_read_bank0 <= 0;
            color_read_bank1 <= 0;
            color_read_bank2 <= 0;
            color_read_bank3 <= 0;
            color_read_select_q <= 0;
            depth_read_bank0 <= 0;
            depth_read_bank1 <= 0;
            depth_read_bank2 <= 0;
            depth_read_bank3 <= 0;
            depth_read_select_q <= 0;
            debug_read_pending <= 0;
            debug_color <= 0;
            debug_depth <= 0;
            for (lane = 0; lane < 4; lane = lane + 1) begin
                commit_color[lane] <= 0;
                commit_depth[lane] <= 0;
            end
        end else begin
            /*
             * Bank-local commit stage: keep one group/clock throughput while
             * terminating central shader/primitive routing in registers that
             * the fitter can place beside the four distributed M10K banks.
             */
            if (commit_enable[0]) begin
                color_mem0[commit_group] <= commit_color[0];
                depth_mem0[commit_group] <= commit_depth[0];
            end
            if (commit_enable[1]) begin
                color_mem1[commit_group] <= commit_color[1];
                depth_mem1[commit_group] <= commit_depth[1];
            end
            if (commit_enable[2]) begin
                color_mem2[commit_group] <= commit_color[2];
                depth_mem2[commit_group] <= commit_depth[2];
            end
            if (commit_enable[3]) begin
                color_mem3[commit_group] <= commit_color[3];
                depth_mem3[commit_group] <= commit_depth[3];
            end

            commit_enable <= write_enable;
            commit_group <= write_group;
            for (lane = 0; lane < 4; lane = lane + 1) begin
                commit_color[lane] <= write_color[lane];
                commit_depth[lane] <= write_depth[lane];
            end

            color_read_bank0 <= color_mem0[color_read_group];
            color_read_bank1 <= color_mem1[color_read_group];
            color_read_bank2 <= color_mem2[color_read_group];
            color_read_bank3 <= color_mem3[color_read_group];
            color_read_select_q <= color_read_select;

            depth_read_bank0 <= depth_mem0[depth_read_group];
            depth_read_bank1 <= depth_mem1[depth_read_group];
            depth_read_bank2 <= depth_mem2[depth_read_group];
            depth_read_bank3 <= depth_mem3[depth_read_group];
            depth_read_select_q <= depth_read_select;

            debug_read_pending <= debug_read_enable;
            if (debug_read_pending) begin
                debug_color <= color_read_data;
                debug_depth <= depth_read_data;
            end
        end
    end

    always_comb scanout_group_colors = {
        color_read_bank3, color_read_bank2,
        color_read_bank1, color_read_bank0
    };

    always_ff @(posedge clk or negedge reset_n) begin : control
        logic signed [15:0] raw_min_x, raw_max_x;
        logic signed [15:0] raw_min_y, raw_max_y;
        logic signed [15:0] command_x0, command_x1;
        logic signed [15:0] command_y0, command_y1;
        logic signed [15:0] clipped_min_x;
        if (!reset_n) begin
            state <= S_IDLE;
            captured_opcode <= 0;
            captured_length_bytes <= 0;
            captured_data <= 0;
            clear_group <= 0;
            clear_color <= 0;
            clear_depth <= 16'hffff;
            primitive_triangle <= 0;
            primitive_circle <= 0;
            primitive_textured <= 0;
            shader_texture_id <= 0;
            shader_flags <= 0;
            shader_alpha_ref <= 8'h80;
            shader_base_light <= 8'hff;
            shader_fog_color <= 0;
            shader_fog_amount <= 0;
            shader_light_dx <= 0;
            shader_light_dy <= 0;
            circle_center_x <= 0;
            circle_center_y <= 0;
            circle_radius_squared_reg <= 0;
            x0 <= 0; y0 <= 0; x1 <= 0; y1 <= 0; x2 <= 0; y2 <= 0;
            min_x <= 0; max_x <= 0; max_y <= 0;
            current_group_x <= 0;
            current_y <= 0;
            signed_area <= 0;
            depth_origin <= 0;
            depth_dx <= 0;
            depth_dy <= 0;
            depth_x_term <= 0;
            depth_y_term <= 0;
            edge_product_a0 <= 0; edge_product_b0 <= 0;
            edge_product_a1 <= 0; edge_product_b1 <= 0;
            edge_product_a2 <= 0; edge_product_b2 <= 0;
            primitive_color <= 0;
            uow_origin <= 0; uow_dx <= 0; uow_dy <= 0;
            vow_origin <= 0; vow_dx <= 0; vow_dy <= 0;
            invw_origin <= 0; invw_dx <= 0; invw_dy <= 0;
            uow_x_term <= 0; uow_y_term <= 0;
            vow_x_term <= 0; vow_y_term <= 0;
            invw_x_term <= 0; invw_y_term <= 0;
            light_x_term <= 0; light_y_term <= 0;
            pending_inside <= 0;
            resolved_inside <= 0;
            shader_uow_input <= 0;
            shader_vow_input <= 0;
            shader_invw_input <= 0;
            shader_light_input <= 0;
            shader_destination_input <= 0;
            texture_inside_reg <= 0;
            for (lane = 0; lane < 4; lane = lane + 1)
                texture_depth_reg[lane] <= 0;
            pending_last <= 0;
            for (lane = 0; lane < 4; lane = lane + 1)
                pixel_count_lane[lane] <= 0;
            for (lane = 0; lane < 4; lane = lane + 1) begin
                pending_depth[lane] <= 0;
                resolved_depth[lane] <= 0;
                pending_color[lane] <= 0;
                circle_distance_stage[lane] <= 0;
                flat_write_depth[lane] <= 0;
                stream_s1_destination_depth[lane] <= 0;
                stream_s2_depth[lane] <= 0;
                stream_s2_destination_depth[lane] <= 0;
                stream_s3_depth[lane] <= 0;
                stream_s2_edge0[lane] <= 0;
                stream_s2_edge1[lane] <= 0;
                stream_s2_edge2[lane] <= 0;
            end
            stream_s0_valid <= 1'b0;
            stream_s0_textured <= 1'b0;
            stream_s0_last <= 1'b0;
            stream_s0_triangle <= 1'b0;
            stream_s0_group <= 0;
            stream_s0_x <= 0;
            stream_s0_y <= 0;
            stream_s1_valid <= 1'b0;
            stream_s1_textured <= 1'b0;
            stream_s1_last <= 1'b0;
            stream_s1_triangle <= 1'b0;
            stream_s1_group <= 0;
            stream_s1_x <= 0;
            stream_s1_y <= 0;
            stream_s1_epa0 <= 0; stream_s1_epb0 <= 0;
            stream_s1_epa1 <= 0; stream_s1_epb1 <= 0;
            stream_s1_epa2 <= 0; stream_s1_epb2 <= 0;
            stream_s1_depth_x <= 0; stream_s1_depth_y <= 0;
            stream_s1_uow_x <= 0; stream_s1_uow_y <= 0;
            stream_s1_vow_x <= 0; stream_s1_vow_y <= 0;
            stream_s1_invw_x <= 0; stream_s1_invw_y <= 0;
            stream_s1_light_x <= 0; stream_s1_light_y <= 0;
            stream_s1_destination_color <= 0;
            stream_s2_valid <= 1'b0;
            stream_s2_textured <= 1'b0;
            stream_s2_last <= 1'b0;
            stream_s2_triangle <= 1'b0;
            stream_s2_area_negative <= 1'b0;
            stream_s2_area_nonzero <= 1'b0;
            stream_s2_group <= 0;
            stream_s2_mask <= 0;
            stream_s2_destination_color <= 0;
            stream_s2_uow <= 0;
            stream_s2_vow <= 0;
            stream_s2_invw <= 0;
            stream_s2_light <= 0;
            stream_s3_valid <= 1'b0;
            stream_s3_textured <= 1'b0;
            stream_s3_last <= 1'b0;
            stream_s3_group <= 0;
            stream_s3_mask <= 0;
            stream_s3_destination_color <= 0;
            stream_s3_uow <= 0;
            stream_s3_vow <= 0;
            stream_s3_invw <= 0;
            stream_s3_light <= 0;
            flat_write_valid <= 1'b0;
            flat_write_last <= 1'b0;
            flat_write_group <= 0;
            flat_write_mask <= 0;
            tex_tag_valid <= 0;
            tex_tag_last <= 0;
            tex_retire_valid <= 0;
            tex_retire_last <= 0;
            tex_done_pending <= 1'b0;
            for (stage_index = 0; stage_index < 8;
                 stage_index = stage_index + 1) begin
                tex_tag_group[stage_index] <= 0;
                tex_tag_mask[stage_index] <= 0;
                tex_tag_depth0[stage_index] <= 0;
                tex_tag_depth1[stage_index] <= 0;
                tex_tag_depth2[stage_index] <= 0;
                tex_tag_depth3[stage_index] <= 0;
            end
        end else begin
            /*
             * S0 isolates the raster walker from every DSP input. S1
             * captures the products and the matching synchronous RAM read.
             * S2 resolves attributes/coverage, and S3 performs registered Z.
             */
            stream_s0_valid <= 1'b0;
            stream_s1_valid <= stream_s0_valid;
            stream_s1_textured <= stream_s0_textured;
            stream_s1_triangle <= stream_s0_triangle;
            stream_s1_group <= stream_s0_group;
            stream_s1_x <= stream_s0_x;
            stream_s1_y <= stream_s0_y;
            stream_s1_last <= stream_s0_last;
            stream_s1_epa0 <=
                (stream_s0_x - x0) * (y1 - y0);
            stream_s1_epb0 <=
                (stream_s0_y - y0) * (x1 - x0);
            stream_s1_epa1 <=
                (stream_s0_x - x1) * (y2 - y1);
            stream_s1_epb1 <=
                (stream_s0_y - y1) * (x2 - x1);
            stream_s1_epa2 <=
                (stream_s0_x - x2) * (y0 - y2);
            stream_s1_epb2 <=
                (stream_s0_y - y2) * (x0 - x2);
            stream_s1_depth_x <= stream_s0_x * depth_dx;
            stream_s1_depth_y <= stream_s0_y * depth_dy;
            stream_s1_uow_x <= stream_s0_x * uow_dx;
            stream_s1_uow_y <= stream_s0_y * uow_dy;
            stream_s1_vow_x <= stream_s0_x * vow_dx;
            stream_s1_vow_y <= stream_s0_y * vow_dy;
            stream_s1_invw_x <= stream_s0_x * invw_dx;
            stream_s1_invw_y <= stream_s0_y * invw_dy;
            stream_s1_light_x <= stream_s0_x * shader_light_dx;
            stream_s1_light_y <= stream_s0_y * shader_light_dy;
            stream_s1_destination_color <= shader_destination_bus;
            stream_s1_destination_depth[0] <= depth_read_bank0;
            stream_s1_destination_depth[1] <= depth_read_bank1;
            stream_s1_destination_depth[2] <= depth_read_bank2;
            stream_s1_destination_depth[3] <= depth_read_bank3;

            stream_s2_valid <= stream_s1_valid;
            stream_s2_textured <= stream_s1_textured;
            stream_s2_last <= stream_s1_last;
            stream_s2_triangle <= stream_s1_triangle;
            stream_s2_area_negative <= signed_area < 0;
            stream_s2_area_nonzero <= signed_area != 0;
            stream_s2_group <= stream_s1_group;
            stream_s2_mask <= stream_coverage;
            stream_s2_destination_color <=
                stream_s1_destination_color;
            stream_s2_uow <= stream_shader_uow;
            stream_s2_vow <= stream_shader_vow;
            stream_s2_invw <= stream_shader_invw;
            stream_s2_light <= stream_shader_light;
            for (lane = 0; lane < 4; lane = lane + 1) begin
                stream_s2_depth[lane] <= stream_depth16[lane];
                stream_s2_edge0[lane] <= stream_edge0[lane];
                stream_s2_edge1[lane] <= stream_edge1[lane];
                stream_s2_edge2[lane] <= stream_edge2[lane];
                stream_s2_destination_depth[lane] <=
                    stream_s1_destination_depth[lane];
            end

            stream_s3_valid <= stream_s2_valid;
            stream_s3_textured <= stream_s2_textured;
            stream_s3_last <= stream_s2_last;
            stream_s3_group <= stream_s2_group;
            stream_s3_destination_color <=
                stream_s2_destination_color;
            stream_s3_uow <= stream_s2_uow;
            stream_s3_vow <= stream_s2_vow;
            stream_s3_invw <= stream_s2_invw;
            stream_s3_light <= stream_s2_light;
            for (lane = 0; lane < 4; lane = lane + 1) begin
                stream_s3_depth[lane] <= stream_s2_depth[lane];
                if (!stream_s2_triangle)
                    stream_s3_mask[lane] <=
                        stream_s2_mask[lane] &&
                        stream_s2_depth[lane] <
                        stream_s2_destination_depth[lane];
                else if (stream_s2_area_negative)
                    stream_s3_mask[lane] <=
                        stream_s2_mask[lane] &&
                        stream_s2_area_nonzero &&
                        (stream_s2_edge0[lane] <= 0) &&
                        (stream_s2_edge1[lane] <= 0) &&
                        (stream_s2_edge2[lane] <= 0) &&
                        stream_s2_depth[lane] <
                        stream_s2_destination_depth[lane];
                else
                    stream_s3_mask[lane] <=
                        stream_s2_mask[lane] &&
                        stream_s2_area_nonzero &&
                        (stream_s2_edge0[lane] >= 0) &&
                        (stream_s2_edge1[lane] >= 0) &&
                        (stream_s2_edge2[lane] >= 0) &&
                        stream_s2_depth[lane] <
                        stream_s2_destination_depth[lane];
            end

            flat_write_valid <= stream_s3_valid &&
                                !stream_s3_textured;
            flat_write_last <= stream_s3_last;
            flat_write_group <= stream_s3_group;
            flat_write_mask <= stream_s3_mask;
            for (lane = 0; lane < 4; lane = lane + 1)
                flat_write_depth[lane] <= stream_s3_depth[lane];

            tex_tag_valid[0] <= stream_shader_fire;
            tex_tag_last[0] <= stream_s3_last;
            tex_tag_group[0] <= stream_s3_group;
            tex_tag_mask[0] <= stream_s3_mask;
            tex_tag_depth0[0] <= stream_s3_depth[0];
            tex_tag_depth1[0] <= stream_s3_depth[1];
            tex_tag_depth2[0] <= stream_s3_depth[2];
            tex_tag_depth3[0] <= stream_s3_depth[3];
            tex_retire_valid[0] <= stream_s3_valid &&
                                   stream_s3_textured;
            tex_retire_last[0] <= stream_s3_last;
            for (stage_index = 1; stage_index < 8;
                 stage_index = stage_index + 1) begin
                tex_tag_valid[stage_index] <=
                    tex_tag_valid[stage_index - 1];
                tex_tag_last[stage_index] <=
                    tex_tag_last[stage_index - 1];
                tex_tag_group[stage_index] <=
                    tex_tag_group[stage_index - 1];
                tex_tag_mask[stage_index] <=
                    tex_tag_mask[stage_index - 1];
                tex_tag_depth0[stage_index] <=
                    tex_tag_depth0[stage_index - 1];
                tex_tag_depth1[stage_index] <=
                    tex_tag_depth1[stage_index - 1];
                tex_tag_depth2[stage_index] <=
                    tex_tag_depth2[stage_index - 1];
                tex_tag_depth3[stage_index] <=
                    tex_tag_depth3[stage_index - 1];
                tex_retire_valid[stage_index] <=
                    tex_retire_valid[stage_index - 1];
                tex_retire_last[stage_index] <=
                    tex_retire_last[stage_index - 1];
            end
            tex_done_pending <= tex_retire_valid[7] &&
                                tex_retire_last[7];

            /*
             * Count bank-local commits, not pre-commit write predicates.
             * This is both more accurate and keeps synchronous RAM outputs
             * and the central write mux out of the diagnostic-counter path.
             */
            for (lane = 0; lane < 4; lane = lane + 1)
                if (commit_enable[lane])
                    pixel_count_lane[lane] <=
                        pixel_count_lane[lane] + 1'b1;

            if ((flat_write_valid && flat_write_last) ||
                tex_done_pending)
                state <= S_IDLE;

            case (state)
                S_IDLE: begin
                    if (command_valid && command_ready) begin
                        captured_opcode <= command_opcode;
                        captured_length_bytes <= command_length_bytes;
                        captured_data <= command_data;
                        state <= S_DECODE;
                    end
                end

                S_DECODE: begin
                    /*
                     * A full command register isolates the command FIFO and
                     * opcode fanout from raster state, counters and setup
                     * arithmetic.  The extra decode clock is off the pixel
                     * throughput path and intentionally spends registers to
                     * improve Fmax.
                     */
                    state <= S_IDLE;
                    if (captured_opcode == OP_SET_SHADER &&
                        captured_length_bytes == 16) begin
                        shader_texture_id <= captured_data[39:32];
                        shader_flags <= captured_data[47:40];
                        shader_alpha_ref <= captured_data[55:48];
                        shader_base_light <= captured_data[63:56];
                        shader_fog_color <= captured_data[79:64];
                        shader_fog_amount <= captured_data[87:80];
                        shader_light_dx <= captured_data[111:96];
                        shader_light_dy <= captured_data[127:112];
                    end else if (captured_opcode == OP_CLEAR &&
                        captured_length_bytes == 16) begin
                            clear_color <= captured_data[47:32];
                            clear_depth <= captured_data[63:48];
                            clear_group <= 0;
                            for (lane = 0; lane < 4; lane = lane + 1)
                                pixel_count_lane[lane] <= 0;
                            state <= S_CLEAR;
                        end else if (captured_opcode == OP_TRIANGLE &&
                                     captured_length_bytes == 32) begin
                            x0 <= captured_data[47:32];
                            y0 <= captured_data[63:48];
                            x1 <= captured_data[79:64];
                            y1 <= captured_data[95:80];
                            x2 <= captured_data[111:96];
                            y2 <= captured_data[127:112];
                            depth_origin <= captured_data[159:128];
                            depth_dx <= captured_data[191:160];
                            depth_dy <= captured_data[223:192];
                            primitive_color <= captured_data[239:224];
                            primitive_triangle <= 1'b1;
                            primitive_circle <= 1'b0;
                            primitive_textured <= 1'b0;
                            for (lane = 0; lane < 4; lane = lane + 1)
                                pixel_count_lane[lane] <= 0;
                            state <= S_TRIANGLE_SETUP;
                        end else if ((captured_opcode == OP_RECT ||
                                      captured_opcode == OP_COLUMN ||
                                      captured_opcode == OP_SPAN) &&
                                     captured_length_bytes == 16) begin
                            x0 <= captured_data[47:32];
                            y0 <= captured_data[63:48];
                            x1 <= (captured_opcode == OP_COLUMN)
                                ? captured_data[47:32] : captured_data[79:64];
                            y1 <= (captured_opcode == OP_SPAN)
                                ? captured_data[63:48] : captured_data[95:80];
                            primitive_color <= captured_data[111:96];
                            depth_origin <=
                                {$signed(captured_data[127:112]), 16'b0};
                            depth_dx <= 0;
                            depth_dy <= 0;
                            primitive_triangle <= 1'b0;
                            primitive_circle <= 1'b0;
                            primitive_textured <= 1'b0;
                            for (lane = 0; lane < 4; lane = lane + 1)
                                pixel_count_lane[lane] <= 0;
                            state <= S_PRIMITIVE_SETUP;
                        end else if (captured_opcode == OP_CIRCLE &&
                                     captured_length_bytes == 16) begin
                            circle_center_x <= captured_data[47:32];
                            circle_center_y <= captured_data[63:48];
                            circle_radius <= captured_data[79:64];
                            circle_radius_squared_reg <=
                                $signed(captured_data[79:64]) *
                                $signed(captured_data[79:64]);
                            x0 <= $signed(captured_data[47:32]) -
                                  $signed(captured_data[79:64]);
                            x1 <= $signed(captured_data[47:32]) +
                                  $signed(captured_data[79:64]);
                            y0 <= $signed(captured_data[63:48]) -
                                  $signed(captured_data[79:64]);
                            y1 <= $signed(captured_data[63:48]) +
                                  $signed(captured_data[79:64]);
                            primitive_color <= captured_data[111:96];
                            depth_origin <=
                                {$signed(captured_data[127:112]), 16'b0};
                            depth_dx <= 0;
                            depth_dy <= 0;
                            primitive_triangle <= 1'b0;
                            primitive_circle <= 1'b1;
                            primitive_textured <= 1'b0;
                            for (lane = 0; lane < 4; lane = lane + 1)
                                pixel_count_lane[lane] <= 0;
                            state <= S_PRIMITIVE_SETUP;
                        end else if (captured_opcode == OP_TEX_TRI &&
                                     captured_length_bytes == 64) begin
                            x0 <= captured_data[47:32];
                            y0 <= captured_data[63:48];
                            x1 <= captured_data[79:64];
                            y1 <= captured_data[95:80];
                            x2 <= captured_data[111:96];
                            y2 <= captured_data[127:112];
                            depth_origin <= captured_data[159:128];
                            depth_dx <= captured_data[191:160];
                            depth_dy <= captured_data[223:192];
                            uow_origin <= captured_data[255:224];
                            uow_dx <= captured_data[287:256];
                            uow_dy <= captured_data[319:288];
                            vow_origin <= captured_data[351:320];
                            vow_dx <= captured_data[383:352];
                            vow_dy <= captured_data[415:384];
                            invw_origin <= captured_data[447:416];
                            invw_dx <= captured_data[479:448];
                            invw_dy <= captured_data[511:480];
                            primitive_triangle <= 1'b1;
                            primitive_circle <= 1'b0;
                            primitive_textured <= 1'b1;
                            for (lane = 0; lane < 4; lane = lane + 1)
                                pixel_count_lane[lane] <= 0;
                            state <= S_TRIANGLE_SETUP;
                        end
                    end

                S_TRIANGLE_SETUP: begin
                    raw_min_x = min3(x0, x1, x2);
                    raw_max_x = max3(x0, x1, x2);
                    raw_min_y = min3(y0, y1, y2);
                    raw_max_y = max3(y0, y1, y2);
                    min_x <= clamp_x(raw_min_x);
                    max_x <= clamp_x(raw_max_x);
                    max_y <= clamp_y(raw_max_y);
                    clipped_min_x = clamp_x(raw_min_x);
                    current_group_x <=
                        {clipped_min_x[15:2], 2'b00};
                    current_y <= clamp_y(raw_min_y);
                    signed_area <= edge_value(x0, y0, x1, y1, x2, y2);
                    if (raw_max_x >= 0 && raw_min_x < WIDTH &&
                        raw_max_y >= 0 && raw_min_y < HEIGHT)
                        state <= S_STREAM;
                    else
                        state <= S_IDLE;
                end

                S_PRIMITIVE_SETUP: begin
                    raw_min_x = (x0 < x1) ? x0 : x1;
                    raw_max_x = (x0 > x1) ? x0 : x1;
                    raw_min_y = (y0 < y1) ? y0 : y1;
                    raw_max_y = (y0 > y1) ? y0 : y1;
                    min_x <= clamp_x(raw_min_x);
                    max_x <= clamp_x(raw_max_x);
                    max_y <= clamp_y(raw_max_y);
                    clipped_min_x = clamp_x(raw_min_x);
                    current_group_x <=
                        {clipped_min_x[15:2], 2'b00};
                    current_y <= clamp_y(raw_min_y);
                    if ((!primitive_circle || circle_radius >= 0) &&
                        raw_max_x >= 0 && raw_min_x < WIDTH &&
                        raw_max_y >= 0 && raw_min_y < HEIGHT)
                        state <= primitive_circle
                               ? S_PRIMITIVE_DEPTH : S_STREAM;
                    else
                        state <= S_IDLE;
                end

                S_STREAM: begin
                    /*
                     * One group is issued every clock into S0. The RAM
                     * address is issued on the same edge; S1 captures its
                     * result while computing the matching DSP products.
                     */
                    stream_s0_valid <= 1'b1;
                    stream_s0_textured <= primitive_textured;
                    stream_s0_triangle <= primitive_triangle;
                    stream_s0_group <= raster_group_address;
                    stream_s0_x <= current_group_x;
                    stream_s0_y <= current_y;
                    stream_s0_last <=
                        (current_group_x + 4 > max_x) &&
                        (current_y == max_y);

                    if ((current_group_x + 4 > max_x) &&
                        (current_y == max_y)) begin
                        state <= S_STREAM_DRAIN;
                    end else if (current_group_x + 4 > max_x) begin
                        current_group_x <= {min_x[15:2], 2'b00};
                        current_y <= current_y + 1'b1;
                    end else begin
                        current_group_x <= current_group_x + 16'sd4;
                    end
                end

                S_STREAM_DRAIN: begin
                    /* Common retirement logic above returns to S_IDLE. */
                end

                S_CLEAR: begin
                    if (clear_group == BANK_PIXELS - 1)
                        state <= S_IDLE;
                    else
                        clear_group <= clear_group + 1'b1;
                end

                S_PRIMITIVE_DEPTH: begin
                    /*
                     * Only circles use this legacy staged path; triangles,
                     * rectangles, columns and spans use VGX4 streaming.
                     * A circle has constant command depth, so spending DSP
                     * and a current_y multiplier here only creates timing
                     * pressure without changing the result.
                     */
                    depth_x_term <= 0;
                    depth_y_term <= 0;
                    edge_product_a0 <= 0;
                    edge_product_b0 <= 0;
                    edge_product_a1 <= 0;
                    edge_product_b1 <= 0;
                    edge_product_a2 <= 0;
                    edge_product_b2 <= 0;
                    for (lane = 0; lane < 4; lane = lane + 1)
                        circle_distance_stage[lane] <=
                            lane_circle_distance[lane];
                    state <= S_PRIMITIVE_EDGE;
                end

                S_PRIMITIVE_EDGE: begin
                    resolved_inside <= circle_lane_inside;
                    for (lane = 0; lane < 4; lane = lane + 1)
                        resolved_depth[lane] <=
                            lane_candidate_depth[lane];
                    state <= S_PRIMITIVE_READ;
                end

                S_PRIMITIVE_READ: begin
                    pending_inside <= resolved_inside;
                    for (lane = 0; lane < 4; lane = lane + 1)
                        pending_depth[lane] <= resolved_depth[lane];
                    pending_last <=
                        (current_group_x + 4 > max_x) &&
                        (current_y == max_y);
                    state <= S_PRIMITIVE_WRITE;
                end

                S_PRIMITIVE_WRITE: begin
                    if (pending_last) begin
                        state <= S_IDLE;
                    end else begin
                        if (current_group_x + 4 > max_x) begin
                            current_group_x <= {min_x[15:2], 2'b00};
                            current_y <= current_y + 1'b1;
                        end else begin
                            current_group_x <= current_group_x + 16'sd4;
                        end
                        state <= S_PRIMITIVE_DEPTH;
                    end
                end

                S_TEXTURE_ATTR: begin
                    depth_x_term <= current_group_x * depth_dx;
                    depth_y_term <= 0;
                    uow_x_term <= current_group_x * uow_dx;
                    uow_y_term <= 0;
                    vow_x_term <= current_group_x * vow_dx;
                    vow_y_term <= 0;
                    invw_x_term <= current_group_x * invw_dx;
                    invw_y_term <= 0;
                    light_x_term <= current_group_x * shader_light_dx;
                    light_y_term <= 0;
                    edge_product_a0 <= point_dx0 * edge_dy0;
                    edge_product_b0 <= point_dy0 * edge_dx0;
                    edge_product_a1 <= point_dx1 * edge_dy1;
                    edge_product_b1 <= point_dy1 * edge_dx1;
                    edge_product_a2 <= point_dx2 * edge_dy2;
                    edge_product_b2 <= point_dy2 * edge_dx2;
                    state <= S_TEXTURE_RESOLVE;
                end

                S_TEXTURE_RESOLVE: begin
                    shader_uow_input <= shader_uow_bus;
                    shader_vow_input <= shader_vow_bus;
                    shader_invw_input <= shader_invw_bus;
                    shader_light_input <= shader_light_bus;
                    shader_destination_input <= shader_destination_bus;
                    texture_inside_reg <= lane_inside;
                    for (lane = 0; lane < 4; lane = lane + 1)
                        texture_depth_reg[lane] <=
                            lane_candidate_depth[lane];
                    state <= S_TEXTURE_SAMPLE;
                end

                S_TEXTURE_SAMPLE:
                    state <= S_TEXTURE_DIV;

                S_TEXTURE_DIV:
                    state <= S_TEXTURE_LIGHT;

                S_TEXTURE_LIGHT:
                    state <= S_TEXTURE_FOG;

                S_TEXTURE_FOG:
                    state <= S_TEXTURE_SHADE;

                S_TEXTURE_SHADE:
                    state <= S_TEXTURE_FINAL;

                S_TEXTURE_FINAL:
                    state <= S_TEXTURE_BLEND;

                S_TEXTURE_BLEND: begin
                    pending_inside <= texture_inside_reg &
                                      shader_write_mask;
                    for (lane = 0; lane < 4; lane = lane + 1) begin
                        pending_depth[lane] <= texture_depth_reg[lane];
                        pending_color[lane] <=
                            shader_color_bus[lane*16 +: 16];
                    end
                    pending_last <=
                        (current_group_x + 4 > max_x) &&
                        (current_y == max_y);
                    state <= S_TEXTURE_WRITE;
                end

                S_TEXTURE_WRITE: begin
                    if (pending_last) begin
                        state <= S_IDLE;
                    end else begin
                        if (current_group_x + 4 > max_x) begin
                            current_group_x <= {min_x[15:2], 2'b00};
                            current_y <= current_y + 1'b1;
                        end else begin
                            current_group_x <= current_group_x + 16'sd4;
                        end
                        state <= S_TEXTURE_ATTR;
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    initial begin
        if ((WIDTH % 4) != 0)
            $error("voxel_raster_core WIDTH must be divisible by four");
    end
endmodule
