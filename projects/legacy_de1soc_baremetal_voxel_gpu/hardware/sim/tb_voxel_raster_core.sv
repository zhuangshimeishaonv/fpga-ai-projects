`timescale 1ns/1ps

module tb_voxel_raster_core;
    logic clk = 0;
    logic reset_n = 0;
    logic command_valid = 0;
    logic command_ready;
    logic [7:0] command_opcode = 0;
    logic [15:0] command_length_bytes = 0;
    logic [255:0] command_data = 0;
    logic busy;
    logic [31:0] pixels_written;
    logic [16:0] debug_address = 0;
    logic debug_read_enable = 0;
    logic [15:0] debug_color;
    logic [15:0] debug_depth;
    logic [14:0] scanout_group_address = 0;
    logic [63:0] scanout_group_colors;

    always #5 clk = ~clk;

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
        input logic [255:0] data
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

        issue_command(8'h20, 32, triangle_command);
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
            $fatal(1, "span height exceeded color=%h", debug_color);

        $display("VOXEL_RASTER_CORE_SIM_PASS lanes=4 opcodes=5 pixels_written=%0d",
                 pixels_written);
        $finish;
    end

    initial begin
        #100000;
        $fatal(1, "timeout state=%0d clear_group=%0d group_x=%0d y=%0d",
               dut.state, dut.clear_group, dut.current_group_x, dut.current_y);
    end
endmodule
