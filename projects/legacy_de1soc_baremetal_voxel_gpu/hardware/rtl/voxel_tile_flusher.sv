`timescale 1ns/1ps

/*
 * Four-bank tile flush engine.
 *
 * Two synchronous 64-bit group reads produce one 128-bit DDR beat.  Compared
 * with the v1 serial pixel reader, the read side drops from nine clocks per
 * beat to three clocks per beat while retaining the 128-bit F2SDRAM port.
 */
module voxel_tile_flusher #(
    parameter integer WIDTH = 160,
    parameter integer HEIGHT = 96
) (
    input  logic         clk,
    input  logic         reset_n,

    input  logic         command_valid,
    output logic         command_ready,
    input  logic [7:0]   command_opcode,
    input  logic [15:0]  command_length_bytes,
    input  logic [255:0] command_data,

    output logic         fault_valid,
    output logic [31:0]  fault_code,
    output logic [31:0]  fault_address,

    output logic         busy,
    output logic [31:0]  beats_written,

    output logic [14:0]  tile_group_address,
    input  logic [63:0]  tile_group_colors,

    output logic [31:0]  wr_address,
    output logic         wr_write,
    output logic [127:0] wr_writedata,
    input  logic         wr_waitrequest
);
    localparam integer ROW_BEATS = (WIDTH * 2) / 16;
    localparam logic [7:0] OP_FLUSH = 8'h30;
    localparam logic [31:0] DDR_BYTES = 32'h4000_0000;
    localparam logic [31:0] FAULT_BAD_FLUSH = 32'h0000_0020;

    typedef enum logic [2:0] {
        S_IDLE, S_VALIDATE_SPAN, S_VALIDATE_END, S_VALIDATE_CHECK,
        S_READ_FIRST, S_READ_SECOND, S_CAPTURE_SECOND, S_WRITE
    } state_t;
    state_t state;

    logic [31:0] stride;
    logic [31:0] pending_dest;
    logic [31:0] pending_stride;
    logic [15:0] pending_reserved;
    logic [31:0] row_base;
    logic [8:0] row;
    logic [7:0] beat_in_row;
    logic [14:0] first_group;
    logic [127:0] beat_data;
    logic [33:0] pending_span;
    logic [33:0] pending_end;

    always_comb begin
        command_ready = (state == S_IDLE);
        busy = (state != S_IDLE);
        tile_group_address = first_group;
        if (state == S_READ_SECOND || state == S_CAPTURE_SECOND)
            tile_group_address = first_group + 1'b1;
        wr_write = (state == S_WRITE);
        wr_writedata = beat_data;
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state <= S_IDLE;
            stride <= 0;
            pending_dest <= 0;
            pending_stride <= 0;
            pending_reserved <= 0;
            pending_span <= 0;
            pending_end <= 0;
            row_base <= 0;
            row <= 0;
            beat_in_row <= 0;
            first_group <= 0;
            beat_data <= 0;
            beats_written <= 0;
            wr_address <= 0;
            fault_valid <= 1'b0;
            fault_code <= 0;
            fault_address <= 0;
        end else begin
            fault_valid <= 1'b0;
            case (state)
                S_IDLE: begin
                    if (command_valid && command_opcode == OP_FLUSH &&
                        command_length_bytes == 16) begin
                        /*
                         * Break the command-bus-to-range-check path.  The
                         * following validation cycle owns the multiply and
                         * bounds comparison.
                         */
                        pending_dest <= command_data[63:32];
                        pending_stride <= command_data[95:64];
                        pending_reserved <= command_data[95:80];
                        state <= S_VALIDATE_SPAN;
                    end
                end

                S_VALIDATE_SPAN: begin
                        pending_span <= pending_stride * (HEIGHT - 1);
                        state <= S_VALIDATE_END;
                end

                S_VALIDATE_END: begin
                        pending_end <= {2'b0, pending_dest} +
                                       pending_span + (WIDTH * 2);
                        state <= S_VALIDATE_CHECK;
                end

                S_VALIDATE_CHECK: begin
                        if (pending_dest[3:0] != 4'b0 ||
                            pending_stride[3:0] != 4'b0 ||
                            pending_reserved != 16'b0 ||
                            pending_stride < WIDTH * 2 ||
                            pending_dest >= DDR_BYTES ||
                            pending_end > {2'b0, DDR_BYTES}) begin
                            fault_code <= FAULT_BAD_FLUSH;
                            fault_address <= pending_dest;
                            fault_valid <= 1'b1;
                            state <= S_IDLE;
                        end else begin
                            stride <= pending_stride;
                            row_base <= pending_dest;
                            wr_address <= pending_dest;
                            row <= 0;
                            beat_in_row <= 0;
                            first_group <= 0;
                            state <= S_READ_FIRST;
                        end
                end

                S_READ_FIRST: begin
                    /* Address first_group is sampled by the tile RAM here. */
                    state <= S_READ_SECOND;
                end

                S_READ_SECOND: begin
                    /* Capture the first result while issuing first_group+1. */
                    beat_data[63:0] <= tile_group_colors;
                    state <= S_CAPTURE_SECOND;
                end

                S_CAPTURE_SECOND: begin
                    beat_data[127:64] <= tile_group_colors;
                    state <= S_WRITE;
                end

                S_WRITE: begin
                    if (!wr_waitrequest) begin
                        beats_written <= beats_written + 1'b1;
                        first_group <= first_group + 15'd2;
                        if (beat_in_row == ROW_BEATS - 1) begin
                            beat_in_row <= 0;
                            if (row == HEIGHT - 1) begin
                                state <= S_IDLE;
                            end else begin
                                row <= row + 1'b1;
                                row_base <= row_base + stride;
                                wr_address <= row_base + stride;
                                state <= S_READ_FIRST;
                            end
                        end else begin
                            beat_in_row <= beat_in_row + 1'b1;
                            wr_address <= wr_address + 16;
                            state <= S_READ_FIRST;
                        end
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    initial begin
        if ((WIDTH % 8) != 0)
            $error("voxel_tile_flusher WIDTH must be divisible by eight");
    end
endmodule
