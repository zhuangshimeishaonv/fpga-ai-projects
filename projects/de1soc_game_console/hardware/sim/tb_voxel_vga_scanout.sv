`timescale 1ns/1ps

/*
 * Unit test for the DDR-framebuffer VGA scanout.
 *
 * Uses a tiny 32x8-visible geometry (production defaults stay 640x480)
 * so a few full frames simulate quickly, following the same
 * parameterize-down pattern as the raster unit test.  A behavioral DDR
 * read slave returns an address-derived pixel pattern with a fixed
 * response latency, so exact pixel values, sync windows, frame latching
 * and underrun-free streaming can all be checked.
 */
module tb_voxel_vga_scanout;
    localparam integer H_VIS = 32;
    localparam integer V_VIS = 8;
    localparam integer FRAME_BEATS = H_VIS * V_VIS * 2 / 16;
    localparam logic [31:0] FB_BASE = 32'h2000_0000;

    logic clk = 0;
    logic reset_n = 0;
    logic enable = 0;
    logic [31:0] fb_base = FB_BASE;
    logic [31:0] frame_count;
    logic [15:0] underrun_count;
    logic [31:0] rd_address;
    logic rd_read;
    logic rd_waitrequest = 0;
    logic [127:0] rd_readdata = 0;
    logic rd_readdatavalid = 0;
    logic [7:0] vga_red;
    logic [7:0] vga_green;
    logic [7:0] vga_blue;
    logic vga_hsync;
    logic vga_vsync;
    logic vga_blank_n;
    logic vga_sync_n;
    logic vga_clock;
    integer clock_edges = 0;
    integer errors = 0;

    voxel_vga_scanout #(
        .H_VISIBLE(H_VIS), .H_SYNC_START(34), .H_SYNC_END(36), .H_TOTAL(40),
        .V_VISIBLE(V_VIS), .V_SYNC_START(9), .V_SYNC_END(10), .V_TOTAL(12)
    ) dut (.*);

    always #5 clk = ~clk;
    always @(posedge vga_clock) clock_edges = clock_edges + 1;

    /* Behavioral DDR read slave: 3-cycle latency in-order responses.
     * Pixel value at linear index i is (16'h1234 + i). */
    logic [31:0] response_queue [0:63];
    logic [5:0] rq_wr = 0;
    logic [5:0] rq_rd = 0;
    integer response_wait = 0;

    function automatic logic [127:0] beat_for_address(input logic [31:0] addr);
        logic [127:0] beat;
        logic [15:0] base_pixel;
        integer j;
        begin
            base_pixel = (addr - FB_BASE) >> 1;
            for (j = 0; j < 8; j = j + 1)
                beat[j*16 +: 16] = 16'h1234 + base_pixel + j[15:0];
            beat_for_address = beat;
        end
    endfunction

    always @(posedge clk) begin
        rd_readdatavalid <= 1'b0;
        if (reset_n && rd_read && !rd_waitrequest) begin
            response_queue[rq_wr] <= rd_address;
            rq_wr <= rq_wr + 1'b1;
            if (rd_address < FB_BASE ||
                rd_address >= FB_BASE + FRAME_BEATS * 16) begin
                $display("FAIL fetch address out of frame: %08x", rd_address);
                errors = errors + 1;
            end
        end
        if (response_wait > 0) begin
            response_wait <= response_wait - 1;
        end else if (rq_rd != rq_wr) begin
            rd_readdata <= beat_for_address(response_queue[rq_rd]);
            rd_readdatavalid <= 1'b1;
            rq_rd <= rq_rd + 1'b1;
            response_wait <= 2;
        end
    end

    function automatic logic [15:0] pixel_value(input integer index);
        pixel_value = 16'h1234 + index[15:0];
    endfunction

    task automatic expect_pixel(input integer h, input integer v);
        logic [15:0] p;
        begin
            /* Sample one cycle after the phase-3 latch for position (h,v). */
            wait (dut.vertical == v && dut.horizontal == h &&
                  dut.pixel_phase == 2'b11);
            @(posedge clk);
            #1;
            p = pixel_value(v * H_VIS + h);
            if (vga_red !== {p[15:11], p[15:13]} ||
                vga_green !== {p[10:5], p[10:9]} ||
                vga_blue !== {p[4:0], p[4:2]}) begin
                $display("FAIL pixel (%0d,%0d) rgb=%02x/%02x/%02x pix=%04x",
                         h, v, vga_red, vga_green, vga_blue, p);
                errors = errors + 1;
            end
        end
    endtask

    initial begin
        repeat (4) @(posedge clk);
        reset_n = 1;

        /* The fetch master must stay silent until software arms it. */
        repeat (200) @(posedge clk);
        if (rd_read !== 0) begin
            $display("FAIL fetch issued while disabled");
            errors = errors + 1;
        end
        @(negedge clk);
        enable = 1;

        /* Frame 0 is unsynced by design: outputs stay black. */
        wait (frame_count == 1);
        if (underrun_count !== 0) begin
            $display("FAIL underrun before first frame");
            errors = errors + 1;
        end

        /* Check exact pixels across the first streamed frame, including a
         * line boundary. */
        expect_pixel(4, 0);
        expect_pixel(31, 0);
        expect_pixel(0, 1);
        expect_pixel(5, 3);

        /* Sync windows with the tiny geometry. */
        wait (dut.horizontal == 34 && dut.pixel_phase == 2'b11);
        @(posedge clk);
        #1;
        if (vga_hsync !== 0 || vga_blank_n !== 0) begin
            $display("FAIL HSYNC start or blanking");
            errors = errors + 1;
        end
        wait (dut.horizontal == 36 && dut.pixel_phase == 2'b11);
        @(posedge clk);
        #1;
        if (vga_hsync !== 1) begin
            $display("FAIL HSYNC end");
            errors = errors + 1;
        end
        wait (dut.vertical == 9 && dut.pixel_phase == 2'b11);
        @(posedge clk);
        #1;
        if (vga_vsync !== 0) begin
            $display("FAIL VSYNC start");
            errors = errors + 1;
        end

        /* Run through two more complete frames: streaming must stay
         * underrun-free and keep latching frames. */
        wait (frame_count == 3);
        expect_pixel(7, 2);
        if (underrun_count !== 0) begin
            $display("FAIL underruns=%0d", underrun_count);
            errors = errors + 1;
        end
        if (clock_edges < 1000) begin
            $display("FAIL pixel clock edges=%0d", clock_edges);
            errors = errors + 1;
        end

        if (errors == 0) begin
            $display("VOXEL_VGA_SCANOUT_SIM_PASS pixel_edges=%0d", clock_edges);
            $finish;
        end
        $fatal(1, "VOXEL_VGA_SCANOUT_SIM_FAIL errors=%0d", errors);
    end

    initial begin
        #400000;
        $fatal(1, "VGA scanout timeout x=%0d y=%0d frames=%0d",
               dut.horizontal, dut.vertical, frame_count);
    end
endmodule
