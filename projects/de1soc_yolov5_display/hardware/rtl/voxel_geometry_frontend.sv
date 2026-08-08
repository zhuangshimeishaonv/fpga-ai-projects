`timescale 1ns/1ps

/*
 * VGX5 fixed-point geometry front end.
 *
 * The unit consumes the normal command stream. Legacy commands pass through
 * unchanged. SET_MATRIX updates a signed Q8.8 3x4 object-to-camera matrix,
 * focal length and screen centre. DRAW_TRI_3D transforms three signed Q8.8
 * vertices, performs reciprocal-ROM perspective projection and emits the
 * existing flat TRIANGLE command understood by voxel_raster_core.
 *
 * SET_MATRIX (0x42, 64 bytes):
 *   data[32 + 16*i +: 16] = matrix[i], row-major, i=0..11
 *   data[239:224] = focal length Q8.8
 *   data[255:240] = centre X (integer)
 *   data[271:256] = centre Y (integer)
 *
 * DRAW_TRI_3D (0x43, 32 bytes):
 *   data[79:32]   = {z0,y0,x0}
 *   data[127:80]  = {z1,y1,x1}
 *   data[175:128] = {z2,y2,x2}
 *   data[191:176] = RGB565 colour
 */
module voxel_geometry_frontend (
    input  logic         clk,
    input  logic         reset_n,
    input  logic         in_valid,
    output logic         in_ready,
    input  logic [7:0]   in_opcode,
    input  logic [15:0]  in_length_bytes,
    input  logic [511:0] in_data,
    output logic         out_valid,
    input  logic         out_ready,
    output logic [7:0]   out_opcode,
    output logic [15:0]  out_length_bytes,
    output logic [511:0] out_data,
    output logic         busy
);
    localparam logic [7:0] OP_TRIANGLE    = 8'h20;
    localparam logic [7:0] OP_SET_MATRIX  = 8'h42;
    localparam logic [7:0] OP_DRAW_TRI_3D = 8'h43;

    typedef enum logic [3:0] {
        S_IDLE, S_SELECT_VERTEX, S_MULTIPLY, S_SUM,
        S_RECIP_WAIT, S_RECIP_READ, S_RECIP_CAPTURE,
        S_PROJECT, S_ADVANCE, S_EMIT
    } state_t;

    state_t state;
    logic signed [15:0] matrix [0:11];
    logic signed [15:0] vertex_x [0:2];
    logic signed [15:0] vertex_y [0:2];
    logic signed [15:0] vertex_z [0:2];
    logic signed [15:0] screen_x [0:2];
    logic signed [15:0] screen_y [0:2];
    logic [15:0] screen_z [0:2];
    logic [1:0] vertex_index;
    logic [15:0] triangle_color;
    logic signed [15:0] work_x;
    logic signed [15:0] work_y;
    logic signed [15:0] work_z;
    logic signed [31:0] product_x [0:2];
    logic signed [31:0] product_y [0:2];
    logic signed [31:0] product_z [0:2];
    logic signed [23:0] camera_x;
    logic signed [23:0] camera_y;
    logic signed [23:0] camera_z;
    logic signed [39:0] reciprocal_x_product;
    logic signed [39:0] reciprocal_y_product;
    logic signed [23:0] normalized_x;
    logic signed [23:0] normalized_y;
    logic [7:0] reciprocal_address;
    logic [15:0] reciprocal_value;
    logic signed [15:0] focal_length;
    logic signed [15:0] center_x;
    logic signed [15:0] center_y;

    logic [15:0] reciprocal_rom [0:255];
    integer init_index;
    integer matrix_index;
    initial begin
        reciprocal_rom[0] = 16'hffff;
        for (init_index = 1; init_index < 256; init_index = init_index + 1)
            reciprocal_rom[init_index] = 16'hffff / init_index;
    end

    always_ff @(posedge clk) begin
        reciprocal_value <= reciprocal_rom[reciprocal_address];
    end

    assign in_ready = (state == S_IDLE) && (!out_valid || out_ready);
    assign busy = (state != S_IDLE) || out_valid;

    always_ff @(posedge clk or negedge reset_n) begin : geometry_pipeline
        logic signed [32:0] sum_x;
        logic signed [32:0] sum_y;
        logic signed [32:0] sum_z;
        logic signed [39:0] projected_x;
        logic signed [39:0] projected_y;
        logic signed [23:0] depth_integer;

        if (!reset_n) begin
            state <= S_IDLE;
            out_valid <= 1'b0;
            out_opcode <= 0;
            out_length_bytes <= 0;
            out_data <= 0;
            vertex_index <= 0;
            triangle_color <= 0;
            work_x <= 0;
            work_y <= 0;
            work_z <= 0;
            camera_x <= 0;
            camera_y <= 0;
            camera_z <= 0;
            reciprocal_address <= 1;
            reciprocal_x_product <= 0;
            reciprocal_y_product <= 0;
            normalized_x <= 0;
            normalized_y <= 0;
            focal_length <= 16'sh0100;
            center_x <= 16'sd160;
            center_y <= 16'sd120;
            for (matrix_index = 0; matrix_index < 12;
                 matrix_index = matrix_index + 1)
                matrix[matrix_index] <= 0;
            matrix[0] <= 16'sh0100;
            matrix[5] <= 16'sh0100;
            matrix[10] <= 16'sh0100;
        end else begin
            if (out_valid && out_ready)
                out_valid <= 1'b0;

            case (state)
                S_IDLE: begin
                    if (in_valid && in_ready) begin
                        if (in_opcode == OP_SET_MATRIX &&
                            in_length_bytes == 16'd64) begin
                            for (matrix_index = 0; matrix_index < 12;
                                 matrix_index = matrix_index + 1)
                                matrix[matrix_index] <=
                                    in_data[32 + matrix_index * 16 +: 16];
                            focal_length <= in_data[239:224];
                            center_x <= in_data[255:240];
                            center_y <= in_data[271:256];
                        end else if (in_opcode == OP_DRAW_TRI_3D &&
                                     in_length_bytes == 16'd32) begin
                            vertex_x[0] <= in_data[47:32];
                            vertex_y[0] <= in_data[63:48];
                            vertex_z[0] <= in_data[79:64];
                            vertex_x[1] <= in_data[95:80];
                            vertex_y[1] <= in_data[111:96];
                            vertex_z[1] <= in_data[127:112];
                            vertex_x[2] <= in_data[143:128];
                            vertex_y[2] <= in_data[159:144];
                            vertex_z[2] <= in_data[175:160];
                            triangle_color <= in_data[191:176];
                            vertex_index <= 0;
                            state <= S_SELECT_VERTEX;
                        end else begin
                            out_opcode <= in_opcode;
                            out_length_bytes <= in_length_bytes;
                            out_data <= in_data;
                            out_valid <= 1'b1;
                        end
                    end
                end

                S_SELECT_VERTEX: begin
                    /*
                     * Isolate the vertex-array mux from every multiplier.
                     * This intentionally spends three registers so the
                     * whole vertex-index-to-DSP timing family disappears.
                     */
                    work_x <= vertex_x[vertex_index];
                    work_y <= vertex_y[vertex_index];
                    work_z <= vertex_z[vertex_index];
                    state <= S_MULTIPLY;
                end

                S_MULTIPLY: begin
                    /*
                     * Nine independent 16x16 products are deliberate: one
                     * vertex is transformed without a serial MAC. Products
                     * are registered before the three-input sums.
                     */
                    product_x[0] <= $signed(matrix[0]) * $signed(work_x);
                    product_x[1] <= $signed(matrix[1]) * $signed(work_y);
                    product_x[2] <= $signed(matrix[2]) * $signed(work_z);
                    product_y[0] <= $signed(matrix[4]) * $signed(work_x);
                    product_y[1] <= $signed(matrix[5]) * $signed(work_y);
                    product_y[2] <= $signed(matrix[6]) * $signed(work_z);
                    product_z[0] <= $signed(matrix[8]) * $signed(work_x);
                    product_z[1] <= $signed(matrix[9]) * $signed(work_y);
                    product_z[2] <= $signed(matrix[10]) * $signed(work_z);
                    state <= S_SUM;
                end

                S_SUM: begin
                    sum_x = $signed(product_x[0]) +
                            $signed(product_x[1]) +
                            $signed(product_x[2]) +
                            ($signed(matrix[3]) <<< 8);
                    sum_y = $signed(product_y[0]) +
                            $signed(product_y[1]) +
                            $signed(product_y[2]) +
                            ($signed(matrix[7]) <<< 8);
                    sum_z = $signed(product_z[0]) +
                            $signed(product_z[1]) +
                            $signed(product_z[2]) +
                            ($signed(matrix[11]) <<< 8);
                    camera_x <= sum_x >>> 8;
                    camera_y <= sum_y >>> 8;
                    camera_z <= sum_z >>> 8;
                    state <= S_RECIP_WAIT;
                end

                S_RECIP_WAIT: begin
                    depth_integer = camera_z >>> 8;
                    if (depth_integer < 1)
                        reciprocal_address <= 8'd1;
                    else if (depth_integer > 255)
                        reciprocal_address <= 8'd255;
                    else
                        reciprocal_address <= depth_integer[7:0];
                    state <= S_RECIP_READ;
                end

                S_RECIP_READ: begin
                    /* One cycle for the synchronous reciprocal ROM output. */
                    state <= S_RECIP_CAPTURE;
                end

                S_RECIP_CAPTURE: begin
                    reciprocal_x_product <=
                        $signed(camera_x) * $signed({1'b0, reciprocal_value});
                    reciprocal_y_product <=
                        $signed(camera_y) * $signed({1'b0, reciprocal_value});
                    state <= S_PROJECT;
                end

                S_PROJECT: begin
                    normalized_x <= reciprocal_x_product >>> 16;
                    normalized_y <= reciprocal_y_product >>> 16;
                    state <= S_ADVANCE;
                end

                S_ADVANCE: begin
                    projected_x = $signed(normalized_x) *
                                  $signed(focal_length);
                    projected_y = $signed(normalized_y) *
                                  $signed(focal_length);
                    screen_x[vertex_index] <=
                        $signed(center_x) + (projected_x >>> 16);
                    screen_y[vertex_index] <=
                        $signed(center_y) - (projected_y >>> 16);
                    if (camera_z < 0)
                        screen_z[vertex_index] <= 16'd0;
                    else if ((camera_z >>> 8) > 16'hffff)
                        screen_z[vertex_index] <= 16'hffff;
                    else
                        screen_z[vertex_index] <= camera_z[23:8];
                    if (vertex_index == 2) begin
                        state <= S_EMIT;
                    end else begin
                        vertex_index <= vertex_index + 1'b1;
                        state <= S_SELECT_VERTEX;
                    end
                end

                S_EMIT: begin
                    if (!out_valid || out_ready) begin
                        out_opcode <= OP_TRIANGLE;
                        out_length_bytes <= 16'd32;
                        out_data <= 0;
                        out_data[31:0] <= 32'h0020_0020;
                        out_data[47:32] <= screen_x[0];
                        out_data[63:48] <= screen_y[0];
                        out_data[79:64] <= screen_x[1];
                        out_data[95:80] <= screen_y[1];
                        out_data[111:96] <= screen_x[2];
                        out_data[127:112] <= screen_y[2];
                        out_data[159:128] <=
                            {screen_z[0], 16'b0};
                        out_data[191:160] <= 0;
                        out_data[223:192] <= 0;
                        out_data[239:224] <= triangle_color;
                        out_valid <= 1'b1;
                        state <= S_IDLE;
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end
endmodule
