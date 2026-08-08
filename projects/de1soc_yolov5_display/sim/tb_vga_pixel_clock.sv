`timescale 1ps/1ps

module tb_vga_pixel_clock #(
    parameter integer FABRIC_PERIOD_PS = 10000
);
    logic clk = 0;
    logic reset_n = 0;
    logic vga_clock;
    time edge_a;
    time edge_b;

    always #(FABRIC_PERIOD_PS / 2) clk = ~clk;

    voxel_vga_scanout dut (
        .clk(clk),
        .reset_n(reset_n),
        .enable(1'b0),
        .fb_base(32'h2000_0000),
        .frame_count(),
        .underrun_count(),
        .rd_address(),
        .rd_read(),
        .rd_waitrequest(1'b0),
        .rd_readdata(128'b0),
        .rd_readdatavalid(1'b0),
        .vga_red(),
        .vga_green(),
        .vga_blue(),
        .vga_hsync(),
        .vga_vsync(),
        .vga_blank_n(),
        .vga_sync_n(),
        .vga_clock(vga_clock)
    );

    initial begin
        repeat (4) @(posedge clk);
        reset_n = 1;
        @(posedge vga_clock);
        edge_a = $time;
        @(posedge vga_clock);
        edge_b = $time;
        $display("VGA_PIXEL_PERIOD_PS=%0t FABRIC_PERIOD_PS=%0d",
                 edge_b - edge_a, FABRIC_PERIOD_PS);
        if ((edge_b - edge_a) != 40000)
            $fatal(1, "VGA pixel clock is not 25 MHz");
        $display("VGA_640X480_PIXEL_CLOCK_PASS");
        $finish;
    end
endmodule
