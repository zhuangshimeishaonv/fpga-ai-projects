`timescale 1ns/1ps

module tb_raster_320_triangle;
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

    always #5 clk = ~clk;

    voxel_raster_core #(.WIDTH(320), .HEIGHT(240)) dut (.*);

    initial begin
        command_data = 0;
        command_data[31:0] = 32'h0002_0020;
        command_data[47:32] = 16'd143;
        command_data[63:48] = 16'd151;
        command_data[79:64] = 16'd158;
        command_data[95:80] = 16'd169;
        command_data[111:96] = 16'd143;
        command_data[127:112] = 16'd181;
        command_data[159:128] = 32'h1000_0000;
        command_data[239:224] = 16'h63e7;

        repeat (4) @(posedge clk);
        reset_n = 1;
        wait (command_ready);
        @(negedge clk);
        command_opcode = 8'h20;
        command_length_bytes = 32;
        command_valid = 1;
        @(negedge clk);
        command_valid = 0;

        fork
            begin
                wait (!busy);
                $display("RASTER_320_TRIANGLE_PASS pixels=%0d", pixels_written);
                $finish;
            end
            begin
                repeat (100000) @(posedge clk);
                $fatal(1, "RASTER_320_TRIANGLE_TIMEOUT state=%0d x=%0d y=%0d pixels=%0d",
                       dut.state, dut.current_group_x, dut.current_y,
                       pixels_written);
            end
        join_any
    end
endmodule
