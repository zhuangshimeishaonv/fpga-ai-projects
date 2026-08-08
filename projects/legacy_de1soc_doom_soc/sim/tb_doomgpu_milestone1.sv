module tb_doomgpu_milestone1;
    timeunit 1ns;
    timeprecision 1ps;

    import doomgpu_pkg::*;

    localparam int FRAME_WIDTH = 320;
    localparam int FRAME_HEIGHT = 200;
    localparam int FRAME_PIXELS = FRAME_WIDTH * FRAME_HEIGHT;

    logic clk;
    logic reset_n;
    logic clear = 1'b0;

    logic input_valid;
    logic input_ready;
    logic [31:0] input_data;
    logic fifo_valid;
    logic fifo_ready;
    logic [31:0] fifo_data;
    logic [3:0] fifo_level;
    logic command_valid;
    logic command_ready;
    logic [511:0] command_data;
    logic [4:0] partial_count;
    logic pixel_valid;
    logic pixel_ready;
    logic [15:0] pixel_address;
    logic [7:0] pixel_data;
    logic pixel_buffer_select;
    logic completion_valid;
    logic completion_ready;
    logic [31:0] completion_fence;
    logic [31:0] completion_pixels;
    logic [7:0] completion_error;
    logic completion_irq;
    logic busy;
    logic halted;

    logic [7:0] framebuffer_front [0:FRAME_PIXELS-1];
    logic [7:0] framebuffer_back [0:FRAME_PIXELS-1];
    logic [15:0] lfsr;
    integer i;
    integer timeout_count;

    always #10 clk = ~clk;

    doomgpu_fifo #(
        .WIDTH(32),
        .DEPTH(8)
    ) command_fifo (
        .clk,
        .reset_n,
        .clear,
        .in_valid(input_valid),
        .in_ready(input_ready),
        .in_data(input_data),
        .out_valid(fifo_valid),
        .out_ready(fifo_ready),
        .out_data(fifo_data),
        .level(fifo_level)
    );

    doomgpu_cmd_assembler assembler (
        .clk,
        .reset_n,
        .clear,
        .word_valid(fifo_valid),
        .word_ready(fifo_ready),
        .word_data(fifo_data),
        .command_valid,
        .command_ready,
        .command_data,
        .partial_word_count(partial_count)
    );

    doomgpu_raster_core #(
        .FRAME_WIDTH(FRAME_WIDTH),
        .FRAME_HEIGHT(FRAME_HEIGHT),
        .ADDR_WIDTH(16)
    ) raster (
        .clk,
        .reset_n,
        .clear,
        .command_valid,
        .command_ready,
        .command_data,
        .pixel_valid,
        .pixel_ready,
        .pixel_address,
        .pixel_data,
        .pixel_buffer_select,
        .completion_valid,
        .completion_ready,
        .completion_fence,
        .completion_pixels,
        .completion_error,
        .completion_irq,
        .busy,
        .halted
    );

    always @(posedge clk) begin
        if (!reset_n) begin
            lfsr <= 16'h1ace;
            pixel_ready <= 1'b0;
        end else begin
            lfsr <= {lfsr[14:0],
                     lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
            pixel_ready <= lfsr[0] | lfsr[3];
            if (pixel_valid && pixel_ready) begin
                if (pixel_buffer_select)
                    framebuffer_back[pixel_address] <= pixel_data;
                else
                    framebuffer_front[pixel_address] <= pixel_data;
            end
        end
    end

    function automatic logic [31:0] make_word(
        input int word_index,
        input logic [7:0] opcode,
        input logic [7:0] flags,
        input logic [31:0] fence,
        input logic [15:0] x,
        input logic [15:0] y,
        input logic [15:0] width,
        input logic [15:0] height,
        input logic [7:0] color,
        input logic bad_reserved
    );
        case (word_index)
            0: make_word = {16'h0000, flags, opcode};
            1: make_word = fence;
            4: make_word = {y, x};
            5: make_word = {height, width};
            12: make_word = {24'h0, color};
            15: make_word = bad_reserved ? 32'h0000_0001 : 32'h0000_0000;
            default: make_word = 32'h0000_0000;
        endcase
    endfunction

    task automatic send_command(
        input logic [7:0] opcode,
        input logic [7:0] flags,
        input logic [31:0] fence,
        input logic [15:0] x,
        input logic [15:0] y,
        input logic [15:0] width,
        input logic [15:0] height,
        input logic [7:0] color,
        input logic bad_reserved
    );
        int word_index;
        begin
            for (word_index = 0; word_index < 16; word_index++) begin
                do @(negedge clk); while (!input_ready);
                input_data = make_word(word_index, opcode, flags, fence,
                                       x, y, width, height, color,
                                       bad_reserved);
                input_valid = 1'b1;
                @(negedge clk);
                input_valid = 1'b0;
            end
        end
    endtask

    task automatic expect_completion(
        input logic [31:0] expected_fence,
        input logic [31:0] expected_pixels,
        input logic [7:0] expected_error,
        input logic expected_irq
    );
        begin
            timeout_count = 0;
            while (!completion_valid) begin
                @(posedge clk);
                timeout_count = timeout_count + 1;
                if (timeout_count > 300000)
                    $fatal(1, "timeout waiting for completion");
            end

            if (completion_fence !== expected_fence)
                $fatal(1, "fence mismatch got=%08x expected=%08x",
                       completion_fence, expected_fence);
            if (completion_pixels !== expected_pixels)
                $fatal(1, "pixel count mismatch got=%0d expected=%0d",
                       completion_pixels, expected_pixels);
            if (completion_error !== expected_error)
                $fatal(1, "error mismatch got=%0d expected=%0d",
                       completion_error, expected_error);
            if (completion_irq !== expected_irq)
                $fatal(1, "completion IRQ mismatch got=%0d expected=%0d",
                       completion_irq, expected_irq);
            @(posedge clk);
        end
    endtask

    task automatic expect_halted_and_recover;
        begin
            @(negedge clk);
            if (!halted || command_ready || busy || completion_valid)
                $fatal(1, "error did not leave the raster safely halted");
            clear = 1'b1;
            @(posedge clk);
            @(negedge clk);
            clear = 1'b0;
            repeat (2) @(posedge clk);
            @(negedge clk);
            if (halted || busy || !command_ready ||
                completion_error !== ERR_NONE)
                $fatal(1, "clear did not recover the halted raster");
        end
    endtask

    task automatic expect_stalled_completion(
        input logic [31:0] expected_fence,
        input logic expected_irq
    );
        begin
            timeout_count = 0;
            while (!completion_valid) begin
                @(posedge clk);
                timeout_count = timeout_count + 1;
                if (timeout_count > 1000)
                    $fatal(1, "timeout waiting for stalled completion");
            end
            repeat (8) begin
                @(posedge clk);
                if (!completion_valid ||
                    completion_fence !== expected_fence ||
                    completion_pixels !== 0 ||
                    completion_error !== ERR_NONE ||
                    completion_irq !== expected_irq)
                    $fatal(1, "completion changed while backpressured");
            end
            @(negedge clk);
            completion_ready = 1'b1;
            @(posedge clk);
            @(negedge clk);
            if (completion_valid || halted)
                $fatal(1, "successful stalled completion did not retire");
        end
    endtask

    initial begin
        clk = 1'b0;
        reset_n = 1'b0;
        input_valid = 1'b0;
        input_data = '0;
        completion_ready = 1'b1;
        for (i = 0; i < FRAME_PIXELS; i++) begin
            framebuffer_front[i] = 8'h00;
            framebuffer_back[i] = 8'h00;
        end

        repeat (5) @(posedge clk);
        reset_n = 1'b1;
        repeat (3) @(posedge clk);

        send_command(OP_NOP, 8'h00, 32'h0000_0011,
                     0, 0, 0, 0, 0, 1'b0);
        expect_completion(32'h0000_0011, 0, ERR_NONE, 1'b0);

        completion_ready = 1'b0;
        send_command(OP_FENCE, CMD_FLAG_IRQ_ON_COMPLETE, 32'h0000_0012,
                     0, 0, 0, 0, 0, 1'b0);
        expect_stalled_completion(32'h0000_0012, 1'b1);

        send_command(OP_CLEAR, CMD_FLAG_DST_BACK_BUFFER, 32'h0000_0022,
                     0, 0, 0, 0, 8'h12, 1'b0);
        expect_completion(32'h0000_0022, FRAME_PIXELS, ERR_NONE, 1'b0);
        for (i = 0; i < FRAME_PIXELS; i++) begin
            if (framebuffer_back[i] !== 8'h12)
                $fatal(1, "back-buffer clear mismatch at pixel %0d", i);
            if (framebuffer_front[i] !== 8'h00)
                $fatal(1, "back-buffer clear modified front pixel %0d", i);
        end

        send_command(OP_CLEAR, 8'h00, 32'h0000_0023,
                     0, 0, 0, 0, 8'h34, 1'b0);
        expect_completion(32'h0000_0023, FRAME_PIXELS, ERR_NONE, 1'b0);
        for (i = 0; i < FRAME_PIXELS; i++) begin
            if (framebuffer_front[i] !== 8'h34)
                $fatal(1, "front-buffer clear mismatch at pixel %0d", i);
        end

        send_command(OP_FILL_RECT, 8'h00, 32'h0000_0033,
                     16'd318, 16'd198, 16'd10, 16'd10, 8'ha5, 1'b0);
        expect_completion(32'h0000_0033, 4, ERR_NONE, 1'b0);
        if (framebuffer_front[198 * FRAME_WIDTH + 318] !== 8'ha5 ||
            framebuffer_front[198 * FRAME_WIDTH + 319] !== 8'ha5 ||
            framebuffer_front[199 * FRAME_WIDTH + 318] !== 8'ha5 ||
            framebuffer_front[199 * FRAME_WIDTH + 319] !== 8'ha5)
            $fatal(1, "clipped rectangle did not update all four pixels");
        if (framebuffer_front[197 * FRAME_WIDTH + 318] !== 8'h34)
            $fatal(1, "clipped rectangle modified a pixel outside its bounds");

        send_command(OP_FILL_RECT, CMD_FLAG_DST_BACK_BUFFER,
                     32'h0000_0034, 0, 0, 1, 1, 8'h77, 1'b0);
        expect_completion(32'h0000_0034, 1, ERR_NONE, 1'b0);
        if (framebuffer_back[0] !== 8'h77 ||
            framebuffer_front[0] !== 8'h34)
            $fatal(1, "destination-buffer flag was not honored");

        send_command(OP_FILL_RECT, 8'h00, 32'h0000_0040,
                     10, 10, 0, 5, 8'h55, 1'b0);
        expect_completion(32'h0000_0040, 0, ERR_BAD_DIMENSION, 1'b0);
        expect_halted_and_recover();

        send_command(OP_FILL_RECT, 8'h00, 32'h0000_0044,
                     16'd400, 16'd20, 16'd5, 16'd5, 8'h77, 1'b0);
        expect_completion(32'h0000_0044, 0, ERR_BAD_DIMENSION, 1'b0);
        expect_halted_and_recover();

        send_command(OP_FILL_RECT, CMD_FLAG_TRANSPARENT_ZERO,
                     32'h0000_0045, 0, 0, 1, 1, 8'h55, 1'b0);
        expect_completion(32'h0000_0045, 0, ERR_BAD_FLAGS, 1'b0);
        expect_halted_and_recover();

        send_command(OP_NOP, 8'h00, 32'h0000_0055,
                     0, 0, 0, 0, 0, 1'b1);
        expect_completion(32'h0000_0055, 0, ERR_BAD_RESERVED, 1'b0);
        expect_halted_and_recover();

        send_command(OP_DRAW_SPAN, 8'h00, 32'h0000_0066,
                     0, 0, 1, 1, 0, 1'b0);
        expect_completion(32'h0000_0066, 0, ERR_BAD_OPCODE, 1'b0);
        expect_halted_and_recover();

        send_command(OP_CLEAR, 8'h00, 32'h0000_0077,
                     0, 0, 0, 0, 8'h5a, 1'b0);
        timeout_count = 0;
        while (!busy) begin
            @(posedge clk);
            timeout_count = timeout_count + 1;
            if (timeout_count > 1000)
                $fatal(1, "clear command never entered busy state");
        end
        repeat (32) @(posedge clk);
        @(negedge clk);
        clear = 1'b1;
        @(posedge clk);
        @(negedge clk);
        clear = 1'b0;
        repeat (2) @(posedge clk);
        if (busy || halted || completion_valid || !command_ready)
            $fatal(1, "clear did not abort an active raster command");

        if (fifo_level !== 0 || partial_count !== 0 || busy || halted)
            $fatal(1, "pipeline did not return to idle");

        $display("DOOMGPU_MILESTONE1_PASS");
        $finish;
    end
endmodule
