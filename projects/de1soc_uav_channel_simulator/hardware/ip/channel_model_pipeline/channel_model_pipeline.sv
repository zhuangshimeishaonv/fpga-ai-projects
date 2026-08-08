/*
 * IEEE-754 binary32 channel-model batch accelerator.
 *
 * OP_FILTER reproduces the original C loop order:
 *   product = RN32(weight * sample)
 *   acc     = RN32(acc + product)
 *   result  = RN32(acc / edge_denominator)
 * OP_ALTITUDE reproduces high*weight_h + low*weight_l with two separately
 * rounded multiplies followed by one rounded add.  All DDR words are native
 * binary32 bit patterns; no block scaling or fixed-point quantization occurs.
 *
 * The official altera_fp_functions instances live beside this component in
 * Platform Designer.  They are generated for a 200 MHz Cyclone-V target and
 * clocked here at 100 MHz; the extra registers improve placement margin while
 * retaining correct rounding (nearest, ties to even).
 */
module channel_model_pipeline (
    input  logic        clk,
    input  logic        reset_n,

    input  logic [6:0]  avs_address,
    input  logic        avs_read,
    input  logic        avs_write,
    input  logic [31:0] avs_writedata,
    input  logic [3:0]  avs_byteenable,
    output logic [31:0] avs_readdata,
    output logic        avs_waitrequest,

    output logic [31:0] dma_address,
    output logic        dma_read,
    output logic        dma_write,
    output logic [31:0] dma_writedata,
    output logic [3:0]  dma_byteenable,
    input  logic        dma_waitrequest,
    input  logic [31:0] dma_readdata,
    input  logic        dma_readdatavalid,

    output logic [31:0] fp_mul_a,
    output logic [31:0] fp_mul_b,
    input  logic [31:0] fp_mul_q,
    output logic [31:0] fp_add_a,
    output logic [31:0] fp_add_b,
    input  logic [31:0] fp_add_q,
    output logic [31:0] fp_div_a,
    output logic [31:0] fp_div_b,
    input  logic [31:0] fp_div_q
);
    localparam logic [31:0] CORE_ID = 32'h4d50_4633; // "MPF3"
    localparam logic [7:0] OP_FILTER = 8'd1;
    localparam logic [7:0] OP_ALTITUDE = 8'd2;
    localparam logic [7:0] OP_FILTER_SPARSE = 8'd3;
    localparam logic [7:0] OP_ALTITUDE_SPARSE = 8'd4;
    localparam logic [7:0] OP_ZERO = 8'd5;
    localparam logic [5:0] MUL_LATENCY = 6'd6;
    localparam logic [5:0] ADD_LATENCY = 6'd11;
    localparam logic [5:0] DIV_LATENCY = 6'd19;

    typedef enum logic [4:0] {
        ST_IDLE,
        ST_FILTER_PIXEL,
        ST_FILTER_TAP,
        ST_FILTER_ADDR_INDEX,
        ST_FILTER_ADDR_ISSUE,
        ST_FILTER_READ,
        ST_FILTER_READ_WAIT,
        ST_FILTER_MUL_WAIT,
        ST_FILTER_ADD_WAIT,
        ST_FILTER_DIV_WAIT,
        ST_FILTER_WRITE,
        ST_ALT_CELL,
        ST_ALT_READ_LOW,
        ST_ALT_WAIT_LOW,
        ST_ALT_READ_HIGH,
        ST_ALT_WAIT_HIGH,
        ST_ALT_MUL_HIGH_WAIT,
        ST_ALT_MUL_LOW_WAIT,
        ST_ALT_ADD_WAIT,
        ST_ALT_WRITE,
        ST_SPARSE_INDEX_ISSUE,
        ST_SPARSE_INDEX_ACCEPT,
        ST_SPARSE_INDEX_WAIT,
        ST_SPARSE_INDEX_DECODE,
        ST_SPARSE_ALT_INDEX,
        ST_ZERO_WRITE,
        ST_DONE,
        ST_ERROR
    } state_t;

    state_t state;
    logic [7:0] cfg_opcode;
    logic [31:0] cfg_src0_base;
    logic [31:0] cfg_src1_base;
    logic [31:0] cfg_dst_base;
    logic [15:0] cfg_rows;
    logic [15:0] cfg_cols;
    logic [7:0] cfg_layers;
    logic [31:0] cfg_sparse_base;
    logic [15:0] cfg_sparse_count;
    logic [15:0] sparse_position;
    logic [31:0] sparse_index_word;
    logic done_sticky;
    logic error_sticky;
    logic [31:0] cycle_count;
    logic [31:0] output_count;

    (* ramstyle = "MLAB" *) logic [31:0] filter_weight [0:80];
    (* ramstyle = "MLAB" *) logic [31:0] filter_denominator [0:80];
    (* ramstyle = "MLAB" *) logic [31:0] altitude_weight_h [0:31];
    (* ramstyle = "MLAB" *) logic [31:0] altitude_weight_l [0:31];
    logic [6:0] weight_program_address;
    logic [6:0] denominator_program_address;
    logic [4:0] altitude_program_address;

    logic [15:0] pixel_row;
    logic [15:0] pixel_col;
    logic [3:0] tap_row;
    logic [3:0] tap_col;
    logic [6:0] tap_index;
    logic [6:0] edge_pair_index;
    logic [31:0] filter_accumulator;
    logic [31:0] pixel_denominator;
    logic [31:0] rounded_result;

    logic [31:0] altitude_cell;
    logic [7:0] altitude_layer;
    logic [31:0] altitude_low;
    logic [31:0] altitude_high;
    logic [31:0] altitude_product_high;
    logic [31:0] altitude_product_low;
    logic [31:0] altitude_dst_word_index;
    logic [5:0] fp_wait_count;

    logic signed [17:0] source_row;
    logic signed [17:0] source_col;
    logic source_valid;
    logic [31:0] source_word_index;
    logic signed [17:0] source_row_q;
    logic signed [17:0] source_col_q;
    logic [31:0] source_word_index_q;
    logic [31:0] pixel_word_index;

    function automatic logic [3:0] edge_class(
        input logic [15:0] position,
        input logic [15:0] extent
    );
        logic [15:0] distance_from_end;
        begin
            distance_from_end = extent - 16'd1 - position;
            if (position < 4)
                edge_class = position[3:0];
            else if (distance_from_end < 4)
                edge_class = 4'd8 - distance_from_end[3:0];
            else
                edge_class = 4'd4;
        end
    endfunction

    always_comb begin
        logic [3:0] vertical_edge;
        logic [3:0] horizontal_edge;
        vertical_edge = edge_class(pixel_row, cfg_rows);
        horizontal_edge = edge_class(pixel_col, cfg_cols);
        edge_pair_index = vertical_edge * 7'd9 + horizontal_edge;
        source_row = $signed({1'b0, pixel_row}) +
                     $signed({14'd0, tap_row}) - 18'sd4;
        source_col = $signed({1'b0, pixel_col}) +
                     $signed({14'd0, tap_col}) - 18'sd4;
        source_valid = source_row >= 0 && source_col >= 0 &&
                       source_row < $signed({1'b0, cfg_rows}) &&
                       source_col < $signed({1'b0, cfg_cols});
        source_word_index = $unsigned(source_row) * cfg_cols +
                            $unsigned(source_col);
        pixel_word_index = pixel_row * cfg_cols + pixel_col;
    end

    always_comb begin
        avs_waitrequest = 1'b0;
        avs_readdata = 32'd0;
        case (avs_address)
            7'd0: avs_readdata = CORE_ID;
            7'd1: avs_readdata = 32'h0004_0000;
            7'd2: avs_readdata = {28'd0, error_sticky, done_sticky,
                                  state != ST_IDLE && state != ST_DONE,
                                  state == ST_IDLE || state == ST_DONE};
            7'd3: avs_readdata = {24'd0, cfg_opcode};
            7'd4: avs_readdata = cfg_src0_base;
            7'd5: avs_readdata = cfg_src1_base;
            7'd6: avs_readdata = cfg_dst_base;
            7'd7: avs_readdata = {cfg_rows, cfg_cols};
            7'd8: avs_readdata = {24'd0, cfg_layers};
            7'd9: avs_readdata = cycle_count;
            7'd10: avs_readdata = output_count;
            7'd11: avs_readdata = {25'd0, weight_program_address};
            7'd13: avs_readdata = {25'd0, denominator_program_address};
            7'd15: avs_readdata = {27'd0, altitude_program_address};
            7'd18: avs_readdata = cfg_sparse_base;
            7'd19: avs_readdata = {16'd0, cfg_sparse_count};
            default: avs_readdata = 32'd0;
        endcase
    end

    always_ff @(posedge clk) begin
        if (avs_write && avs_address == 7'd12 &&
            weight_program_address < 81)
            filter_weight[weight_program_address] <= avs_writedata;
        if (avs_write && avs_address == 7'd14 &&
            denominator_program_address < 81)
            filter_denominator[denominator_program_address] <= avs_writedata;
        if (avs_write && avs_address == 7'd16)
            altitude_weight_h[altitude_program_address] <= avs_writedata;
        if (avs_write && avs_address == 7'd17)
            altitude_weight_l[altitude_program_address] <= avs_writedata;
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state <= ST_IDLE;
            cfg_opcode <= 0;
            cfg_src0_base <= 0;
            cfg_src1_base <= 0;
            cfg_dst_base <= 0;
            cfg_rows <= 0;
            cfg_cols <= 0;
            cfg_layers <= 0;
            cfg_sparse_base <= 0;
            cfg_sparse_count <= 0;
            sparse_position <= 0;
            sparse_index_word <= 0;
            done_sticky <= 0;
            error_sticky <= 0;
            cycle_count <= 0;
            output_count <= 0;
            weight_program_address <= 0;
            denominator_program_address <= 0;
            altitude_program_address <= 0;
            pixel_row <= 0;
            pixel_col <= 0;
            tap_row <= 0;
            tap_col <= 0;
            tap_index <= 0;
            filter_accumulator <= 0;
            pixel_denominator <= 0;
            source_row_q <= 0;
            source_col_q <= 0;
            source_word_index_q <= 0;
            rounded_result <= 0;
            altitude_cell <= 0;
            altitude_layer <= 0;
            altitude_low <= 0;
            altitude_high <= 0;
            altitude_product_high <= 0;
            altitude_product_low <= 0;
            altitude_dst_word_index <= 0;
            fp_wait_count <= 0;
            fp_mul_a <= 0;
            fp_mul_b <= 0;
            fp_add_a <= 0;
            fp_add_b <= 0;
            fp_div_a <= 0;
            fp_div_b <= 0;
            dma_address <= 0;
            dma_read <= 0;
            dma_write <= 0;
            dma_writedata <= 0;
            dma_byteenable <= 4'hf;
        end else begin
            if (state != ST_IDLE && state != ST_DONE)
                cycle_count <= cycle_count + 1'b1;

            if (avs_write) begin
                case (avs_address)
                    7'd3: cfg_opcode <= avs_writedata[7:0];
                    7'd4: cfg_src0_base <= avs_writedata;
                    7'd5: cfg_src1_base <= avs_writedata;
                    7'd6: cfg_dst_base <= avs_writedata;
                    7'd7: begin
                        cfg_rows <= avs_writedata[31:16];
                        cfg_cols <= avs_writedata[15:0];
                    end
                    7'd8: cfg_layers <= avs_writedata[7:0];
                    7'd11: weight_program_address <= avs_writedata[6:0];
                    7'd13: denominator_program_address <= avs_writedata[6:0];
                    7'd15: altitude_program_address <= avs_writedata[4:0];
                    7'd18: cfg_sparse_base <= avs_writedata;
                    7'd19: cfg_sparse_count <= avs_writedata[15:0];
                    default: begin end
                endcase
            end

            if (avs_write && avs_address == 7'd2) begin
                if (avs_writedata[1]) begin
                    state <= ST_IDLE;
                    done_sticky <= 0;
                    error_sticky <= 0;
                    dma_read <= 0;
                    dma_write <= 0;
                end else if (avs_writedata[0] &&
                             (state == ST_IDLE || state == ST_DONE)) begin
                    done_sticky <= 0;
                    error_sticky <= 0;
                    cycle_count <= 0;
                    output_count <= 0;
                    if (cfg_opcode == OP_FILTER && cfg_rows >= 9 &&
                        cfg_cols >= 9) begin
                        pixel_row <= 0;
                        pixel_col <= 0;
                        state <= ST_FILTER_PIXEL;
                    end else if (cfg_opcode == OP_FILTER_SPARSE &&
                                 cfg_rows >= 9 && cfg_cols >= 9 &&
                                 cfg_sparse_count != 0) begin
                        sparse_position <= 0;
                        state <= ST_SPARSE_INDEX_ISSUE;
                    end else if (cfg_opcode == OP_ALTITUDE &&
                                 cfg_rows != 0 && cfg_cols != 0 &&
                                 cfg_layers >= 2 && cfg_layers <= 32) begin
                        altitude_cell <= 0;
                        altitude_layer <= 0;
                        altitude_dst_word_index <= 0;
                        state <= ST_ALT_CELL;
                    end else if (cfg_opcode == OP_ALTITUDE_SPARSE &&
                                 cfg_rows != 0 && cfg_cols != 0 &&
                                 cfg_layers >= 2 && cfg_layers <= 32 &&
                                 cfg_sparse_count != 0) begin
                        sparse_position <= 0;
                        state <= ST_SPARSE_INDEX_ISSUE;
                    end else if (cfg_opcode == OP_ZERO &&
                                 cfg_src0_base != 0 &&
                                 cfg_dst_base[1:0] == 0) begin
                        altitude_cell <= 0;
                        dma_address <= cfg_dst_base;
                        dma_writedata <= 32'd0;
                        dma_write <= 1'b1;
                        state <= ST_ZERO_WRITE;
                    end else begin
                        error_sticky <= 1;
                        state <= ST_ERROR;
                    end
                end
            end else begin
                case (state)
                    ST_IDLE: begin end
                    ST_SPARSE_INDEX_ISSUE: begin
                        dma_address <= cfg_sparse_base +
                                       ({16'd0, sparse_position} << 2);
                        dma_read <= 1'b1;
                        state <= ST_SPARSE_INDEX_ACCEPT;
                    end
                    ST_SPARSE_INDEX_ACCEPT: begin
                        if (!dma_waitrequest) begin
                            dma_read <= 1'b0;
                            state <= ST_SPARSE_INDEX_WAIT;
                        end
                    end
                    ST_SPARSE_INDEX_WAIT: begin
                        if (dma_readdatavalid) begin
                            sparse_index_word <= dma_readdata;
                            state <= ST_SPARSE_INDEX_DECODE;
                        end
                    end
                    /* Terminate the variable-latency Avalon response in a
                     * local register before the row/column multiplies.  This
                     * removes the interconnect-to-counter combinational path
                     * without changing the IEEE arithmetic or output order. */
                    ST_SPARSE_INDEX_DECODE: begin
                            if (sparse_index_word[31:16] >= cfg_rows ||
                                sparse_index_word[15:0] >= cfg_cols) begin
                                error_sticky <= 1'b1;
                                state <= ST_ERROR;
                            end else if (cfg_opcode == OP_FILTER_SPARSE) begin
                                pixel_row <= sparse_index_word[31:16];
                                pixel_col <= sparse_index_word[15:0];
                                state <= ST_FILTER_PIXEL;
                            end else begin
                                altitude_cell <=
                                    sparse_index_word[31:16] * cfg_cols +
                                    sparse_index_word[15:0];
                                state <= ST_SPARSE_ALT_INDEX;
                            end
                    end
                    /* A separate stage keeps the cell multiply/add and the
                     * layer-stride multiply on opposite sides of a register. */
                    ST_SPARSE_ALT_INDEX: begin
                        altitude_dst_word_index <= altitude_cell * cfg_layers;
                        state <= ST_ALT_CELL;
                    end
                    ST_FILTER_PIXEL: begin
                        tap_row <= 0;
                        tap_col <= 0;
                        tap_index <= 0;
                        filter_accumulator <= 32'd0;
                        pixel_denominator <=
                            filter_denominator[edge_pair_index];
                        state <= ST_FILTER_TAP;
                    end
                    ST_FILTER_TAP: begin
                        if (!source_valid) begin
                            if (tap_index == 80) begin
                                fp_div_a <= filter_accumulator;
                                fp_div_b <= pixel_denominator;
                                fp_wait_count <= DIV_LATENCY;
                                state <= ST_FILTER_DIV_WAIT;
                            end else begin
                                tap_index <= tap_index + 1'b1;
                                if (tap_col == 8) begin
                                    tap_col <= 0;
                                    tap_row <= tap_row + 1'b1;
                                end else begin
                                    tap_col <= tap_col + 1'b1;
                                end
                            end
                        end else begin
                            source_row_q <= source_row;
                            source_col_q <= source_col;
                            state <= ST_FILTER_ADDR_INDEX;
                        end
                    end
                    ST_FILTER_ADDR_INDEX: begin
                        source_word_index_q <= $unsigned(source_row_q) *
                                               cfg_cols +
                                               $unsigned(source_col_q);
                        state <= ST_FILTER_ADDR_ISSUE;
                    end
                    ST_FILTER_ADDR_ISSUE: begin
                        dma_address <= cfg_src0_base +
                                       (source_word_index_q << 2);
                        dma_read <= 1'b1;
                        state <= ST_FILTER_READ;
                    end
                    ST_FILTER_READ: begin
                        if (!dma_waitrequest) begin
                            dma_read <= 1'b0;
                            state <= ST_FILTER_READ_WAIT;
                        end
                    end
                    ST_FILTER_READ_WAIT: begin
                        if (dma_readdatavalid) begin
                            fp_mul_a <= dma_readdata;
                            fp_mul_b <= filter_weight[tap_index];
                            fp_wait_count <= MUL_LATENCY;
                            state <= ST_FILTER_MUL_WAIT;
                        end
                    end
                    ST_FILTER_MUL_WAIT: begin
                        if (fp_wait_count != 0) begin
                            fp_wait_count <= fp_wait_count - 1'b1;
                        end else begin
                            fp_add_a <= filter_accumulator;
                            fp_add_b <= fp_mul_q;
                            fp_wait_count <= ADD_LATENCY;
                            state <= ST_FILTER_ADD_WAIT;
                        end
                    end
                    ST_FILTER_ADD_WAIT: begin
                        if (fp_wait_count != 0) begin
                            fp_wait_count <= fp_wait_count - 1'b1;
                        end else if (tap_index == 80) begin
                            fp_div_a <= fp_add_q;
                            fp_div_b <= pixel_denominator;
                            fp_wait_count <= DIV_LATENCY;
                            state <= ST_FILTER_DIV_WAIT;
                        end else begin
                            filter_accumulator <= fp_add_q;
                            tap_index <= tap_index + 1'b1;
                            if (tap_col == 8) begin
                                tap_col <= 0;
                                tap_row <= tap_row + 1'b1;
                            end else begin
                                tap_col <= tap_col + 1'b1;
                            end
                            state <= ST_FILTER_TAP;
                        end
                    end
                    ST_FILTER_DIV_WAIT: begin
                        if (fp_wait_count != 0) begin
                            fp_wait_count <= fp_wait_count - 1'b1;
                        end else begin
                            rounded_result <= fp_div_q;
                            dma_address <= cfg_dst_base +
                                           (pixel_word_index << 2);
                            dma_writedata <= fp_div_q;
                            dma_write <= 1'b1;
                            state <= ST_FILTER_WRITE;
                        end
                    end
                    ST_FILTER_WRITE: begin
                        if (!dma_waitrequest) begin
                            dma_write <= 1'b0;
                            output_count <= output_count + 1'b1;
                            if (cfg_opcode == OP_FILTER_SPARSE) begin
                                if (sparse_position + 1'b1 ==
                                    cfg_sparse_count)
                                    state <= ST_DONE;
                                else begin
                                    sparse_position <= sparse_position + 1'b1;
                                    state <= ST_SPARSE_INDEX_ISSUE;
                                end
                            end else if (pixel_col + 1'b1 == cfg_cols) begin
                                pixel_col <= 0;
                                if (pixel_row + 1'b1 == cfg_rows)
                                    state <= ST_DONE;
                                else begin
                                    pixel_row <= pixel_row + 1'b1;
                                    state <= ST_FILTER_PIXEL;
                                end
                            end else begin
                                pixel_col <= pixel_col + 1'b1;
                                state <= ST_FILTER_PIXEL;
                            end
                        end
                    end

                    ST_ALT_CELL: begin
                        altitude_layer <= 0;
                        dma_address <= cfg_src0_base +
                                       (altitude_cell << 2);
                        dma_read <= 1'b1;
                        state <= ST_ALT_READ_LOW;
                    end
                    ST_ALT_READ_LOW: begin
                        if (!dma_waitrequest) begin
                            dma_read <= 1'b0;
                            state <= ST_ALT_WAIT_LOW;
                        end
                    end
                    ST_ALT_WAIT_LOW: begin
                        if (dma_readdatavalid) begin
                            altitude_low <= dma_readdata;
                            dma_address <= cfg_src1_base +
                                           (altitude_cell << 2);
                            dma_read <= 1'b1;
                            state <= ST_ALT_READ_HIGH;
                        end
                    end
                    ST_ALT_READ_HIGH: begin
                        if (!dma_waitrequest) begin
                            dma_read <= 1'b0;
                            state <= ST_ALT_WAIT_HIGH;
                        end
                    end
                    ST_ALT_WAIT_HIGH: begin
                        if (dma_readdatavalid) begin
                            altitude_high <= dma_readdata;
                            fp_mul_a <= dma_readdata;
                            fp_mul_b <= altitude_weight_h[altitude_layer[4:0]];
                            fp_wait_count <= MUL_LATENCY;
                            state <= ST_ALT_MUL_HIGH_WAIT;
                        end
                    end
                    ST_ALT_MUL_HIGH_WAIT: begin
                        if (fp_wait_count != 0) begin
                            fp_wait_count <= fp_wait_count - 1'b1;
                        end else begin
                            altitude_product_high <= fp_mul_q;
                            fp_mul_a <= altitude_low;
                            fp_mul_b <= altitude_weight_l[altitude_layer[4:0]];
                            fp_wait_count <= MUL_LATENCY;
                            state <= ST_ALT_MUL_LOW_WAIT;
                        end
                    end
                    ST_ALT_MUL_LOW_WAIT: begin
                        if (fp_wait_count != 0) begin
                            fp_wait_count <= fp_wait_count - 1'b1;
                        end else begin
                            altitude_product_low <= fp_mul_q;
                            fp_add_a <= altitude_product_high;
                            fp_add_b <= fp_mul_q;
                            fp_wait_count <= ADD_LATENCY;
                            state <= ST_ALT_ADD_WAIT;
                        end
                    end
                    ST_ALT_ADD_WAIT: begin
                        if (fp_wait_count != 0) begin
                            fp_wait_count <= fp_wait_count - 1'b1;
                        end else begin
                            rounded_result <= fp_add_q;
                            dma_address <= cfg_dst_base +
                                           (altitude_dst_word_index << 2);
                            dma_writedata <= fp_add_q;
                            dma_write <= 1'b1;
                            state <= ST_ALT_WRITE;
                        end
                    end
                    ST_ALT_WRITE: begin
                        if (!dma_waitrequest) begin
                            dma_write <= 1'b0;
                            output_count <= output_count + 1'b1;
                            altitude_dst_word_index <=
                                altitude_dst_word_index + 1'b1;
                            if (altitude_layer + 1'b1 == cfg_layers) begin
                                if (cfg_opcode == OP_ALTITUDE_SPARSE) begin
                                    if (sparse_position + 1'b1 ==
                                        cfg_sparse_count)
                                        state <= ST_DONE;
                                    else begin
                                        sparse_position <=
                                            sparse_position + 1'b1;
                                        state <= ST_SPARSE_INDEX_ISSUE;
                                    end
                                end else if (altitude_cell + 1'b1 ==
                                    cfg_rows * cfg_cols)
                                    state <= ST_DONE;
                                else begin
                                    altitude_cell <= altitude_cell + 1'b1;
                                    state <= ST_ALT_CELL;
                                end
                            end else begin
                                altitude_layer <= altitude_layer + 1'b1;
                                fp_mul_a <= altitude_high;
                                fp_mul_b <= altitude_weight_h[
                                    altitude_layer[4:0] + 1'b1];
                                fp_wait_count <= MUL_LATENCY;
                                state <= ST_ALT_MUL_HIGH_WAIT;
                            end
                        end
                    end
                    ST_ZERO_WRITE: begin
                        if (!dma_waitrequest) begin
                            dma_write <= 1'b0;
                            output_count <= output_count + 1'b1;
                            if (altitude_cell + 1'b1 == cfg_src0_base) begin
                                state <= ST_DONE;
                            end else begin
                                altitude_cell <= altitude_cell + 1'b1;
                                dma_address <= cfg_dst_base +
                                               ((altitude_cell + 1'b1) << 2);
                                dma_writedata <= 32'd0;
                                dma_write <= 1'b1;
                            end
                        end
                    end
                    ST_DONE: done_sticky <= 1'b1;
                    ST_ERROR: error_sticky <= 1'b1;
                    default: begin
                        error_sticky <= 1'b1;
                        state <= ST_ERROR;
                    end
                endcase
            end
        end
    end
endmodule
