`timescale 1ns/1ps

module tb_voxel_raster_core;
    logic clk = 0;
    logic reset_n = 0;
    logic command_valid = 0;
    logic command_ready;
    logic [7:0] command_opcode = 0;
    logic [15:0] command_length_bytes = 0;
    logic [511:0] command_data = 0;
    logic busy;
    logic [31:0] pixels_written;
    logic [16:0] debug_address = 0;
    logic debug_read_enable = 0;
    logic [15:0] debug_color;
    logic [15:0] debug_depth;
    logic [14:0] scanout_group_address = 0;
    logic [63:0] scanout_group_colors;
    integer cycle_counter = 0;
    integer shader_fire_count = 0;

    always #5 clk = ~clk;
    always @(posedge clk) cycle_counter <= cycle_counter + 1;
    always @(posedge clk)
        if (dut.stream_shader_fire)
            shader_fire_count <= shader_fire_count + 1;

    voxel_raster_core #(.WIDTH(32), .HEIGHT(24)) dut (.*);

    task automatic select_debug_pixel(input logic [16:0] address);
        begin
            @(negedge clk);
            debug_address = address;
            debug_read_enable = 1;
            @(negedge clk);
            debug_read_enable = 0;
            repeat (2) @(posedge clk);
            #1;
        end
    endtask

    task automatic issue_command(
        input logic [7:0] opcode,
        input logic [15:0] length_bytes,
        input logic [511:0] data
    );
        begin
            wait (command_ready);
            @(negedge clk);
            command_opcode = opcode;
            command_length_bytes = length_bytes;
            command_data = data;
            command_valid = 1;
            @(negedge clk);
            command_valid = 0;
            wait (!busy);
        end
    endtask

    initial begin
        logic [255:0] clear_command;
        logic [255:0] triangle_command;
        logic [255:0] primitive_command;
        logic [511:0] shader_command;
        logic [511:0] textured_command;
        integer command_start_cycle;
        integer textured_cycles;
        integer flat_cycles;
        integer shader_fire_before;

        clear_command = 0;
        clear_command[31:0] = 32'h0001_0003;
        clear_command[47:32] = 16'h001f;
        clear_command[63:48] = 16'hffff;

        triangle_command = 0;
        triangle_command[31:0] = 32'h0002_0020;
        triangle_command[47:32] = 16'd10;
        triangle_command[63:48] = 16'd10;
        triangle_command[79:64] = 16'd20;
        triangle_command[95:80] = 16'd10;
        triangle_command[111:96] = 16'd10;
        triangle_command[127:112] = 16'd20;
        triangle_command[159:128] = 32'h1000_0000;
        triangle_command[191:160] = 0;
        triangle_command[223:192] = 0;
        triangle_command[239:224] = 16'hf800;

        repeat (4) @(posedge clk);
        reset_n = 1;
        issue_command(8'h03, 16, clear_command);
        select_debug_pixel(0);
        if (debug_color !== 16'h001f || debug_depth !== 16'hffff)
            $fatal(1, "clear failed color=%h depth=%h", debug_color, debug_depth);

        shader_command = 0;
        shader_command[31:0] = 32'h0001_0040;
        shader_command[39:32] = 8'd14;
        shader_command[47:40] = 0;
        shader_command[55:48] = 8'h80;
        shader_command[63:56] = 8'hff;
        issue_command(8'h40, 16, shader_command);

        textured_command = 0;
        textured_command[31:0] = 32'h0004_0041;
        textured_command[47:32] = 16'd24;
        textured_command[63:48] = 16'd4;
        textured_command[79:64] = 16'd30;
        textured_command[95:80] = 16'd4;
        textured_command[111:96] = 16'd24;
        textured_command[127:112] = 16'd10;
        textured_command[159:128] = 32'h2000_0000;
        textured_command[191:160] = 0;
        textured_command[223:192] = 0;
        textured_command[255:224] = -32'sd1572864;
        textured_command[287:256] = 32'sd65536;
        textured_command[319:288] = 0;
        textured_command[351:320] = -32'sd262144;
        textured_command[383:352] = 0;
        textured_command[415:384] = 32'sd65536;
        textured_command[447:416] = 32'sd65536;
        textured_command[479:448] = 0;
        textured_command[511:480] = 0;
        command_start_cycle = cycle_counter;
        issue_command(8'h41, 64, textured_command);
        textured_cycles = cycle_counter - command_start_cycle;
        /*
         * This triangle covers 14 four-pixel groups.  The old serialized
         * texture FSM required roughly ten clocks per group.  VGX4 must keep
         * the complete command below 40 clocks, including setup and drain.
         */
        if (textured_cycles >= 40)
            $fatal(1, "texture pipeline lost II=1 cycles=%0d",
                   textured_cycles);
        select_debug_pixel(6 * 32 + 26);
        if (debug_color !== 16'hf587 || debug_depth !== 16'h2000)
            $fatal(1, "perspective texture failed color=%h depth=%h",
                   debug_color, debug_depth);

        /*
         * Draw the identical primitive behind the existing surface.  Every
         * covered lane must fail Early-Z, so the shader must receive no
         * groups at all.
         */
        textured_command[159:128] = 32'h3000_0000;
        shader_fire_before = shader_fire_count;
        issue_command(8'h41, 64, textured_command);
        if (shader_fire_count != shader_fire_before)
            $fatal(1, "early-Z leaked hidden groups before=%0d after=%0d",
                   shader_fire_before, shader_fire_count);

        command_start_cycle = cycle_counter;
        issue_command(8'h20, 32, triangle_command);
        flat_cycles = cycle_counter - command_start_cycle;
        if (flat_cycles >= 70)
            $fatal(1, "flat pipeline lost II=1 cycles=%0d", flat_cycles);
        select_debug_pixel(10 * 32 + 10);
        if (debug_color !== 16'hf800 || debug_depth !== 16'h1000)
            $fatal(1, "triangle origin failed color=%h depth=%h",
                   debug_color, debug_depth);
        select_debug_pixel(20 * 32 + 20);
        if (debug_color !== 16'h001f)
            $fatal(1, "outside pixel overwritten color=%h", debug_color);

        primitive_command = 0;
        primitive_command[31:0] = 32'h0001_0021;
        primitive_command[47:32] = 16'd4;
        primitive_command[63:48] = 16'd4;
        primitive_command[79:64] = 16'd7;
        primitive_command[95:80] = 16'd6;
        primitive_command[111:96] = 16'h07e0;
        primitive_command[127:112] = 16'h0800;
        issue_command(8'h21, 16, primitive_command);
        select_debug_pixel(5 * 32 + 5);
        if (debug_color !== 16'h07e0 || debug_depth !== 16'h0800)
            $fatal(1, "rect failed color=%h depth=%h",
                   debug_color, debug_depth);

        primitive_command[31:0] = 32'h0001_0022;
        primitive_command[47:32] = 16'd2;
        primitive_command[63:48] = 16'd1;
        primitive_command[79:64] = 16'd29;
        primitive_command[95:80] = 16'd5;
        primitive_command[111:96] = 16'hffe0;
        primitive_command[127:112] = 16'h0400;
        issue_command(8'h22, 16, primitive_command);
        select_debug_pixel(3 * 32 + 2);
        if (debug_color !== 16'hffe0)
            $fatal(1, "column failed color=%h", debug_color);
        select_debug_pixel(3 * 32 + 3);
        if (debug_color !== 16'h001f)
            $fatal(1, "column width exceeded color=%h", debug_color);

        primitive_command[31:0] = 32'h0001_0023;
        primitive_command[47:32] = 16'd8;
        primitive_command[63:48] = 16'd8;
        primitive_command[79:64] = 16'd15;
        primitive_command[95:80] = 16'd22;
        primitive_command[111:96] = 16'hf81f;
        primitive_command[127:112] = 16'h0200;
        issue_command(8'h23, 16, primitive_command);
        select_debug_pixel(8 * 32 + 12);
        if (debug_color !== 16'hf81f)
            $fatal(1, "span failed color=%h", debug_color);
        select_debug_pixel(9 * 32 + 12);
        if (debug_color !== 16'h001f)
            $fatal(1, "span height exceeded color=%h mem=%h group=%0d",
                   debug_color, dut.color_mem0[(9 * 32 + 12) / 4],
                   (9 * 32 + 12) / 4);

        primitive_command = 0;
        primitive_command[31:0] = 32'h0001_0024;
        primitive_command[47:32] = 16'd24;
        primitive_command[63:48] = 16'd16;
        primitive_command[79:64] = 16'd5;
        primitive_command[111:96] = 16'h07ff;
        primitive_command[127:112] = 16'h0100;
        issue_command(8'h24, 16, primitive_command);
        select_debug_pixel(16 * 32 + 24);
        if (debug_color !== 16'h07ff || debug_depth !== 16'h0100)
            $fatal(1, "circle center failed color=%h depth=%h",
                   debug_color, debug_depth);
        select_debug_pixel(16 * 32 + 29);
        if (debug_color !== 16'h07ff)
            $fatal(1, "circle edge failed color=%h", debug_color);
        select_debug_pixel(11 * 32 + 29);
        if (debug_color !== 16'h001f)
            $fatal(1, "circle corner overwritten color=%h", debug_color);

        $display("VOXEL_RASTER_CORE_SIM_PASS lanes=4 opcodes=6 pixels_written=%0d textured_cycles=%0d flat_cycles=%0d",
                 pixels_written, textured_cycles, flat_cycles);
        $finish;
    end

    initial begin
        #100000;
        $fatal(1, "timeout state=%0d clear_group=%0d group_x=%0d y=%0d",
               dut.state, dut.clear_group, dut.current_group_x, dut.current_y);
    end
endmodule
