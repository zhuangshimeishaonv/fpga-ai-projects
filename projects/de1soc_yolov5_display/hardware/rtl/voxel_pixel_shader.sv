`timescale 1ns/1ps

/*
 * Performance-oriented four-lane fixed-function pixel shader.
 *
 * The sampler reconstructs the integer texel coordinate directly from
 * u/w, v/w and 1/w.  For a 16x16 texture, finding floor(u) only needs
 * sixteen parallel threshold comparisons:
 *
 *     floor(u) = max(k) where (u/w) >= k * (1/w)
 *
 * This is perspective-correct nearest sampling without a general divider.
 * It is deliberately matched to Minecraft-style 16x16 texels and avoids a
 * long divider or reciprocal pipeline in the pixel-rate path.
 *
 * State flags:
 *   bit 0  alpha test (discard alpha < alpha_ref)
 *   bit 1  source-over alpha blend
 *   bit 2  depth fog
 */
module voxel_pixel_shader (
    input  logic         clk,
    input  logic         reset_n,
    input  logic         sample_enable,
    input  logic [127:0] u_over_w,
    input  logic [127:0] v_over_w,
    input  logic [127:0] inv_w,
    input  logic [63:0]  destination_color,
    input  logic [31:0]  light_q8,
    input  logic [7:0]   texture_id,
    input  logic [7:0]   state_flags,
    input  logic [7:0]   alpha_ref,
    input  logic [15:0]  fog_color,
    input  logic [7:0]   fog_amount,
    output logic [63:0]  shaded_color,
    output logic [3:0]   shader_write,
    output logic         output_valid
);
    integer lane;

    /*
     * The four-bit restoring quotient is split 1+1+2 across registers.
     * Keeping only one compare/subtract in each of the first two stages
     * closes the 100 MHz Cyclone V path while retaining four-pixel
     * parallelism.
     */
    function automatic logic [66:0] perspective_high(
        input logic signed [31:0] attribute_over_w,
        input logic signed [31:0] reciprocal_w
    );
        logic high_bit;
        logic signed [32:0] remainder;
        logic signed [32:0] divisor;
        begin
            high_bit = 0;
            remainder = 0;
            divisor = 0;
            if (reciprocal_w > 0 && attribute_over_w > 0) begin
                remainder = attribute_over_w;
                divisor = reciprocal_w;
                if (remainder >= (divisor <<< 3)) begin
                    remainder = remainder - (divisor <<< 3);
                    high_bit = 1'b1;
                end
            end
            perspective_high = {high_bit, divisor, remainder};
        end
    endfunction

    function automatic logic [67:0] perspective_mid(
        input logic signed [32:0] remainder_in,
        input logic signed [32:0] divisor,
        input logic high_bit
    );
        logic signed [32:0] remainder;
        logic [1:0] high_bits;
        begin
            remainder = remainder_in;
            high_bits = {high_bit, 1'b0};
            if (divisor > 0 && remainder >= (divisor <<< 2)) begin
                remainder = remainder - (divisor <<< 2);
                high_bits[0] = 1'b1;
            end
            perspective_mid = {high_bits, divisor, remainder};
        end
    endfunction

    function automatic logic [3:0] perspective_low(
        input logic signed [32:0] remainder_in,
        input logic signed [32:0] divisor,
        input logic [1:0] high_bits
    );
        logic signed [32:0] remainder;
        logic [3:0] result;
        begin
            remainder = remainder_in;
            result = {high_bits, 2'b00};
            if (divisor > 0) begin
                if (remainder >= (divisor <<< 1)) begin
                    remainder = remainder - (divisor <<< 1);
                    result[1] = 1'b1;
                end
                if (remainder >= divisor)
                    result[0] = 1'b1;
            end
            perspective_low = result;
        end
    endfunction

    function automatic logic [23:0] sample_rgba(
        input logic [7:0] tex,
        input logic [3:0] u,
        input logic [3:0] v
    );
        logic [7:0] noise;
        logic [15:0] color;
        logic [7:0] alpha;
        begin
            noise = {u, v} ^ {v[2:0], u, v[3]};
            color = 16'hf81f;
            alpha = 8'hff;
            case (tex[3:0])
                4'd0: begin /* grass top */
                    color = (noise[2:0] < 2) ? 16'h4c65 :
                            (noise[3:1] > 5) ? 16'h6d48 : 16'h5ce6;
                end
                4'd1: begin /* dirt */
                    color = noise[2] ? 16'h8308 : 16'h7287;
                end
                4'd2: begin /* stone */
                    color = (noise[3:1] == 0) ? 16'h6b4d :
                            noise[2] ? 16'h8410 : 16'h7bef;
                end
                4'd3: begin /* sand */
                    color = noise[2] ? 16'hbd6e : 16'hde71;
                end
                4'd4: begin /* oak planks */
                    color = (v[1:0] == 0) ? 16'h7aa6 :
                            (u[3:1] == 0) ? 16'h9ba9 : 16'h8b28;
                end
                4'd5: begin /* log side */
                    color = (u[1:0] == 0) ? 16'h62c3 : 16'h83a4;
                end
                4'd6: begin /* leaves with cutout */
                    color = noise[2] ? 16'h2b45 : 16'h3be6;
                    if ((noise[3:0] == 0) || (noise[3:0] == 15))
                        alpha = 0;
                end
                4'd7: begin /* water */
                    color = ((u + v) & 4'h4) ? 16'h249f : 16'h1c3d;
                    alpha = 8'd152;
                end
                4'd8: begin /* snow */
                    color = noise[1] ? 16'hef7d : 16'hffff;
                end
                4'd9: begin /* coal ore */
                    color = (noise[3:1] < 2) ? 16'h2104 : 16'h738e;
                end
                4'd10: begin /* cobblestone */
                    color = ((u[2:0] == 0) || (v[2:0] == 0))
                          ? 16'h528a : (noise[2] ? 16'h8410 : 16'h6b6d);
                end
                4'd11: begin /* glass */
                    color = (u == 0 || v == 0 || u == 15 || v == 15)
                          ? 16'hbfff : 16'h7e7f;
                    alpha = (u == 0 || v == 0 || u == 15 || v == 15)
                          ? 8'd190 : 8'd52;
                end
                4'd12: begin /* brick */
                    color = ((v[2:0] == 0) ||
                             (u[2:0] == (v[3] ? 0 : 4)))
                          ? 16'hb596 : 16'ha249;
                end
                4'd13: begin /* bedrock */
                    color = noise[2] ? 16'h3186 : 16'h18c3;
                end
                4'd14: begin /* torch/emissive */
                    color = (u[2] ^ v[2]) ? 16'hffe0 : 16'hfd20;
                end
                default: begin /* grass side: green fringe over dirt */
                    if (v < (4 + noise[1:0]))
                        color = noise[2] ? 16'h5ce6 : 16'h4c65;
                    else
                        color = noise[2] ? 16'h8308 : 16'h7287;
                end
            endcase
            sample_rgba = {alpha, color};
        end
    endfunction

    function automatic logic [7:0] sample_alpha(
        input logic [3:0] tex,
        input logic [3:0] u,
        input logic [3:0] v
    );
        logic [7:0] noise;
        begin
            noise = {u, v} ^ {v[2:0], u, v[3]};
            sample_alpha = 8'hff;
            case (tex)
                4'd6:
                    if ((noise[3:0] == 0) || (noise[3:0] == 15))
                        sample_alpha = 0;
                4'd7:
                    sample_alpha = 8'd152;
                4'd11:
                    sample_alpha =
                        (u == 0 || v == 0 || u == 15 || v == 15)
                        ? 8'd190 : 8'd52;
                default:
                    sample_alpha = 8'hff;
            endcase
        end
    endfunction

    function automatic logic [15:0] light_rgb565(
        input logic [15:0] color,
        input logic [7:0] amount
    );
        logic [9:0] r_product;
        logic [9:0] g_product;
        logic [9:0] b_product;
        begin
            if (amount[7:4] == 4'hf) begin
                light_rgb565 = color;
            end else begin
                r_product = mul6x4({1'b0, color[15:11]}, amount[7:4]);
                g_product = mul6x4(color[10:5], amount[7:4]);
                b_product = mul6x4({1'b0, color[4:0]}, amount[7:4]);
                light_rgb565 = {
                    r_product[8:4], g_product[9:4], b_product[8:4]
                };
            end
        end
    endfunction

    /*
     * Explicit shift/add multiply keeps small RGB operations in ALMs.  DSPs
     * are reserved for the wider coordinate and attribute interpolators.
     */
    function automatic logic [9:0] mul6x4(
        input logic [5:0] value,
        input logic [3:0] factor
    );
        logic [9:0] product;
        begin
            product = 0;
            if (factor[0]) product = product + value;
            if (factor[1]) product = product + (value << 1);
            if (factor[2]) product = product + (value << 2);
            if (factor[3]) product = product + (value << 3);
            mul6x4 = product;
        end
    endfunction

    function automatic logic [15:0] blend_rgb565(
        input logic [15:0] source,
        input logic [15:0] destination,
        input logic [7:0] alpha
    );
        logic [10:0] r_mix;
        logic [10:0] g_mix;
        logic [10:0] b_mix;
        logic [3:0] source_weight;
        logic [3:0] destination_weight;
        begin
            source_weight = alpha[7:4];
            if (source_weight == 0) begin
                blend_rgb565 = destination;
            end else begin
                destination_weight = 4'd0 - source_weight;
                r_mix = mul6x4({1'b0, source[15:11]}, source_weight) +
                        mul6x4({1'b0, destination[15:11]},
                               destination_weight) + 8;
                g_mix = mul6x4(source[10:5], source_weight) +
                        mul6x4(destination[10:5],
                               destination_weight) + 8;
                b_mix = mul6x4({1'b0, source[4:0]}, source_weight) +
                        mul6x4({1'b0, destination[4:0]},
                               destination_weight) + 8;
                blend_rgb565 = {
                    r_mix[8:4], g_mix[9:4], b_mix[8:4]
                };
            end
        end
    endfunction

    /*
     * High-throughput isolation stages.  Inputs are captured every clock,
     * without a clock-enable, so the raster Early-Z result only drives the
     * single input_valid register rather than the entire divider bank.
     * Likewise the registered result stage isolates blend logic from the
     * raster color/Z RAM write ports.
     */
    logic input_valid;
    logic [127:0] input_u_over_w;
    logic [127:0] input_v_over_w;
    logic [127:0] input_inv_w;
    logic [63:0] input_destination_color;
    logic [31:0] input_light_q8;
    logic [7:0] input_texture_id;
    logic [7:0] input_state_flags;
    logic [7:0] input_alpha_ref;
    logic [15:0] input_fog_color;
    logic [7:0] input_fog_amount;

    logic signed [32:0] div_stage_u_rem [0:3];
    logic signed [32:0] div_stage_v_rem [0:3];
    logic signed [32:0] div_stage_u_den [0:3];
    logic signed [32:0] div_stage_v_den [0:3];
    logic div_stage_u_high [0:3];
    logic div_stage_v_high [0:3];
    logic [7:0] div_stage_light [0:3];
    logic [15:0] div_stage_destination [0:3];
    logic [7:0] div_stage_texture;
    logic [7:0] div_stage_flags;
    logic [7:0] div_stage_alpha_ref;
    logic [15:0] div_stage_fog_color;
    logic [7:0] div_stage_fog_amount;

    logic signed [32:0] mid_stage_u_rem [0:3];
    logic signed [32:0] mid_stage_v_rem [0:3];
    logic signed [32:0] mid_stage_u_den [0:3];
    logic signed [32:0] mid_stage_v_den [0:3];
    logic [1:0] mid_stage_u_high [0:3];
    logic [1:0] mid_stage_v_high [0:3];
    logic [7:0] mid_stage_light [0:3];
    logic [15:0] mid_stage_destination [0:3];
    logic [7:0] mid_stage_texture;
    logic [7:0] mid_stage_flags;
    logic [7:0] mid_stage_alpha_ref;
    logic [15:0] mid_stage_fog_color;
    logic [7:0] mid_stage_fog_amount;

    logic [3:0] coord_stage_u [0:3];
    logic [3:0] coord_stage_v [0:3];
    logic [7:0] coord_stage_light [0:3];
    logic [15:0] coord_stage_destination [0:3];
    logic [7:0] coord_stage_texture;
    logic [7:0] coord_stage_flags;
    logic [7:0] coord_stage_alpha_ref;
    logic [15:0] coord_stage_fog_color;
    logic [7:0] coord_stage_fog_amount;

    logic [15:0] texture_rom_color [0:3];
    logic [7:0] sample_stage_alpha [0:3];
    logic [7:0] sample_stage_light [0:3];
    logic [15:0] sample_stage_destination [0:3];
    logic [7:0] sample_stage_flags;
    logic [7:0] sample_stage_alpha_ref;
    logic [15:0] sample_stage_fog_color;
    logic [7:0] sample_stage_fog_amount;
    logic sample_stage_emissive;

    logic [15:0] light_stage_color [0:3];
    logic [7:0] light_stage_alpha [0:3];
    logic [15:0] light_stage_destination [0:3];
    logic [7:0] light_stage_flags;
    logic [7:0] light_stage_alpha_ref;
    logic [15:0] light_stage_fog_color;
    logic [7:0] light_stage_fog_amount;

    logic [15:0] fog_stage_color [0:3];
    logic [7:0] fog_stage_alpha [0:3];
    logic [15:0] fog_stage_destination [0:3];
    logic [7:0] fog_stage_flags;
    logic [7:0] fog_stage_alpha_ref;
    logic result_valid;
    logic [15:0] result_color [0:3];
    logic [3:0] result_write;
    logic div_valid;
    logic mid_valid;
    logic coord_valid;
    logic sample_valid;
    logic light_valid;
    logic fog_valid;

    genvar texture_lane;
    generate
        for (texture_lane = 0; texture_lane < 4;
             texture_lane = texture_lane + 1) begin : texture_rom_lanes
            voxel_texture_rom texture_rom (
                .clk(clk),
                .address({coord_stage_texture[3:0],
                          coord_stage_v[texture_lane],
                          coord_stage_u[texture_lane]}),
                .color(texture_rom_color[texture_lane])
            );
        end
    endgenerate

    always_ff @(posedge clk or negedge reset_n) begin : shader_pipeline
        logic [66:0] high_result;
        logic [67:0] mid_result;
        if (!reset_n) begin
            input_valid <= 1'b0;
            input_u_over_w <= 0;
            input_v_over_w <= 0;
            input_inv_w <= 0;
            input_destination_color <= 0;
            input_light_q8 <= 0;
            input_texture_id <= 0;
            input_state_flags <= 0;
            input_alpha_ref <= 0;
            input_fog_color <= 0;
            input_fog_amount <= 0;
            div_valid <= 1'b0;
            mid_valid <= 1'b0;
            coord_valid <= 1'b0;
            sample_valid <= 1'b0;
            light_valid <= 1'b0;
            fog_valid <= 1'b0;
            result_valid <= 1'b0;
            result_write <= 0;
            div_stage_texture <= 0;
            div_stage_flags <= 0;
            div_stage_alpha_ref <= 0;
            div_stage_fog_color <= 0;
            div_stage_fog_amount <= 0;
            mid_stage_texture <= 0;
            mid_stage_flags <= 0;
            mid_stage_alpha_ref <= 0;
            mid_stage_fog_color <= 0;
            mid_stage_fog_amount <= 0;
            coord_stage_texture <= 0;
            coord_stage_flags <= 0;
            coord_stage_alpha_ref <= 0;
            coord_stage_fog_color <= 0;
            coord_stage_fog_amount <= 0;
            sample_stage_flags <= 0;
            sample_stage_alpha_ref <= 0;
            sample_stage_fog_color <= 0;
            sample_stage_fog_amount <= 0;
            sample_stage_emissive <= 0;
            light_stage_flags <= 0;
            light_stage_alpha_ref <= 0;
            light_stage_fog_color <= 0;
            light_stage_fog_amount <= 0;
            fog_stage_flags <= 0;
            fog_stage_alpha_ref <= 0;
            for (lane = 0; lane < 4; lane = lane + 1) begin
                div_stage_u_rem[lane] <= 0;
                div_stage_v_rem[lane] <= 0;
                div_stage_u_den[lane] <= 0;
                div_stage_v_den[lane] <= 0;
                div_stage_u_high[lane] <= 0;
                div_stage_v_high[lane] <= 0;
                div_stage_light[lane] <= 0;
                div_stage_destination[lane] <= 0;
                mid_stage_u_rem[lane] <= 0;
                mid_stage_v_rem[lane] <= 0;
                mid_stage_u_den[lane] <= 0;
                mid_stage_v_den[lane] <= 0;
                mid_stage_u_high[lane] <= 0;
                mid_stage_v_high[lane] <= 0;
                mid_stage_light[lane] <= 0;
                mid_stage_destination[lane] <= 0;
                coord_stage_u[lane] <= 0;
                coord_stage_v[lane] <= 0;
                coord_stage_light[lane] <= 0;
                coord_stage_destination[lane] <= 0;
                sample_stage_alpha[lane] <= 0;
                sample_stage_light[lane] <= 0;
                sample_stage_destination[lane] <= 0;
                light_stage_color[lane] <= 0;
                light_stage_alpha[lane] <= 0;
                light_stage_destination[lane] <= 0;
                fog_stage_color[lane] <= 0;
                fog_stage_alpha[lane] <= 0;
                fog_stage_destination[lane] <= 0;
                result_color[lane] <= 0;
            end
        end else begin
            /*
             * The shader is a true one-group-per-clock pipeline.  These
             * valid bits make bubbles explicit and let the rasterizer retire
             * groups without counting implementation-specific wait states.
             */
            input_valid <= sample_enable;
            input_u_over_w <= u_over_w;
            input_v_over_w <= v_over_w;
            input_inv_w <= inv_w;
            input_destination_color <= destination_color;
            input_light_q8 <= light_q8;
            input_texture_id <= texture_id;
            input_state_flags <= state_flags;
            input_alpha_ref <= alpha_ref;
            input_fog_color <= fog_color;
            input_fog_amount <= fog_amount;

            div_valid <= input_valid;
            mid_valid <= div_valid;
            coord_valid <= mid_valid;
            sample_valid <= coord_valid;
            light_valid <= sample_valid;
            fog_valid <= light_valid;
            result_valid <= fog_valid;

            div_stage_texture <= input_texture_id;
            div_stage_flags <= input_state_flags;
            div_stage_alpha_ref <= input_alpha_ref;
            div_stage_fog_color <= input_fog_color;
            div_stage_fog_amount <= input_fog_amount;
            for (lane = 0; lane < 4; lane = lane + 1) begin
                high_result = perspective_high(
                    $signed(input_u_over_w[lane*32 +: 32]),
                    $signed(input_inv_w[lane*32 +: 32]));
                div_stage_u_rem[lane] <= high_result[32:0];
                div_stage_u_den[lane] <= high_result[65:33];
                div_stage_u_high[lane] <= high_result[66];
                high_result = perspective_high(
                    $signed(input_v_over_w[lane*32 +: 32]),
                    $signed(input_inv_w[lane*32 +: 32]));
                div_stage_v_rem[lane] <= high_result[32:0];
                div_stage_v_den[lane] <= high_result[65:33];
                div_stage_v_high[lane] <= high_result[66];
                div_stage_light[lane] <=
                    input_light_q8[lane*8 +: 8];
                div_stage_destination[lane] <=
                    input_destination_color[lane*16 +: 16];
            end

            mid_stage_texture <= div_stage_texture;
            mid_stage_flags <= div_stage_flags;
            mid_stage_alpha_ref <= div_stage_alpha_ref;
            mid_stage_fog_color <= div_stage_fog_color;
            mid_stage_fog_amount <= div_stage_fog_amount;
            for (lane = 0; lane < 4; lane = lane + 1) begin
                mid_result = perspective_mid(
                    div_stage_u_rem[lane], div_stage_u_den[lane],
                    div_stage_u_high[lane]);
                mid_stage_u_rem[lane] <= mid_result[32:0];
                mid_stage_u_den[lane] <= mid_result[65:33];
                mid_stage_u_high[lane] <= mid_result[67:66];
                mid_result = perspective_mid(
                    div_stage_v_rem[lane], div_stage_v_den[lane],
                    div_stage_v_high[lane]);
                mid_stage_v_rem[lane] <= mid_result[32:0];
                mid_stage_v_den[lane] <= mid_result[65:33];
                mid_stage_v_high[lane] <= mid_result[67:66];
                mid_stage_light[lane] <= div_stage_light[lane];
                mid_stage_destination[lane] <=
                    div_stage_destination[lane];
            end

            coord_stage_texture <= mid_stage_texture;
            coord_stage_flags <= mid_stage_flags;
            coord_stage_alpha_ref <= mid_stage_alpha_ref;
            coord_stage_fog_color <= mid_stage_fog_color;
            coord_stage_fog_amount <= mid_stage_fog_amount;
            for (lane = 0; lane < 4; lane = lane + 1) begin
                coord_stage_u[lane] <= perspective_low(
                    mid_stage_u_rem[lane], mid_stage_u_den[lane],
                    mid_stage_u_high[lane]);
                coord_stage_v[lane] <= perspective_low(
                    mid_stage_v_rem[lane], mid_stage_v_den[lane],
                    mid_stage_v_high[lane]);
                coord_stage_light[lane] <= mid_stage_light[lane];
                coord_stage_destination[lane] <=
                    mid_stage_destination[lane];
            end

            sample_stage_flags <= coord_stage_flags;
            sample_stage_alpha_ref <= coord_stage_alpha_ref;
            sample_stage_fog_color <= coord_stage_fog_color;
            sample_stage_fog_amount <= coord_stage_fog_amount;
            sample_stage_emissive <=
                (coord_stage_texture[3:0] == 4'd14);
            for (lane = 0; lane < 4; lane = lane + 1) begin
                sample_stage_alpha[lane] <=
                    sample_alpha(coord_stage_texture[3:0],
                                 coord_stage_u[lane], coord_stage_v[lane]);
                sample_stage_light[lane] <= coord_stage_light[lane];
                sample_stage_destination[lane] <=
                    coord_stage_destination[lane];
            end

            light_stage_flags <= sample_stage_flags;
            light_stage_alpha_ref <= sample_stage_alpha_ref;
            light_stage_fog_color <= sample_stage_fog_color;
            light_stage_fog_amount <= sample_stage_fog_amount;
            for (lane = 0; lane < 4; lane = lane + 1) begin
                light_stage_color[lane] <= sample_stage_emissive
                    ? texture_rom_color[lane]
                    : light_rgb565(texture_rom_color[lane],
                                   sample_stage_light[lane]);
                light_stage_alpha[lane] <=
                    sample_stage_alpha[lane];
                light_stage_destination[lane] <=
                    sample_stage_destination[lane];
            end

            fog_stage_flags <= light_stage_flags;
            fog_stage_alpha_ref <= light_stage_alpha_ref;
            for (lane = 0; lane < 4; lane = lane + 1) begin
                fog_stage_color[lane] <= light_stage_flags[2]
                    ? blend_rgb565(light_stage_fog_color,
                                   light_stage_color[lane],
                                   light_stage_fog_amount)
                    : light_stage_color[lane];
                fog_stage_alpha[lane] <= light_stage_alpha[lane];
                fog_stage_destination[lane] <=
                    light_stage_destination[lane];

                result_color[lane] <= fog_stage_flags[1]
                    ? blend_rgb565(fog_stage_color[lane],
                                   fog_stage_destination[lane],
                                   fog_stage_alpha[lane])
                    : fog_stage_color[lane];
                result_write[lane] <=
                    !(fog_stage_flags[0] &&
                      fog_stage_alpha[lane] < fog_stage_alpha_ref);
            end
        end
    end

    always_comb begin : blend_stage
        output_valid = result_valid;
        shaded_color = 0;
        shader_write = result_write;
        for (lane = 0; lane < 4; lane = lane + 1) begin
            shaded_color[lane*16 +: 16] = result_color[lane];
        end
    end
endmodule
