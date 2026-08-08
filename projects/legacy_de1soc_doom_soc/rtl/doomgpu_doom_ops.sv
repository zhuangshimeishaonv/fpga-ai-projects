module doomgpu_doom_ops #(
    parameter int unsigned FRAME_WIDTH = 320,
    parameter int unsigned FRAME_HEIGHT = 200
) (
    input  logic         clk,
    input  logic         reset_n,
    input  logic         clear,

    input  logic         command_valid,
    output logic         command_ready,
    input  logic [511:0] command_data,

    input  logic [31:0]  arena_size,
    input  logic [31:0]  front_offset,
    input  logic [31:0]  back_offset,
    input  logic [31:0]  stride,

    output logic         mem_req_valid,
    input  logic         mem_req_ready,
    output logic         mem_req_write,
    output logic [31:0]  mem_req_offset,
    output logic [7:0]   mem_req_wdata,
    input  logic         mem_rsp_valid,
    input  logic [7:0]   mem_rsp_data,
    input  logic         mem_rsp_error,

    output logic         completion_valid,
    input  logic         completion_ready,
    output logic [31:0]  completion_fence,
    output logic [31:0]  completion_pixels,
    output logic [7:0]   completion_error,
    output logic         completion_irq,
    output logic         busy,
    output logic         halted
);
    timeunit 1ns;
    timeprecision 1ps;

    import doomgpu_pkg::*;

    localparam logic [15:0] USED_COPY       = 16'h00fb;
    localparam logic [15:0] USED_COLUMN     = 16'h5abb;
    localparam logic [15:0] USED_TRANSLATED = 16'h7abb;
    localparam logic [15:0] USED_FUZZ       = 16'h103b;
    localparam logic [15:0] USED_SPAN       = 16'h5fbb;

    localparam logic [7:0] FLAGS_TEXTURED =
        CMD_FLAG_DST_BACK_BUFFER |
        CMD_FLAG_TRANSPARENT_ZERO |
        CMD_FLAG_IRQ_ON_COMPLETE;
    localparam logic [7:0] FLAGS_FUZZ =
        CMD_FLAG_DST_BACK_BUFFER |
        CMD_FLAG_IRQ_ON_COMPLETE;
    localparam logic [7:0] FLAGS_COPY = FLAGS_FUZZ;

    localparam logic [16:0] FRAME_WIDTH_U17 = 17'(FRAME_WIDTH);
    localparam logic [16:0] FRAME_HEIGHT_U17 = 17'(FRAME_HEIGHT);
    localparam logic [16:0] FUZZ_SAFE_LAST_U17 = 17'(FRAME_HEIGHT - 2);

    typedef enum logic [4:0] {
        STATE_IDLE,
        STATE_VALIDATE_STATIC,
        STATE_COPY_PREPARE,
        STATE_VALIDATE_RANGES,
        STATE_DRY_RUN,
        STATE_MODULO_INIT,
        STATE_MODULO_ITERATE,
        STATE_SOURCE_REQUEST,
        STATE_SOURCE_RESPONSE,
        STATE_TRANSLATION_REQUEST,
        STATE_TRANSLATION_RESPONSE,
        STATE_COLORMAP_REQUEST,
        STATE_COLORMAP_RESPONSE,
        STATE_FUZZ_NEIGHBOR_REQUEST,
        STATE_FUZZ_NEIGHBOR_RESPONSE,
        STATE_FUZZ_MAP_REQUEST,
        STATE_FUZZ_MAP_RESPONSE,
        STATE_WRITE_REQUEST,
        STATE_ADVANCE,
        STATE_COMPLETE,
        STATE_DRAIN_RESPONSE,
        STATE_HALTED
    } state_t;

    state_t state;

    logic [511:0] command_latched;
    logic [31:0] arena_size_latched;
    logic [31:0] front_offset_latched;
    logic [31:0] back_offset_latched;
    logic [31:0] stride_latched;

    logic [16:0] samples_left;
    logic [15:0] current_x;
    logic [15:0] current_y;
    logic [15:0] current_src_x;
    logic [15:0] current_src_y;
    logic [31:0] accumulator_u;
    logic [31:0] accumulator_v;
    logic [31:0] packed_position;
    logic [31:0] packed_step;
    logic [5:0] fuzz_phase;
    logic [7:0] lookup_index;
    logic [7:0] output_pixel;
    logic sample_was_written;
    logic [31:0] pixels_written;
    logic read_outstanding;

    logic [16:0] dry_samples_left;
    logic [31:0] dry_v;
    logic [15:0] texture_index;
    logic        modulo_negative;
    logic [15:0] modulo_dividend;
    logic [16:0] modulo_remainder;
    logic [4:0]  modulo_iterations_left;

    logic [31:0] header_word;
    logic [31:0] src_offset_word;
    logic [31:0] xy_word;
    logic [31:0] wh_word;
    logic [31:0] src_xy_word;
    logic [31:0] src_stride_word;
    logic [31:0] u_start_word;
    logic [31:0] v_start_word;
    logic [31:0] u_step_word;
    logic [31:0] v_step_word;
    logic [31:0] aux0_word;
    logic [31:0] aux1_word;
    logic [31:0] aux2_word;
    logic [7:0] opcode;
    logic [7:0] command_flags;
    logic [15:0] command_x;
    logic [15:0] command_y;
    logic [15:0] command_width;
    logic [15:0] command_height;

    logic [16:0] rows_remaining;
    logic [16:0] columns_remaining;
    logic [16:0] copy_width_count;
    logic [16:0] copy_height_count;
    logic [31:0] copy_sample_count;
    logic [16:0] copy_width_latched;
    logic [16:0] copy_height_latched;
    logic [31:0] copy_sample_count_latched;
    logic copy_source_valid_latched;
    logic copy_nonoverlap_valid_latched;
    logic [16:0] column_sample_count;
    logic [16:0] span_sample_count;
    logic [16:0] fuzz_requested_last;
    logic [16:0] fuzz_first;
    logic [16:0] fuzz_last;
    logic [16:0] fuzz_sample_count;

    logic [31:0] selected_buffer_offset;
    logic selected_frame_valid;
    logic colormap_range_valid;
    logic translation_range_valid;
    logic fuzz_map_range_valid;
    logic column_range_valid;
    logic flat_range_valid;
    logic copy_source_valid;
    logic copy_nonoverlap_valid;
    logic [16:0] copy_source_last_x;
    logic [16:0] copy_source_last_y;
    logic [63:0] copy_source_first;
    logic [63:0] copy_source_last_exclusive;
    logic [63:0] selected_frame_end;

    logic signed [31:0] sample_integer;
    logic [15:0] sample_magnitude;
    logic [16:0] modulo_shifted_remainder;
    logic [16:0] modulo_next_remainder;
    logic [15:0] modulo_final_index;
    logic signed [63:0] source_address_signed;
    logic signed [31:0] dry_integer;
    logic signed [63:0] dry_address_signed;
    logic dry_address_valid;

    logic [5:0] span_tx;
    logic [5:0] span_ty;
    logic [12:0] span_spot;
    logic [15:0] fuzz_neighbor_y;

    logic request_state;
    logic request_address_negative;
    logic [63:0] request_address_wide;
    logic request_address_valid;

    function automatic logic range_valid(
        input logic [31:0] offset,
        input logic [31:0] length,
        input logic [31:0] size
    );
        logic [32:0] end_exclusive;
        begin
            end_exclusive = {1'b0, offset} + {1'b0, length};
            range_valid = (length != 32'd0) &&
                          !end_exclusive[32] &&
                          (end_exclusive <= {1'b0, size});
        end
    endfunction

    function automatic logic [63:0] frame_address(
        input logic [31:0] base,
        input logic [31:0] row_stride,
        input logic [15:0] x,
        input logic [15:0] y
    );
        logic [63:0] row_product;
        begin
            row_product = {48'd0, y} * {32'd0, row_stride};
            frame_address = {32'd0, base} + row_product + {48'd0, x};
        end
    endfunction

    function automatic logic frame_valid(
        input logic [31:0] base,
        input logic [31:0] row_stride,
        input logic [31:0] size
    );
        logic [63:0] last_byte;
        begin
            last_byte = frame_address(base, row_stride,
                                      16'(FRAME_WIDTH - 1),
                                      16'(FRAME_HEIGHT - 1));
            frame_valid = (row_stride >= 32'(FRAME_WIDTH)) &&
                          (last_byte[63:32] == 32'd0) &&
                          (last_byte < {32'd0, size});
        end
    endfunction

    function automatic logic rectangle_valid(
        input logic [31:0] base,
        input logic [31:0] row_stride,
        input logic [15:0] x,
        input logic [15:0] y,
        input logic [15:0] width,
        input logic [15:0] height,
        input logic [31:0] size
    );
        logic [16:0] last_x;
        logic [16:0] last_y;
        logic [63:0] last_byte;
        begin
            last_x = {1'b0, x} + {1'b0, width} - 17'd1;
            last_y = {1'b0, y} + {1'b0, height} - 17'd1;
            last_byte = frame_address(base, row_stride,
                                      last_x[15:0], last_y[15:0]);
            rectangle_valid = (width != 16'd0) && (height != 16'd0) &&
                              !last_x[16] && !last_y[16] &&
                              ({15'd0, last_x} < row_stride) &&
                              (last_byte[63:32] == 32'd0) &&
                              (last_byte < {32'd0, size});
        end
    endfunction

    function automatic logic fuzz_direction_plus(input logic [5:0] phase);
        begin
            case (phase)
                6'd1,  6'd3,  6'd6,  6'd9,  6'd13,
                6'd17, 6'd18, 6'd19, 6'd20, 6'd22,
                6'd23, 6'd28, 6'd30, 6'd33, 6'd34,
                6'd37, 6'd38, 6'd39, 6'd40, 6'd45,
                6'd48: fuzz_direction_plus = 1'b0;
                default: fuzz_direction_plus = 1'b1;
            endcase
        end
    endfunction

    assign header_word = cmd_word(command_latched, 0);
    assign src_offset_word = cmd_word(command_latched, 3);
    assign xy_word = cmd_word(command_latched, 4);
    assign wh_word = cmd_word(command_latched, 5);
    assign src_xy_word = cmd_word(command_latched, 6);
    assign src_stride_word = cmd_word(command_latched, 7);
    assign u_start_word = cmd_word(command_latched, 8);
    assign v_start_word = cmd_word(command_latched, 9);
    assign u_step_word = cmd_word(command_latched, 10);
    assign v_step_word = cmd_word(command_latched, 11);
    assign aux0_word = cmd_word(command_latched, 12);
    assign aux1_word = cmd_word(command_latched, 13);
    assign aux2_word = cmd_word(command_latched, 14);
    assign opcode = header_word[7:0];
    assign command_flags = header_word[15:8];
    assign command_x = packed_x(xy_word);
    assign command_y = packed_y(xy_word);
    assign command_width = packed_x(wh_word);
    assign command_height = packed_y(wh_word);

    always_comb begin
        rows_remaining = FRAME_HEIGHT_U17 - {1'b0, command_y};
        columns_remaining = FRAME_WIDTH_U17 - {1'b0, command_x};

        if ({1'b0, command_height} > rows_remaining)
            column_sample_count = rows_remaining;
        else
            column_sample_count = {1'b0, command_height};

        if ({1'b0, command_width} > columns_remaining)
            span_sample_count = columns_remaining;
        else
            span_sample_count = {1'b0, command_width};

        copy_width_count = span_sample_count;
        if ({1'b0, command_height} > rows_remaining)
            copy_height_count = rows_remaining;
        else
            copy_height_count = {1'b0, command_height};
        copy_sample_count = copy_width_count * copy_height_count;

        fuzz_requested_last = {1'b0, command_y} +
                              {1'b0, command_height} - 17'd1;
        fuzz_first = (command_y == 16'd0) ? 17'd1 :
                     {1'b0, command_y};
        fuzz_last = (fuzz_requested_last > FUZZ_SAFE_LAST_U17) ?
                    FUZZ_SAFE_LAST_U17 : fuzz_requested_last;
        if (fuzz_last >= fuzz_first)
            fuzz_sample_count = fuzz_last - fuzz_first + 17'd1;
        else
            fuzz_sample_count = 17'd0;
    end

    assign selected_buffer_offset = command_flags[0] ?
                                    back_offset_latched :
                                    front_offset_latched;
    assign selected_frame_valid = frame_valid(selected_buffer_offset,
                                              stride_latched,
                                              arena_size_latched);
    assign colormap_range_valid = (aux0_word[7:0] == 8'd0) &&
                                  range_valid(aux0_word, 32'd256,
                                              arena_size_latched);
    assign translation_range_valid = (aux1_word[7:0] == 8'd0) &&
                                     range_valid(aux1_word, 32'd256,
                                                 arena_size_latched);
    assign fuzz_map_range_valid = (src_offset_word[7:0] == 8'd0) &&
                                  range_valid(src_offset_word, 32'd256,
                                              arena_size_latched);
    assign column_range_valid = range_valid(
        src_offset_word, {16'd0, aux2_word[15:0]}, arena_size_latched);
    assign flat_range_valid = (src_offset_word[5:0] == 6'd0) &&
                              range_valid(src_offset_word, 32'd4096,
                                          arena_size_latched);
    assign copy_source_valid = rectangle_valid(
        src_offset_word, src_stride_word,
        packed_x(src_xy_word), packed_y(src_xy_word),
        copy_width_latched[15:0], copy_height_latched[15:0],
        arena_size_latched);
    assign copy_source_last_x = {1'b0, packed_x(src_xy_word)} +
                                copy_width_latched - 17'd1;
    assign copy_source_last_y = {1'b0, packed_y(src_xy_word)} +
                                copy_height_latched - 17'd1;
    assign copy_source_first = frame_address(
        src_offset_word, src_stride_word,
        packed_x(src_xy_word), packed_y(src_xy_word));
    assign copy_source_last_exclusive = frame_address(
        src_offset_word, src_stride_word,
        copy_source_last_x[15:0], copy_source_last_y[15:0]) + 64'd1;
    assign selected_frame_end = {32'd0, selected_buffer_offset} +
                                64'(FRAME_WIDTH * FRAME_HEIGHT);
    assign copy_nonoverlap_valid =
        (copy_source_last_exclusive <= {32'd0, selected_buffer_offset}) ||
        (selected_frame_end <= copy_source_first);

    always_comb begin
        sample_integer = $signed(accumulator_v) >>> 16;
        if (sample_integer[31])
            sample_magnitude = (~sample_integer[15:0]) + 16'd1;
        else
            sample_magnitude = sample_integer[15:0];

        modulo_shifted_remainder =
            {modulo_remainder[15:0], modulo_dividend[15]};
        if (modulo_shifted_remainder >= {1'b0, aux2_word[15:0]})
            modulo_next_remainder = modulo_shifted_remainder -
                                    {1'b0, aux2_word[15:0]};
        else
            modulo_next_remainder = modulo_shifted_remainder;

        if (modulo_negative && (modulo_next_remainder != 17'd0))
            modulo_final_index = aux2_word[15:0] -
                                 modulo_next_remainder[15:0];
        else
            modulo_final_index = modulo_next_remainder[15:0];

        source_address_signed = $signed({32'd0, src_offset_word});
        if (opcode == OP_COPY_RECT) begin
            source_address_signed = $signed(frame_address(
                src_offset_word, src_stride_word,
                current_src_x, current_src_y));
        end else if ((opcode == OP_DRAW_COLUMN) ||
            (opcode == OP_DRAW_COLUMN_TRANSLATED)) begin
            if (aux2_word[15:0] == 16'd0)
                source_address_signed =
                    $signed({32'd0, src_offset_word}) +
                    $signed({{32{sample_integer[31]}}, sample_integer});
            else
                source_address_signed =
                    $signed({32'd0, src_offset_word}) +
                    $signed({48'd0, texture_index});
        end else if (opcode == OP_DRAW_SPAN) begin
            source_address_signed =
                $signed({32'd0, src_offset_word}) +
                $signed({51'd0, span_spot});
        end
    end

    always_comb begin
        dry_integer = $signed(dry_v) >>> 16;
        dry_address_signed =
            $signed({32'd0, src_offset_word}) +
            $signed({{32{dry_integer[31]}}, dry_integer});
        dry_address_valid = (dry_address_signed >= 0) &&
                            (dry_address_signed[63:32] == 32'd0) &&
                            (dry_address_signed[31:0] < arena_size_latched);
    end

    always_comb begin
        if (aux2_word[0]) begin
            span_tx = packed_position[31:26];
            span_ty = packed_position[15:10];
        end else begin
            span_tx = accumulator_u[21:16];
            span_ty = accumulator_v[21:16];
        end
        span_spot = {span_ty, 6'd0} + {7'd0, span_tx};

        if (fuzz_direction_plus(fuzz_phase))
            fuzz_neighbor_y = current_y + 16'd1;
        else
            fuzz_neighbor_y = current_y - 16'd1;
    end

    always_comb begin
        request_state = 1'b1;
        request_address_negative = 1'b0;
        request_address_wide = 64'd0;
        mem_req_write = 1'b0;
        mem_req_wdata = output_pixel;

        case (state)
            STATE_SOURCE_REQUEST: begin
                request_address_negative = (source_address_signed < 0);
                request_address_wide = $unsigned(source_address_signed);
            end
            STATE_TRANSLATION_REQUEST:
                request_address_wide = {32'd0, aux1_word} +
                                       {56'd0, lookup_index};
            STATE_COLORMAP_REQUEST:
                request_address_wide = {32'd0, aux0_word} +
                                       {56'd0, lookup_index};
            STATE_FUZZ_NEIGHBOR_REQUEST:
                request_address_wide = frame_address(
                    selected_buffer_offset, stride_latched,
                    current_x, fuzz_neighbor_y);
            STATE_FUZZ_MAP_REQUEST:
                request_address_wide = {32'd0, src_offset_word} +
                                       {56'd0, lookup_index};
            STATE_WRITE_REQUEST: begin
                request_address_wide = frame_address(
                    selected_buffer_offset, stride_latched,
                    current_x, current_y);
                mem_req_write = 1'b1;
            end
            default: request_state = 1'b0;
        endcase

        request_address_valid = request_state &&
                                !request_address_negative &&
                                (request_address_wide[63:32] == 32'd0) &&
                                (request_address_wide[31:0] <
                                 arena_size_latched);
        mem_req_offset = request_address_wide[31:0];
        mem_req_valid = request_state && request_address_valid && !clear;
    end

    assign command_ready = (state == STATE_IDLE);
    assign completion_valid = (state == STATE_COMPLETE);
    assign halted = (state == STATE_HALTED);
    assign busy = (state != STATE_IDLE) &&
                  (state != STATE_COMPLETE) &&
                  (state != STATE_HALTED);

    initial begin
        if ((FRAME_WIDTH != 320) || (FRAME_HEIGHT != 200))
            $error("doomgpu_doom_ops implements the fixed 320x200 ABI");
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state <= STATE_IDLE;
            command_latched <= '0;
            arena_size_latched <= '0;
            front_offset_latched <= '0;
            back_offset_latched <= '0;
            stride_latched <= '0;
            samples_left <= '0;
            current_x <= '0;
            current_y <= '0;
            current_src_x <= '0;
            current_src_y <= '0;
            accumulator_u <= '0;
            accumulator_v <= '0;
            packed_position <= '0;
            packed_step <= '0;
            fuzz_phase <= '0;
            lookup_index <= '0;
            output_pixel <= '0;
            sample_was_written <= 1'b0;
            pixels_written <= '0;
            read_outstanding <= 1'b0;
            dry_samples_left <= '0;
            dry_v <= '0;
            texture_index <= '0;
            modulo_negative <= 1'b0;
            modulo_dividend <= '0;
            modulo_remainder <= '0;
            modulo_iterations_left <= '0;
            copy_width_latched <= '0;
            copy_height_latched <= '0;
            copy_sample_count_latched <= '0;
            copy_source_valid_latched <= 1'b0;
            copy_nonoverlap_valid_latched <= 1'b0;
            completion_fence <= '0;
            completion_pixels <= '0;
            completion_error <= ERR_NONE;
            completion_irq <= 1'b0;
        end else if (clear) begin
            if (read_outstanding && !mem_rsp_valid) begin
                state <= STATE_DRAIN_RESPONSE;
                read_outstanding <= 1'b1;
            end else begin
                state <= STATE_IDLE;
                read_outstanding <= 1'b0;
            end
            command_latched <= '0;
            arena_size_latched <= '0;
            front_offset_latched <= '0;
            back_offset_latched <= '0;
            stride_latched <= '0;
            samples_left <= '0;
            current_x <= '0;
            current_y <= '0;
            current_src_x <= '0;
            current_src_y <= '0;
            accumulator_u <= '0;
            accumulator_v <= '0;
            packed_position <= '0;
            packed_step <= '0;
            fuzz_phase <= '0;
            lookup_index <= '0;
            output_pixel <= '0;
            sample_was_written <= 1'b0;
            pixels_written <= '0;
            dry_samples_left <= '0;
            dry_v <= '0;
            texture_index <= '0;
            modulo_negative <= 1'b0;
            modulo_dividend <= '0;
            modulo_remainder <= '0;
            modulo_iterations_left <= '0;
            copy_width_latched <= '0;
            copy_height_latched <= '0;
            copy_sample_count_latched <= '0;
            copy_source_valid_latched <= 1'b0;
            copy_nonoverlap_valid_latched <= 1'b0;
            completion_fence <= '0;
            completion_pixels <= '0;
            completion_error <= ERR_NONE;
            completion_irq <= 1'b0;
        end else begin
            case (state)
                STATE_IDLE: begin
                    completion_pixels <= 32'd0;
                    completion_error <= ERR_NONE;
                    completion_irq <= 1'b0;
                    pixels_written <= 32'd0;
                    sample_was_written <= 1'b0;
                    if (command_valid && command_ready) begin
                        command_latched <= command_data;
                        arena_size_latched <= arena_size;
                        front_offset_latched <= front_offset;
                        back_offset_latched <= back_offset;
                        stride_latched <= stride;
                        completion_fence <= cmd_word(command_data, 1);
                        state <= STATE_VALIDATE_STATIC;
                    end
                end

                STATE_VALIDATE_STATIC: begin
                    if (header_word[31:16] != 16'd0) begin
                        completion_error <= ERR_BAD_RESERVED;
                        state <= STATE_COMPLETE;
                    end else if ((opcode != OP_COPY_RECT) &&
                                 (opcode != OP_DRAW_COLUMN) &&
                                 (opcode != OP_DRAW_COLUMN_TRANSLATED) &&
                                 (opcode != OP_DRAW_COLUMN_FUZZ) &&
                                 (opcode != OP_DRAW_SPAN)) begin
                        completion_error <= ERR_BAD_OPCODE;
                        state <= STATE_COMPLETE;
                    end else begin
                        case (opcode)
                            OP_COPY_RECT: begin
                                if ((command_flags & ~FLAGS_COPY) != 8'd0) begin
                                    completion_error <= ERR_BAD_FLAGS;
                                    state <= STATE_COMPLETE;
                                end else if (unused_command_words_nonzero(
                                                 command_latched,
                                                 USED_COPY)) begin
                                    completion_error <= ERR_BAD_RESERVED;
                                    state <= STATE_COMPLETE;
                                end else if ((command_width == 16'd0) ||
                                             (command_height == 16'd0) ||
                                             (command_x >= FRAME_WIDTH) ||
                                             (command_y >= FRAME_HEIGHT) ||
                                             (src_stride_word == 32'd0)) begin
                                    completion_error <= ERR_BAD_DIMENSION;
                                    state <= STATE_COMPLETE;
                                end else begin
                                    copy_width_latched <= copy_width_count;
                                    copy_height_latched <= copy_height_count;
                                    copy_sample_count_latched <=
                                        copy_sample_count;
                                    state <= STATE_COPY_PREPARE;
                                end
                            end

                            OP_DRAW_COLUMN: begin
                                if ((command_flags & ~FLAGS_TEXTURED) != 8'd0) begin
                                    completion_error <= ERR_BAD_FLAGS;
                                    state <= STATE_COMPLETE;
                                end else if (unused_command_words_nonzero(
                                                 command_latched,
                                                 USED_COLUMN) ||
                                             (aux2_word[31:16] != 16'd0)) begin
                                    completion_error <= ERR_BAD_RESERVED;
                                    state <= STATE_COMPLETE;
                                end else if ((command_width != 16'd1) ||
                                             (command_height == 16'd0) ||
                                             (command_x >= FRAME_WIDTH) ||
                                             (command_y >= FRAME_HEIGHT) ||
                                             (src_stride_word != 32'd1)) begin
                                    completion_error <= ERR_BAD_DIMENSION;
                                    state <= STATE_COMPLETE;
                                end else begin
                                    state <= STATE_VALIDATE_RANGES;
                                end
                            end

                            OP_DRAW_COLUMN_TRANSLATED: begin
                                if ((command_flags & ~FLAGS_TEXTURED) != 8'd0) begin
                                    completion_error <= ERR_BAD_FLAGS;
                                    state <= STATE_COMPLETE;
                                end else if (unused_command_words_nonzero(
                                                 command_latched,
                                                 USED_TRANSLATED) ||
                                             (aux2_word[31:16] != 16'd0)) begin
                                    completion_error <= ERR_BAD_RESERVED;
                                    state <= STATE_COMPLETE;
                                end else if ((command_width != 16'd1) ||
                                             (command_height == 16'd0) ||
                                             (command_x >= FRAME_WIDTH) ||
                                             (command_y >= FRAME_HEIGHT) ||
                                             (src_stride_word != 32'd1)) begin
                                    completion_error <= ERR_BAD_DIMENSION;
                                    state <= STATE_COMPLETE;
                                end else begin
                                    state <= STATE_VALIDATE_RANGES;
                                end
                            end

                            OP_DRAW_COLUMN_FUZZ: begin
                                if ((command_flags & ~FLAGS_FUZZ) != 8'd0) begin
                                    completion_error <= ERR_BAD_FLAGS;
                                    state <= STATE_COMPLETE;
                                end else if (unused_command_words_nonzero(
                                                 command_latched,
                                                 USED_FUZZ) ||
                                             (aux0_word[31:6] != 26'd0)) begin
                                    completion_error <= ERR_BAD_RESERVED;
                                    state <= STATE_COMPLETE;
                                end else if ((command_width != 16'd1) ||
                                             (command_height == 16'd0) ||
                                             (command_x >= FRAME_WIDTH) ||
                                             (command_y >= FRAME_HEIGHT) ||
                                             (aux0_word[5:0] >= 6'd50)) begin
                                    completion_error <= ERR_BAD_DIMENSION;
                                    state <= STATE_COMPLETE;
                                end else begin
                                    state <= STATE_VALIDATE_RANGES;
                                end
                            end

                            default: begin
                                if ((command_flags & ~FLAGS_TEXTURED) != 8'd0) begin
                                    completion_error <= ERR_BAD_FLAGS;
                                    state <= STATE_COMPLETE;
                                end else if (unused_command_words_nonzero(
                                                 command_latched,
                                                 USED_SPAN) ||
                                             (aux2_word[31:1] != 31'd0)) begin
                                    completion_error <= ERR_BAD_RESERVED;
                                    state <= STATE_COMPLETE;
                                end else if ((command_width == 16'd0) ||
                                             (command_height != 16'd1) ||
                                             (command_x >= FRAME_WIDTH) ||
                                             (command_y >= FRAME_HEIGHT) ||
                                             (src_stride_word != 32'd64)) begin
                                    completion_error <= ERR_BAD_DIMENSION;
                                    state <= STATE_COMPLETE;
                                end else begin
                                    state <= STATE_VALIDATE_RANGES;
                                end
                            end
                        endcase
                    end
                end

                STATE_COPY_PREPARE: begin
                    copy_source_valid_latched <= copy_source_valid;
                    copy_nonoverlap_valid_latched <= copy_nonoverlap_valid;
                    state <= STATE_VALIDATE_RANGES;
                end

                STATE_VALIDATE_RANGES: begin
                    if (!selected_frame_valid) begin
                        completion_error <= ERR_DMA_BOUNDS;
                        state <= STATE_COMPLETE;
                    end else begin
                        case (opcode)
                            OP_COPY_RECT: begin
                                if (!copy_source_valid_latched ||
                                    !copy_nonoverlap_valid_latched) begin
                                    completion_error <= ERR_DMA_BOUNDS;
                                    state <= STATE_COMPLETE;
                                end else begin
                                    samples_left <=
                                        copy_sample_count_latched[16:0];
                                    current_x <= command_x;
                                    current_y <= command_y;
                                    current_src_x <= packed_x(src_xy_word);
                                    current_src_y <= packed_y(src_xy_word);
                                    state <= STATE_SOURCE_REQUEST;
                                end
                            end

                            OP_DRAW_COLUMN: begin
                                if (!colormap_range_valid ||
                                    ((aux2_word[15:0] != 16'd0) &&
                                     !column_range_valid)) begin
                                    completion_error <= ERR_DMA_BOUNDS;
                                    state <= STATE_COMPLETE;
                                end else if (aux2_word[15:0] == 16'd0) begin
                                    dry_samples_left <= column_sample_count;
                                    dry_v <= v_start_word;
                                    state <= STATE_DRY_RUN;
                                end else begin
                                    samples_left <= column_sample_count;
                                    current_x <= command_x;
                                    current_y <= command_y;
                                    accumulator_v <= v_start_word;
                                    state <= STATE_MODULO_INIT;
                                end
                            end

                            OP_DRAW_COLUMN_TRANSLATED: begin
                                if (!colormap_range_valid ||
                                    !translation_range_valid ||
                                    ((aux2_word[15:0] != 16'd0) &&
                                     !column_range_valid)) begin
                                    completion_error <= ERR_DMA_BOUNDS;
                                    state <= STATE_COMPLETE;
                                end else if (aux2_word[15:0] == 16'd0) begin
                                    dry_samples_left <= column_sample_count;
                                    dry_v <= v_start_word;
                                    state <= STATE_DRY_RUN;
                                end else begin
                                    samples_left <= column_sample_count;
                                    current_x <= command_x;
                                    current_y <= command_y;
                                    accumulator_v <= v_start_word;
                                    state <= STATE_MODULO_INIT;
                                end
                            end

                            OP_DRAW_COLUMN_FUZZ: begin
                                if (!fuzz_map_range_valid) begin
                                    completion_error <= ERR_DMA_BOUNDS;
                                    state <= STATE_COMPLETE;
                                end else if (fuzz_sample_count == 17'd0) begin
                                    completion_pixels <= 32'd0;
                                    completion_irq <= command_flags[2];
                                    state <= STATE_COMPLETE;
                                end else begin
                                    samples_left <= fuzz_sample_count;
                                    current_x <= command_x;
                                    current_y <= fuzz_first[15:0];
                                    fuzz_phase <= aux0_word[5:0];
                                    state <= STATE_FUZZ_NEIGHBOR_REQUEST;
                                end
                            end

                            default: begin
                                if (!colormap_range_valid ||
                                    !flat_range_valid) begin
                                    completion_error <= ERR_DMA_BOUNDS;
                                    state <= STATE_COMPLETE;
                                end else begin
                                    samples_left <= span_sample_count;
                                    current_x <= command_x;
                                    current_y <= command_y;
                                    accumulator_u <= u_start_word;
                                    accumulator_v <= v_start_word;
                                    packed_position <=
                                        ((u_start_word << 10) & 32'hffff0000) |
                                        ((v_start_word >> 6) & 32'h0000ffff);
                                    packed_step <=
                                        ((u_step_word << 10) & 32'hffff0000) |
                                        ((v_step_word >> 6) & 32'h0000ffff);
                                    state <= STATE_SOURCE_REQUEST;
                                end
                            end
                        endcase
                    end
                end

                STATE_DRY_RUN: begin
                    if (!dry_address_valid) begin
                        completion_error <= ERR_DMA_BOUNDS;
                        completion_pixels <= 32'd0;
                        state <= STATE_COMPLETE;
                    end else if (dry_samples_left == 17'd1) begin
                        samples_left <= column_sample_count;
                        current_x <= command_x;
                        current_y <= command_y;
                        accumulator_v <= v_start_word;
                        state <= STATE_SOURCE_REQUEST;
                    end else begin
                        dry_samples_left <= dry_samples_left - 17'd1;
                        dry_v <= dry_v + v_step_word;
                    end
                end

                // Restoring unsigned remainder, one dividend bit per cycle.
                // sample_integer is ASR16(frac), so its magnitude always fits
                // in 16 bits.  For a negative value, mathematical floor-mod
                // is zero for an exact division and H-remainder otherwise.
                STATE_MODULO_INIT: begin
                    modulo_negative <= sample_integer[31];
                    modulo_dividend <= sample_magnitude;
                    modulo_remainder <= 17'd0;
                    modulo_iterations_left <= 5'd16;
                    state <= STATE_MODULO_ITERATE;
                end

                STATE_MODULO_ITERATE: begin
                    modulo_dividend <= {modulo_dividend[14:0], 1'b0};
                    modulo_remainder <= modulo_next_remainder;
                    if (modulo_iterations_left == 5'd1) begin
                        texture_index <= modulo_final_index;
                        modulo_iterations_left <= 5'd0;
                        state <= STATE_SOURCE_REQUEST;
                    end else begin
                        modulo_iterations_left <=
                            modulo_iterations_left - 5'd1;
                    end
                end

                STATE_SOURCE_REQUEST: begin
                    if (!request_address_valid) begin
                        completion_error <= ERR_DMA_BOUNDS;
                        completion_pixels <= pixels_written;
                        state <= STATE_COMPLETE;
                    end else if (mem_req_ready) begin
                        read_outstanding <= 1'b1;
                        state <= STATE_SOURCE_RESPONSE;
                    end
                end

                STATE_SOURCE_RESPONSE: begin
                    if (mem_rsp_valid) begin
                        read_outstanding <= 1'b0;
                        if (mem_rsp_error) begin
                            completion_error <= ERR_DMA_BOUNDS;
                            completion_pixels <= pixels_written;
                            state <= STATE_COMPLETE;
                        end else if (opcode == OP_COPY_RECT) begin
                            output_pixel <= mem_rsp_data;
                            state <= STATE_WRITE_REQUEST;
                        end else if (command_flags[1] &&
                                     (mem_rsp_data == 8'd0)) begin
                            sample_was_written <= 1'b0;
                            state <= STATE_ADVANCE;
                        end else begin
                            lookup_index <= mem_rsp_data;
                            if (opcode == OP_DRAW_COLUMN_TRANSLATED)
                                state <= STATE_TRANSLATION_REQUEST;
                            else
                                state <= STATE_COLORMAP_REQUEST;
                        end
                    end
                end

                STATE_TRANSLATION_REQUEST: begin
                    if (!request_address_valid) begin
                        completion_error <= ERR_DMA_BOUNDS;
                        completion_pixels <= pixels_written;
                        state <= STATE_COMPLETE;
                    end else if (mem_req_ready) begin
                        read_outstanding <= 1'b1;
                        state <= STATE_TRANSLATION_RESPONSE;
                    end
                end

                STATE_TRANSLATION_RESPONSE: begin
                    if (mem_rsp_valid) begin
                        read_outstanding <= 1'b0;
                        if (mem_rsp_error) begin
                            completion_error <= ERR_DMA_BOUNDS;
                            completion_pixels <= pixels_written;
                            state <= STATE_COMPLETE;
                        end else begin
                            lookup_index <= mem_rsp_data;
                            state <= STATE_COLORMAP_REQUEST;
                        end
                    end
                end

                STATE_COLORMAP_REQUEST: begin
                    if (!request_address_valid) begin
                        completion_error <= ERR_DMA_BOUNDS;
                        completion_pixels <= pixels_written;
                        state <= STATE_COMPLETE;
                    end else if (mem_req_ready) begin
                        read_outstanding <= 1'b1;
                        state <= STATE_COLORMAP_RESPONSE;
                    end
                end

                STATE_COLORMAP_RESPONSE: begin
                    if (mem_rsp_valid) begin
                        read_outstanding <= 1'b0;
                        if (mem_rsp_error) begin
                            completion_error <= ERR_DMA_BOUNDS;
                            completion_pixels <= pixels_written;
                            state <= STATE_COMPLETE;
                        end else begin
                            output_pixel <= mem_rsp_data;
                            state <= STATE_WRITE_REQUEST;
                        end
                    end
                end

                STATE_FUZZ_NEIGHBOR_REQUEST: begin
                    if (!request_address_valid) begin
                        completion_error <= ERR_DMA_BOUNDS;
                        completion_pixels <= pixels_written;
                        state <= STATE_COMPLETE;
                    end else if (mem_req_ready) begin
                        read_outstanding <= 1'b1;
                        state <= STATE_FUZZ_NEIGHBOR_RESPONSE;
                    end
                end

                STATE_FUZZ_NEIGHBOR_RESPONSE: begin
                    if (mem_rsp_valid) begin
                        read_outstanding <= 1'b0;
                        if (mem_rsp_error) begin
                            completion_error <= ERR_DMA_BOUNDS;
                            completion_pixels <= pixels_written;
                            state <= STATE_COMPLETE;
                        end else begin
                            lookup_index <= mem_rsp_data;
                            state <= STATE_FUZZ_MAP_REQUEST;
                        end
                    end
                end

                STATE_FUZZ_MAP_REQUEST: begin
                    if (!request_address_valid) begin
                        completion_error <= ERR_DMA_BOUNDS;
                        completion_pixels <= pixels_written;
                        state <= STATE_COMPLETE;
                    end else if (mem_req_ready) begin
                        read_outstanding <= 1'b1;
                        state <= STATE_FUZZ_MAP_RESPONSE;
                    end
                end

                STATE_FUZZ_MAP_RESPONSE: begin
                    if (mem_rsp_valid) begin
                        read_outstanding <= 1'b0;
                        if (mem_rsp_error) begin
                            completion_error <= ERR_DMA_BOUNDS;
                            completion_pixels <= pixels_written;
                            state <= STATE_COMPLETE;
                        end else begin
                            output_pixel <= mem_rsp_data;
                            state <= STATE_WRITE_REQUEST;
                        end
                    end
                end

                STATE_WRITE_REQUEST: begin
                    if (!request_address_valid) begin
                        completion_error <= ERR_DMA_BOUNDS;
                        completion_pixels <= pixels_written;
                        state <= STATE_COMPLETE;
                    end else if (mem_req_ready) begin
                        sample_was_written <= 1'b1;
                        state <= STATE_ADVANCE;
                    end
                end

                STATE_ADVANCE: begin
                    if (sample_was_written)
                        pixels_written <= pixels_written + 32'd1;

                    if (samples_left == 17'd1) begin
                        if (sample_was_written)
                            completion_pixels <= pixels_written + 32'd1;
                        else
                            completion_pixels <= pixels_written;
                        completion_irq <= command_flags[2];
                        state <= STATE_COMPLETE;
                    end else begin
                        samples_left <= samples_left - 17'd1;
                        case (opcode)
                            OP_COPY_RECT: begin
                                if ((current_x + 16'd1) >=
                                    (command_x + copy_width_count[15:0])) begin
                                    current_x <= command_x;
                                    current_y <= current_y + 16'd1;
                                    current_src_x <= packed_x(src_xy_word);
                                    current_src_y <= current_src_y + 16'd1;
                                end else begin
                                    current_x <= current_x + 16'd1;
                                    current_src_x <= current_src_x + 16'd1;
                                end
                                state <= STATE_SOURCE_REQUEST;
                            end

                            OP_DRAW_COLUMN,
                            OP_DRAW_COLUMN_TRANSLATED: begin
                                current_y <= current_y + 16'd1;
                                accumulator_v <= accumulator_v + v_step_word;
                                if (aux2_word[15:0] == 16'd0)
                                    state <= STATE_SOURCE_REQUEST;
                                else
                                    state <= STATE_MODULO_INIT;
                            end
                            OP_DRAW_COLUMN_FUZZ: begin
                                current_y <= current_y + 16'd1;
                                if (fuzz_phase == 6'd49)
                                    fuzz_phase <= 6'd0;
                                else
                                    fuzz_phase <= fuzz_phase + 6'd1;
                                state <= STATE_FUZZ_NEIGHBOR_REQUEST;
                            end
                            default: begin
                                current_x <= current_x + 16'd1;
                                if (aux2_word[0])
                                    packed_position <= packed_position +
                                                       packed_step;
                                else begin
                                    accumulator_u <= accumulator_u +
                                                     u_step_word;
                                    accumulator_v <= accumulator_v +
                                                     v_step_word;
                                end
                                state <= STATE_SOURCE_REQUEST;
                            end
                        endcase
                    end
                end

                STATE_COMPLETE: begin
                    if (completion_valid && completion_ready) begin
                        if (completion_error == ERR_NONE)
                            state <= STATE_IDLE;
                        else
                            state <= STATE_HALTED;
                    end
                end

                STATE_DRAIN_RESPONSE: begin
                    if (mem_rsp_valid) begin
                        read_outstanding <= 1'b0;
                        state <= STATE_IDLE;
                    end
                end

                STATE_HALTED: state <= STATE_HALTED;

                default: begin
                    completion_error <= ERR_RING_STATE;
                    completion_pixels <= pixels_written;
                    completion_irq <= 1'b0;
                    state <= STATE_COMPLETE;
                end
            endcase
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge clk) begin
        if (reset_n && !clear && mem_req_valid) begin
            assert (request_address_valid)
                else $fatal(1, "doom ops exposed an unchecked memory request");
            assert (mem_req_offset < arena_size_latched)
                else $fatal(1, "doom ops exposed an out-of-arena request");
        end
    end
`endif
endmodule
