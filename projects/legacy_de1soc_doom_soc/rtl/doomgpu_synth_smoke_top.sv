module doomgpu_synth_smoke_top (
    input  logic       CLOCK_50,
    input  logic [2:0] KEY,
    input  logic [9:0] SW,
    output logic [9:0] LEDR
);
    timeunit 1ns;
    timeprecision 1ps;

    logic key1_meta;
    logic key1_sync;
    logic key1_previous;
    logic key2_meta;
    logic key2_sync;
    logic [1:0] reset_release;
    logic reset_n;
    logic submit_word;
    logic fifo_in_ready;

    logic fifo_valid;
    logic fifo_ready;
    logic [31:0] fifo_data;
    logic [3:0] fifo_level;
    logic command_valid;
    logic command_ready;
    logic [511:0] command_data;
    logic [4:0] partial_word_count;
    logic pixel_valid;
    logic [15:0] pixel_address;
    logic [7:0] pixel_data;
    logic pixel_buffer_select;
    logic completion_valid;
    logic [31:0] completion_fence;
    logic [31:0] completion_pixels;
    logic [7:0] completion_error;
    logic completion_irq;
    logic busy;
    logic halted;
    logic [15:0] activity_signature;

    always_ff @(posedge CLOCK_50 or negedge KEY[0]) begin
        if (!KEY[0])
            reset_release <= 2'b00;
        else
            reset_release <= {reset_release[0], 1'b1};
    end

    assign reset_n = reset_release[1];

    always_ff @(posedge CLOCK_50 or negedge reset_n) begin
        if (!reset_n) begin
            key2_meta <= 1'b1;
            key2_sync <= 1'b1;
        end else begin
            key2_meta <= KEY[2];
            key2_sync <= key2_meta;
        end
    end

    always_ff @(posedge CLOCK_50 or negedge reset_n) begin
        if (!reset_n) begin
            key1_meta <= 1'b1;
            key1_sync <= 1'b1;
            key1_previous <= 1'b1;
        end else begin
            key1_meta <= KEY[1];
            key1_sync <= key1_meta;
            key1_previous <= key1_sync;
        end
    end

    assign submit_word = key1_previous && !key1_sync;

    doomgpu_fifo #(
        .WIDTH(32),
        .DEPTH(8)
    ) command_fifo (
        .clk(CLOCK_50),
        .reset_n(reset_n),
        .clear(!key2_sync),
        .in_valid(submit_word),
        .in_ready(fifo_in_ready),
        .in_data({22'h0, SW}),
        .out_valid(fifo_valid),
        .out_ready(fifo_ready),
        .out_data(fifo_data),
        .level(fifo_level)
    );

    doomgpu_cmd_assembler assembler (
        .clk(CLOCK_50),
        .reset_n(reset_n),
        .clear(!key2_sync),
        .word_valid(fifo_valid),
        .word_ready(fifo_ready),
        .word_data(fifo_data),
        .command_valid(command_valid),
        .command_ready(command_ready),
        .command_data(command_data),
        .partial_word_count(partial_word_count)
    );

    doomgpu_raster_core #(
        .FRAME_WIDTH(320),
        .FRAME_HEIGHT(200),
        .ADDR_WIDTH(16)
    ) raster (
        .clk(CLOCK_50),
        .reset_n(reset_n),
        .clear(!key2_sync),
        .command_valid(command_valid),
        .command_ready(command_ready),
        .command_data(command_data),
        .pixel_valid(pixel_valid),
        .pixel_ready(1'b1),
        .pixel_address(pixel_address),
        .pixel_data(pixel_data),
        .pixel_buffer_select(pixel_buffer_select),
        .completion_valid(completion_valid),
        .completion_ready(1'b1),
        .completion_fence(completion_fence),
        .completion_pixels(completion_pixels),
        .completion_error(completion_error),
        .completion_irq(completion_irq),
        .busy(busy),
        .halted(halted)
    );

    always_ff @(posedge CLOCK_50 or negedge reset_n) begin
        if (!reset_n) begin
            activity_signature <= 16'h0;
        end else if (!key2_sync) begin
            activity_signature <= 16'h0;
        end else if (pixel_valid) begin
            activity_signature <= activity_signature ^ pixel_address ^
                                  {7'h0, pixel_buffer_select, pixel_data};
        end else if (completion_valid) begin
            activity_signature <= activity_signature ^
                                  completion_fence[15:0] ^
                                  completion_pixels[15:0];
        end
    end

    always_comb begin
        LEDR[3:0] = fifo_level;
        LEDR[4] = command_valid | !fifo_in_ready;
        LEDR[5] = busy;
        LEDR[6] = completion_valid | completion_irq;
        LEDR[7] = |completion_error;
        LEDR[8] = ^activity_signature;
        LEDR[9] = halted | (partial_word_count == 5'd16);
    end
endmodule
