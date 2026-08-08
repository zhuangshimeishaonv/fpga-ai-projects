`timescale 1ns/1ps

/*
 * Four-lane banked tile rasterizer.
 *
 * Linear pixels are interleaved over four independent color and depth RAM
 * banks.  CLEAR writes four pixels per clock.  TRIANGLE and the Doom-style
 * RECT/COLUMN/SPAN primitives test four adjacent pixels in parallel and
 * complete one four-pixel group every four clocks (parallel edge/depth
 * products, edge/depth resolve, Z read, then write).  The pipeline keeps
 * coordinate multipliers off the RAM write critical path at 100 MHz.
 *
 * Command formats:
 *   CLEAR    0x03, 16 B: word1 = {depth16, color16}
 *   TRIANGLE 0x20, 32 B: legacy v1 triangle format
 *   RECT     0x21, 16 B: word1={y0,x0}, word2={y1,x1},
 *                         word3={depth,color}; inclusive bounds
 *   COLUMN   0x22, 16 B: same, uses x0 and y0..y1
 *   SPAN     0x23, 16 B: same, uses y0 and x0..x1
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
    input  logic [255:0] command_data,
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

    typedef enum logic [2:0] {
        S_IDLE, S_CLEAR, S_PRIMITIVE_DEPTH,
        S_PRIMITIVE_EDGE, S_PRIMITIVE_READ, S_PRIMITIVE_WRITE
    } state_t;
    state_t state;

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
    logic [15:0] write_color;
    logic [15:0] write_depth [0:3];
    integer lane;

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

    always_comb begin
        command_ready = (state == S_IDLE);
        busy = (state != S_IDLE);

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

        color_read_group = debug_read_enable
                         ? ((debug_address < PIXELS)
                            ? debug_address[16:2] : 15'b0)
                         : scanout_group_address;
        color_read_select = (debug_address < PIXELS)
                          ? debug_address[1:0] : 2'b00;
        depth_read_group = (state == S_PRIMITIVE_READ)
                         ? raster_group_address
                         : ((debug_address < PIXELS)
                            ? debug_address[16:2] : 15'b0);
        depth_read_select = (state == S_PRIMITIVE_READ)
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
        write_color = clear_color;
        for (lane = 0; lane < 4; lane = lane + 1)
            write_depth[lane] = clear_depth;

        if (state == S_CLEAR) begin
            write_enable = 4'b1111;
        end else if (state == S_PRIMITIVE_WRITE) begin
            write_group = raster_group_address;
            write_color = primitive_color;
            for (lane = 0; lane < 4; lane = lane + 1) begin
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
        end
    end

    always_ff @(posedge clk) begin
        if (write_enable[0]) begin
            color_mem0[write_group] <= write_color;
            depth_mem0[write_group] <= write_depth[0];
        end
        if (write_enable[1]) begin
            color_mem1[write_group] <= write_color;
            depth_mem1[write_group] <= write_depth[1];
        end
        if (write_enable[2]) begin
            color_mem2[write_group] <= write_color;
            depth_mem2[write_group] <= write_depth[2];
        end
        if (write_enable[3]) begin
            color_mem3[write_group] <= write_color;
            depth_mem3[write_group] <= write_depth[3];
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
        integer written_this_group;

        if (!reset_n) begin
            state <= S_IDLE;
            clear_group <= 0;
            clear_color <= 0;
            clear_depth <= 16'hffff;
            primitive_triangle <= 0;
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
            pending_inside <= 0;
            resolved_inside <= 0;
            pending_last <= 0;
            pixels_written <= 0;
            for (lane = 0; lane < 4; lane = lane + 1) begin
                pending_depth[lane] <= 0;
                resolved_depth[lane] <= 0;
            end
        end else begin
            case (state)
                S_IDLE: begin
                    if (command_valid) begin
                        if (command_opcode == OP_CLEAR &&
                            command_length_bytes == 16) begin
                            clear_color <= command_data[47:32];
                            clear_depth <= command_data[63:48];
                            clear_group <= 0;
                            pixels_written <= 0;
                            state <= S_CLEAR;
                        end else if (command_opcode == OP_TRIANGLE &&
                                     command_length_bytes == 32) begin
                            raw_min_x = min3($signed(command_data[47:32]),
                                             $signed(command_data[79:64]),
                                             $signed(command_data[111:96]));
                            raw_max_x = max3($signed(command_data[47:32]),
                                             $signed(command_data[79:64]),
                                             $signed(command_data[111:96]));
                            raw_min_y = min3($signed(command_data[63:48]),
                                             $signed(command_data[95:80]),
                                             $signed(command_data[127:112]));
                            raw_max_y = max3($signed(command_data[63:48]),
                                             $signed(command_data[95:80]),
                                             $signed(command_data[127:112]));
                            x0 <= command_data[47:32];
                            y0 <= command_data[63:48];
                            x1 <= command_data[79:64];
                            y1 <= command_data[95:80];
                            x2 <= command_data[111:96];
                            y2 <= command_data[127:112];
                            min_x <= clamp_x(raw_min_x);
                            max_x <= clamp_x(raw_max_x);
                            max_y <= clamp_y(raw_max_y);
                            clipped_min_x = clamp_x(raw_min_x);
                            current_group_x <=
                                {clipped_min_x[15:2], 2'b00};
                            current_y <= clamp_y(raw_min_y);
                            signed_area <= edge_value(
                                $signed(command_data[47:32]),
                                $signed(command_data[63:48]),
                                $signed(command_data[79:64]),
                                $signed(command_data[95:80]),
                                $signed(command_data[111:96]),
                                $signed(command_data[127:112]));
                            depth_origin <= command_data[159:128];
                            depth_dx <= command_data[191:160];
                            depth_dy <= command_data[223:192];
                            primitive_color <= command_data[239:224];
                            primitive_triangle <= 1'b1;
                            pixels_written <= 0;
                            if (raw_max_x >= 0 && raw_min_x < WIDTH &&
                                raw_max_y >= 0 && raw_min_y < HEIGHT)
                                state <= S_PRIMITIVE_DEPTH;
                        end else if ((command_opcode == OP_RECT ||
                                      command_opcode == OP_COLUMN ||
                                      command_opcode == OP_SPAN) &&
                                     command_length_bytes == 16) begin
                            command_x0 = $signed(command_data[47:32]);
                            command_y0 = $signed(command_data[63:48]);
                            command_x1 = $signed(command_data[79:64]);
                            command_y1 = $signed(command_data[95:80]);
                            if (command_opcode == OP_COLUMN)
                                command_x1 = command_x0;
                            if (command_opcode == OP_SPAN)
                                command_y1 = command_y0;
                            raw_min_x = (command_x0 < command_x1)
                                      ? command_x0 : command_x1;
                            raw_max_x = (command_x0 > command_x1)
                                      ? command_x0 : command_x1;
                            raw_min_y = (command_y0 < command_y1)
                                      ? command_y0 : command_y1;
                            raw_max_y = (command_y0 > command_y1)
                                      ? command_y0 : command_y1;
                            min_x <= clamp_x(raw_min_x);
                            max_x <= clamp_x(raw_max_x);
                            max_y <= clamp_y(raw_max_y);
                            clipped_min_x = clamp_x(raw_min_x);
                            current_group_x <=
                                {clipped_min_x[15:2], 2'b00};
                            current_y <= clamp_y(raw_min_y);
                            primitive_color <= command_data[111:96];
                            depth_origin <=
                                {$signed(command_data[127:112]), 16'b0};
                            depth_dx <= 0;
                            depth_dy <= 0;
                            primitive_triangle <= 1'b0;
                            pixels_written <= 0;
                            if (raw_max_x >= 0 && raw_min_x < WIDTH &&
                                raw_max_y >= 0 && raw_min_y < HEIGHT)
                                state <= S_PRIMITIVE_DEPTH;
                        end
                    end
                end

                S_CLEAR: begin
                    pixels_written <= pixels_written + 4;
                    if (clear_group == BANK_PIXELS - 1)
                        state <= S_IDLE;
                    else
                        clear_group <= clear_group + 1'b1;
                end

                S_PRIMITIVE_DEPTH: begin
                    /*
                     * Register all coordinate products in parallel.  The
                     * next stage performs only subtraction, small constant
                     * lane steps and comparisons.
                     */
                    depth_x_term <= current_group_x * depth_dx;
                    depth_y_term <= current_y * depth_dy;
                    edge_product_a0 <= point_dx0 * edge_dy0;
                    edge_product_b0 <= point_dy0 * edge_dx0;
                    edge_product_a1 <= point_dx1 * edge_dy1;
                    edge_product_b1 <= point_dy1 * edge_dx1;
                    edge_product_a2 <= point_dx2 * edge_dy2;
                    edge_product_b2 <= point_dy2 * edge_dx2;
                    state <= S_PRIMITIVE_EDGE;
                end

                S_PRIMITIVE_EDGE: begin
                    resolved_inside <= lane_inside;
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
                    written_this_group = write_enable[0] + write_enable[1] +
                                         write_enable[2] + write_enable[3];
                    pixels_written <= pixels_written + written_this_group;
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

                default: state <= S_IDLE;
            endcase
        end
    end

    initial begin
        if ((WIDTH % 4) != 0)
            $error("voxel_raster_core WIDTH must be divisible by four");
    end
endmodule
