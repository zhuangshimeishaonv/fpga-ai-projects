`timescale 1ns/1ps

module tb_voxel_gpu_shell;
    logic clk = 0;
    logic reset_n = 0;
    logic [7:0] csr_address = 0;
    logic csr_read = 0;
    logic csr_write = 0;
    logic [31:0] csr_writedata = 0;
    logic [3:0] csr_byteenable = 4'hf;
    logic [31:0] csr_readdata;
    logic csr_waitrequest;
    logic [31:0] ddr_address;
    logic ddr_read;
    logic ddr_write;
    logic [127:0] ddr_writedata;
    logic [15:0] ddr_byteenable;
    logic [7:0] ddr_burstcount;
    logic ddr_waitrequest = 0;
    logic [127:0] ddr_readdata = 0;
    logic ddr_readdatavalid = 0;
    logic [7:0] vga_red;
    logic [7:0] vga_green;
    logic [7:0] vga_blue;
    logic vga_hsync;
    logic vga_vsync;
    logic vga_blank_n;
    logic vga_sync_n;
    logic vga_clock;
    logic [3:0] buttons_n = 4'hf;

    logic [31:0] accepted_address [0:7];
    logic [127:0] accepted_data [0:7];
    integer accepted_count = 0;
    integer errors = 0;

    /* Framebuffer write capture for the FLUSH test. */
    logic [31:0] fb_first_address;
    logic [31:0] fb_second_address;
    logic [31:0] fb_row1_address;
    logic [127:0] fb_first_data;
    logic [127:0] fb_last_data;
    integer fb_write_count = 0;

    /* Ring read model: two commands, CLEAR then FLUSH. */
    localparam logic [31:0] RING_BASE = 32'h0200_0000;
    localparam logic [31:0] FB_BASE = 32'h2000_0000;
    localparam logic [127:0] RING_BEAT0 =
        128'h00000000_00000000_ffff1234_00010003;   // CLEAR color 0x1234
    localparam logic [127:0] RING_BEAT1 =
        128'h00000000_00000040_20000000_00010030;   // FLUSH base FB, stride 64

    logic [31:0] pending_read_address;
    integer pending_read_wait = -1;
    integer pending_read_beats = 0;

    voxel_gpu_shell #(
        .RASTER_WIDTH(32),
        .RASTER_HEIGHT(24),
        .INPUT_DEBOUNCE_BITS(3)
    ) dut (.*);

    always #5 clk = ~clk;

    always @(posedge clk) begin
        if (reset_n && ddr_write && !ddr_waitrequest) begin
            if (ddr_address >= FB_BASE) begin
                if (fb_write_count == 0) begin
                    fb_first_address <= ddr_address;
                    fb_first_data <= ddr_writedata;
                end
                if (fb_write_count == 1)
                    fb_second_address <= ddr_address;
                if (fb_write_count == 4)
                    fb_row1_address <= ddr_address;
                fb_last_data <= ddr_writedata;
                fb_write_count <= fb_write_count + 1;
            end else if (accepted_count < 8) begin
                accepted_address[accepted_count] <= ddr_address;
                accepted_data[accepted_count] <= ddr_writedata;
                accepted_count <= accepted_count + 1;
            end
        end

        /* Single-transaction responder; burst responses are consecutive. */
        ddr_readdatavalid <= 1'b0;
        if (reset_n && ddr_read && !ddr_waitrequest &&
            pending_read_wait < 0) begin
            pending_read_address <= ddr_address;
            pending_read_wait <= 2;
            pending_read_beats <= ddr_burstcount;
        end else if (pending_read_wait > 0) begin
            pending_read_wait <= pending_read_wait - 1;
        end else if (pending_read_wait == 0) begin
            ddr_readdata <= (pending_read_address == RING_BASE) ? RING_BEAT0 :
                            (pending_read_address == RING_BASE + 16)
                                ? RING_BEAT1 : 128'hbad0bad0;
            ddr_readdatavalid <= 1'b1;
            pending_read_address <= pending_read_address + 16;
            pending_read_beats <= pending_read_beats - 1;
            if (pending_read_beats == 1)
                pending_read_wait <= -1;
        end
    end

    task automatic csr_write_word(input [7:0] address, input [31:0] value);
        begin
            @(negedge clk);
            csr_address = address;
            csr_writedata = value;
            csr_write = 1;
            @(negedge clk);
            csr_write = 0;
        end
    endtask

    task automatic csr_expect(input [7:0] address, input [31:0] expected);
        begin
            @(negedge clk);
            csr_address = address;
            csr_read = 1;
            #1;
            if (csr_readdata !== expected) begin
                $display("FAIL csr[%02x] expected=%08x actual=%08x",
                         address, expected, csr_readdata);
                errors = errors + 1;
            end
            @(negedge clk);
            csr_read = 0;
        end
    endtask

    task automatic csr_read_word(input [7:0] address,
                                 output [31:0] value);
        begin
            @(negedge clk);
            csr_address = address;
            csr_read = 1;
            #1;
            value = csr_readdata;
            @(negedge clk);
            csr_read = 0;
        end
    endtask

    logic [31:0] poll_value;
    integer poll_iterations;

    initial begin
        repeat (4) @(posedge clk);
        reset_n = 1;

        csr_expect(8'h00, 32'h5647_5833);
        csr_expect(8'h01, 32'h0003_0000);
        csr_expect(8'h02, 32'h0000_0fff);
        csr_expect(8'h3a, 32'h0018_0020);
        buttons_n[1] = 1'b0;
        repeat (12) @(posedge clk);
        csr_expect(8'h34, 32'h0000_0002);
        csr_expect(8'h03, 32'h0000_0001);

        csr_write_word(8'h20, 32'h0000_0100);
        csr_write_word(8'h21, 32'd4);
        csr_write_word(8'h22, 32'h0123_4567);
        csr_write_word(8'h23, 32'h89ab_cdef);
        csr_write_word(8'h24, 32'h55aa_aa55);
        csr_write_word(8'h25, 32'hdead_beef);

        ddr_waitrequest = 1;
        csr_write_word(8'h26, 32'h1);
        repeat (3) @(posedge clk);
        if (accepted_count != 0) begin
            $display("FAIL write accepted while waitrequest asserted");
            errors = errors + 1;
        end
        @(negedge clk);
        ddr_waitrequest = 0;
        wait (accepted_count == 4);
        repeat (2) @(posedge clk);

        if (accepted_address[0] !== 32'h0000_0100 ||
            accepted_address[1] !== 32'h0000_0110 ||
            accepted_address[2] !== 32'h0000_0120 ||
            accepted_address[3] !== 32'h0000_0130) begin
            $display("FAIL DMA addresses %08x %08x %08x %08x count=%0d",
                     accepted_address[0], accepted_address[1],
                     accepted_address[2], accepted_address[3],
                     accepted_count);
            errors = errors + 1;
        end
        if (accepted_data[0] !== 128'hdead_beef_55aa_aa55_89ab_cdef_0123_4567 ||
            accepted_data[3] !== 128'hdead_beef_55aa_aa55_89ab_cdef_0123_4567) begin
            $display("FAIL DMA pattern");
            errors = errors + 1;
        end
        csr_expect(8'h27, 32'd4);
        csr_expect(8'h03, 32'h0000_0001);

        csr_write_word(8'h20, 32'h0000_0104);
        csr_write_word(8'h21, 32'd1);
        csr_write_word(8'h26, 32'h1);
        csr_expect(8'h05, 32'h0000_0001);
        csr_expect(8'h06, 32'h0000_0104);

        /* Clear the deliberate DMA fault, then drive a CLEAR + FLUSH
         * command sequence through the DDR ring into the tile flusher. */
        csr_write_word(8'h04, 32'h1);
        csr_expect(8'h05, 32'h0000_0000);
        csr_write_word(8'h0b, 32'd32);      // ring tail: two 16 B commands
        csr_write_word(8'h0c, 32'h1);       // doorbell

        poll_iterations = 0;
        poll_value = 0;
        while (poll_value != 32'd96 && poll_iterations < 4000) begin
            csr_read_word(8'h39, poll_value);   // flush beats written
            poll_iterations = poll_iterations + 1;
        end
        if (poll_value !== 32'd96) begin
            $display("FAIL flush beats=%0d", poll_value);
            errors = errors + 1;
        end
        wait (fb_write_count == 96);
        repeat (4) @(posedge clk);

        csr_expect(8'h0a, 32'd32);          // ring head caught up
        csr_expect(8'h05, 32'h0000_0000);   // no fault
        csr_expect(8'h03, 32'h0000_0001);   // idle again

        if (fb_first_address !== FB_BASE ||
            fb_second_address !== FB_BASE + 16 ||
            fb_row1_address !== FB_BASE + 64) begin
            $display("FAIL flush addressing %08x %08x %08x",
                     fb_first_address, fb_second_address, fb_row1_address);
            errors = errors + 1;
        end
        if (fb_first_data !== 128'h1234_1234_1234_1234_1234_1234_1234_1234 ||
            fb_last_data !== 128'h1234_1234_1234_1234_1234_1234_1234_1234) begin
            $display("FAIL flush data %032x %032x",
                     fb_first_data, fb_last_data);
            errors = errors + 1;
        end

        if (errors == 0) begin
            $display("VOXEL_GPU_SHELL_SIM_PASS accepted=%0d flush_beats=%0d",
                     accepted_count, fb_write_count);
            $finish;
        end
        $fatal(1, "VOXEL_GPU_SHELL_SIM_FAIL errors=%0d", errors);
    end

    initial begin
        #500000;
        $fatal(1, "VOXEL_GPU_SHELL_SIM_TIMEOUT");
    end
endmodule
