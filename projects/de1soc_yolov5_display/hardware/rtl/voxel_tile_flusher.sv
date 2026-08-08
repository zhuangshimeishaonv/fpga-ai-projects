`timescale 1ns/1ps

/*
 * Four-bank tile flush engine.
 *
 * Two synchronous 64-bit group reads produce one 128-bit DDR beat. An
 * eight-entry ALM-register FIFO decouples tile RAM reads from F2SDRAM writes:
 * the producer continues filling while accepted DDR writes drain in parallel.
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
    input  logic [511:0] command_data,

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
        S_ACTIVE
    } state_t;
    state_t state;

    typedef enum logic [1:0] {
        P_READ_FIRST, P_READ_SECOND, P_CAPTURE_SECOND
    } producer_state_t;
    producer_state_t producer_state;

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
    logic producer_done;

    logic [127:0] write_fifo_data [0:7];
    logic [31:0] write_fifo_address [0:7];
    logic [2:0] write_fifo_wr_ptr;
    logic [2:0] write_fifo_rd_ptr;
    logic [3:0] write_fifo_count;
    logic fifo_push;
    logic fifo_pop;

    always_comb begin
        command_ready = (state == S_IDLE);
        busy = (state != S_IDLE);
        tile_group_address = first_group;
        if (state == S_ACTIVE &&
            (producer_state == P_READ_SECOND ||
             producer_state == P_CAPTURE_SECOND))
            tile_group_address = first_group + 1'b1;
        wr_write = (write_fifo_count != 0);
        wr_writedata = write_fifo_data[write_fifo_rd_ptr];
        wr_address = write_fifo_address[write_fifo_rd_ptr];
        fifo_push = (state == S_ACTIVE) && !producer_done &&
                    (producer_state == P_CAPTURE_SECOND) &&
                    (write_fifo_count < 8);
        fifo_pop = wr_write && !wr_waitrequest;
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state <= S_IDLE;
            producer_state <= P_READ_FIRST;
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
            producer_done <= 1'b0;
            write_fifo_wr_ptr <= 0;
            write_fifo_rd_ptr <= 0;
            write_fifo_count <= 0;
            fault_valid <= 1'b0;
            fault_code <= 0;
            fault_address <= 0;
        end else begin
            fault_valid <= 1'b0;

            if (fifo_push) begin
                write_fifo_data[write_fifo_wr_ptr] <=
                    {tile_group_colors, beat_data[63:0]};
                write_fifo_address[write_fifo_wr_ptr] <=
                    row_base + ({23'b0, beat_in_row} << 4);
                write_fifo_wr_ptr <= write_fifo_wr_ptr + 1'b1;
            end
            if (fifo_pop) begin
                write_fifo_rd_ptr <= write_fifo_rd_ptr + 1'b1;
                beats_written <= beats_written + 1'b1;
            end
            case ({fifo_push, fifo_pop})
                2'b10: write_fifo_count <= write_fifo_count + 1'b1;
                2'b01: write_fifo_count <= write_fifo_count - 1'b1;
                default: begin end
            endcase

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
                            row <= 0;
                            beat_in_row <= 0;
                            first_group <= 0;
                            producer_state <= P_READ_FIRST;
                            producer_done <= 1'b0;
                            write_fifo_wr_ptr <= 0;
                            write_fifo_rd_ptr <= 0;
                            write_fifo_count <= 0;
                            state <= S_ACTIVE;
                        end
                end

                S_ACTIVE: begin
                    case (producer_state)
                        P_READ_FIRST:
                            producer_state <= P_READ_SECOND;

                        P_READ_SECOND: begin
                            beat_data[63:0] <= tile_group_colors;
                            producer_state <= P_CAPTURE_SECOND;
                        end

                        P_CAPTURE_SECOND: begin
                            if (fifo_push) begin
                        first_group <= first_group + 15'd2;
                        if (beat_in_row == ROW_BEATS - 1) begin
                            beat_in_row <= 0;
                            if (row == HEIGHT - 1) begin
                                            producer_done <= 1'b1;
                            end else begin
                                row <= row + 1'b1;
                                row_base <= row_base + stride;
                                            producer_state <= P_READ_FIRST;
                            end
                        end else begin
                            beat_in_row <= beat_in_row + 1'b1;
                                        producer_state <= P_READ_FIRST;
                                    end
                        end
                        end

                        default:
                            producer_state <= P_READ_FIRST;
                    endcase

                    if (producer_done && write_fifo_count == 0)
                        state <= S_IDLE;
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
