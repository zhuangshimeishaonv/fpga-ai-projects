`timescale 1ns/1ps

module tb_channel_display;
    logic clk = 0;
    logic reset_n = 0;
    logic [4:0] csr_address;
    logic csr_read, csr_write;
    logic [31:0] csr_writedata;
    logic [3:0] csr_byteenable;
    logic [31:0] csr_readdata;
    logic csr_waitrequest;
    logic [31:0] ddr_address;
    logic ddr_read, ddr_write;
    logic [127:0] ddr_writedata;
    logic [15:0] ddr_byteenable;
    logic [7:0] ddr_burstcount;
    logic ddr_waitrequest = 0;
    logic [127:0] ddr_readdata = 0;
    logic ddr_readdatavalid = 0;
    logic [7:0] vga_red, vga_green, vga_blue;
    logic vga_hsync, vga_vsync, vga_blank_n, vga_sync_n, vga_clock;
    logic [3:0] buttons_n = 4'hf;
    integer writes;
    integer timeout;

    always #2.5 clk = ~clk;
    always_ff @(posedge clk)
        ddr_readdatavalid <= ddr_read && !ddr_waitrequest;

    channel_display dut (.*);

    task automatic csr_write_word(input [4:0] address,
                                  input [31:0] data);
        begin
            @(negedge clk);
            csr_address = address;
            csr_writedata = data;
            csr_byteenable = 4'hf;
            csr_write = 1;
            @(negedge clk);
            csr_write = 0;
        end
    endtask

    task automatic check_true(input logic condition, input string message);
        begin
            if (!condition) begin
                $error("FAIL: %s", message);
                $fatal(1);
            end
        end
    endtask

    initial begin
        csr_address = 0;
        csr_read = 0;
        csr_write = 0;
        csr_writedata = 0;
        csr_byteenable = 4'hf;
        repeat (5) @(posedge clk);
        reset_n = 1;
        repeat (3) @(posedge clk);

        csr_address = 0;
        #1 check_true(csr_readdata == 32'h4432_4431, "display ID");

        buttons_n = 4'b1110;
        repeat (2) @(posedge clk);
        #1;
        csr_address = 1;
        #1 check_true(csr_readdata[4:1] == 4'b1110,
                  "KEY0 two-flop synchronization");
        buttons_n = 4'hf;
        repeat (2) @(posedge clk);
        #1 check_true(csr_readdata[4:1] == 4'hf,
                  "button release synchronization");

        csr_write_word(1, 32'h0000_0001);       // display/draw enable
        csr_write_word(2, 32'h2000_0000);       // framebuffer base
        csr_write_word(4, (32'd2 << 16) | 1);   // (1,2)
        csr_write_word(5, (32'd3 << 16) | 2);   // (2,3)
        csr_write_word(6, (1 << 24) | (2 << 16) | 16'h1234);

        writes = 0;
        timeout = 200000;
        while (writes < 4 && timeout > 0) begin
            @(posedge clk);
            if (ddr_write) begin
                check_true(ddr_writedata == {8{16'h1234}},
                       "RGB565 replicated write data");
                case (writes)
                    0: begin
                        check_true(ddr_address == 32'h2000_0a00,
                               "rect pixel 0 address");
                        check_true(ddr_byteenable == 16'h000c,
                               "rect pixel 0 byte lane");
                    end
                    1: check_true(ddr_byteenable == 16'h0030,
                              "rect pixel 1 byte lane");
                    2: begin
                        check_true(ddr_address == 32'h2000_0f00,
                               "rect pixel 2 address");
                        check_true(ddr_byteenable == 16'h000c,
                               "rect pixel 2 byte lane");
                    end
                    3: check_true(ddr_byteenable == 16'h0030,
                              "rect pixel 3 byte lane");
                endcase
                writes = writes + 1;
            end
            timeout = timeout - 1;
        end
        check_true(writes == 4, "2x2 rectangle generated four writes");
        csr_address = 8;
        #1 check_true(csr_readdata == 4, "draw counter");
        $display("CHANNEL_DISPLAY_TEST PASS writes=%0d", writes);
        $finish;
    end
endmodule
