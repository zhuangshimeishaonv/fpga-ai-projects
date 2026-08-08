`timescale 1ns/1ps

module yolov5_dma_engine (
    input  logic         clk,
    input  logic         reset_n,

    input  logic [15:0]  avs_address,
    input  logic         avs_read,
    output logic [31:0]  avs_readdata,
    input  logic         avs_write,
    input  logic [31:0]  avs_writedata,
    input  logic [3:0]   avs_byteenable,
    output logic         avs_waitrequest,

    output logic [31:0]  avm_address,
    output logic         avm_read,
    output logic         avm_write,
    output logic [127:0] avm_writedata,
    output logic [15:0]  avm_byteenable,
    output logic [7:0]   avm_burstcount,
    input  logic         avm_waitrequest,
    input  logic [127:0] avm_readdata,
    input  logic         avm_readdatavalid
);
    localparam int OUTPUT_CHANNELS = 10;
    localparam int K_GROUP_MAX = 768;
    localparam int MACS_PER_CYCLE = OUTPUT_CHANNELS * 3;

    localparam logic [31:0] ENGINE_ID = 32'h4e50_4431; // "NPD1"
    localparam logic [31:0] CAPS = 32'h030a_0a1e; // 3 lanes, 10 OC, DMA, 30 MAC/cycle

    localparam logic [15:0] REG_ID              = 16'h0000;
    localparam logic [15:0] REG_CAPS            = 16'h0001;
    localparam logic [15:0] REG_PEAK_MAC        = 16'h0002;
    localparam logic [15:0] REG_CONTROL         = 16'h0004;
    localparam logic [15:0] REG_STATUS          = 16'h0005;
    localparam logic [15:0] REG_K_GROUPS        = 16'h0006;
    localparam logic [15:0] REG_PIXELS          = 16'h0007;
    localparam logic [15:0] REG_INPUT_BASE      = 16'h0008;
    localparam logic [15:0] REG_INPUT_STRIDE    = 16'h0009;
    localparam logic [15:0] REG_OUTPUT_BASE     = 16'h000a;
    localparam logic [15:0] REG_ACTIVE_CHANNELS = 16'h000b;
    localparam logic [15:0] REG_CYCLES          = 16'h000c;
    localparam logic [15:0] REG_JOBS            = 16'h000d;
    localparam logic [15:0] REG_MACS            = 16'h000e;
    localparam logic [15:0] BIAS_BASE           = 16'h0100;
    localparam logic [15:0] MULT_BASE           = 16'h0140;
    localparam logic [15:0] SHIFT_ZERO_BASE     = 16'h0180;
    localparam logic [15:0] RESULT_BASE         = 16'h01c0;
    localparam logic [15:0] LUT_BASE            = 16'h0200;
    localparam logic [15:0] WEIGHT_BASE         = 16'h1000;
    localparam logic [15:0] WEIGHT_STRIDE       = 16'h0400;

    typedef enum logic [3:0] {
        ST_IDLE,
        ST_READ_REQUEST,
        ST_READ_WAIT,
        ST_FEED,
        ST_DRAIN,
        ST_QUANT_START,
        ST_QUANT_BIAS,
        ST_QUANT_SHIFT,
        ST_QUANT_OFFSET,
        ST_QUANT_ACTIVATE,
        ST_QUANT_WRITE,
        ST_WRITE_REQUEST,
        ST_NEXT_PIXEL
    } state_t;

    state_t state;

    wire [23:0] weight_q [0:OUTPUT_CHANNELS-1];
    logic signed [31:0] bias [0:OUTPUT_CHANNELS-1];
    logic signed [15:0] multiplier [0:OUTPUT_CHANNELS-1];
    logic [5:0] right_shift [0:OUTPUT_CHANNELS-1];
    logic signed [7:0] output_zero [0:OUTPUT_CHANNELS-1];
    logic signed [31:0] accumulator [0:OUTPUT_CHANNELS-1];
    logic signed [31:0] result_raw [0:OUTPUT_CHANNELS-1];
    logic signed [19:0] dot3_sum [0:OUTPUT_CHANNELS-1];
    logic [7:0] activation_lut [0:255];

    logic [127:0] activation_beat;
    logic [127:0] output_beat;
    logic [23:0] activation_q;
    logic signed [47:0] quant_product;
    logic signed [47:0] quant_rounded;
    logic signed [47:0] quant_shifted;
    logic [5:0] quant_shift;
    logic signed [7:0] quant_zero;
    logic [1:0] quant_mode;
    logic [3:0] quant_destination;
    logic signed [7:0] quant_value;
    logic [7:0] quant_output;

    logic [9:0] k_groups;
    logic [31:0] pixel_count;
    logic [31:0] input_base;
    logic [31:0] input_stride;
    logic [31:0] output_base;
    logic [4:0] active_channels;
    logic [1:0] activation_mode;

    logic [31:0] cycle_count;
    logic [31:0] job_count;
    logic [31:0] mac_count;
    logic [31:0] pixel_index;
    logic [31:0] input_pixel_ptr;
    logic [31:0] output_ptr;
    logic [31:0] read_ptr;
    logic [9:0] group_index;
    logic [2:0] groups_in_beat;
    logic [2:0] beat_group_index;
    logic [4:0] quant_index;
    logic busy;
    logic done;
    logic error;

    logic issue_valid;
    logic multiply_valid;
    logic dot3_valid;
    logic issue_last;
    logic multiply_last;
    logic dot3_last;
    logic feed_fire;
    logic result_ready;
    logic reload_accumulators;

    integer i;

    function automatic logic signed [8:0] sx9(input logic [7:0] value);
        sx9 = $signed({value[7], value});
    endfunction

    function automatic logic signed [7:0] saturate_int8(input logic signed [47:0] value);
        if (value > 47'sd127)
            saturate_int8 = 8'sd127;
        else if (value < -47'sd128)
            saturate_int8 = -8'sd128;
        else
            saturate_int8 = value[7:0];
    endfunction

    assign avs_waitrequest = 1'b0;
    assign avm_burstcount = 8'd1;
    assign avm_address = (state == ST_WRITE_REQUEST) ? output_ptr : read_ptr;
    assign avm_read = (state == ST_READ_REQUEST);
    assign avm_write = (state == ST_WRITE_REQUEST);
    assign avm_writedata = output_beat;
    assign avm_byteenable =
        (active_channels >= 16) ? 16'hffff : ((16'h0001 << active_channels) - 1'b1);
    assign feed_fire = (state == ST_FEED) && (beat_group_index < groups_in_beat);

    always_comb begin
        avs_readdata = 32'h0000_0000;
        if (avs_read) begin
            case (avs_address)
                REG_ID:              avs_readdata = ENGINE_ID;
                REG_CAPS:            avs_readdata = CAPS;
                REG_PEAK_MAC:        avs_readdata = MACS_PER_CYCLE;
                REG_CONTROL:         avs_readdata = {22'd0, activation_mode, 8'd0};
                REG_STATUS:          avs_readdata = {29'd0, error, done, busy};
                REG_K_GROUPS:        avs_readdata = k_groups;
                REG_PIXELS:          avs_readdata = pixel_count;
                REG_INPUT_BASE:      avs_readdata = input_base;
                REG_INPUT_STRIDE:    avs_readdata = input_stride;
                REG_OUTPUT_BASE:     avs_readdata = output_base;
                REG_ACTIVE_CHANNELS: avs_readdata = active_channels;
                REG_CYCLES:          avs_readdata = cycle_count;
                REG_JOBS:            avs_readdata = job_count;
                REG_MACS:            avs_readdata = mac_count;
                default: begin
                    if (avs_address >= BIAS_BASE &&
                            avs_address < BIAS_BASE + OUTPUT_CHANNELS)
                        avs_readdata = bias[avs_address - BIAS_BASE];
                    else if (avs_address >= MULT_BASE &&
                            avs_address < MULT_BASE + OUTPUT_CHANNELS)
                        avs_readdata = {{16{multiplier[avs_address - MULT_BASE][15]}},
                                        multiplier[avs_address - MULT_BASE]};
                    else if (avs_address >= SHIFT_ZERO_BASE &&
                            avs_address < SHIFT_ZERO_BASE + OUTPUT_CHANNELS)
                        avs_readdata = {
                            18'd0,
                            right_shift[avs_address - SHIFT_ZERO_BASE],
                            output_zero[avs_address - SHIFT_ZERO_BASE]
                        };
                    else if (avs_address >= RESULT_BASE &&
                            avs_address < RESULT_BASE + OUTPUT_CHANNELS)
                        avs_readdata = result_raw[avs_address - RESULT_BASE];
                    else if (avs_address >= LUT_BASE &&
                            avs_address < LUT_BASE + 16'h0100)
                        avs_readdata = activation_lut[avs_address[7:0]];
                end
            endcase
        end
    end

    // Weight and activation memories intentionally have no reset so Quartus
    // can infer M10K/MLAB storage rather than resettable register arrays.
    genvar channel;
    generate
        for (channel = 0; channel < OUTPUT_CHANNELS; channel = channel + 1) begin : gen_channels
            localparam logic [15:0] CHANNEL_WEIGHT_BASE =
                WEIGHT_BASE + (channel * WEIGHT_STRIDE);
            wire weight_write =
                avs_write && !busy &&
                avs_address >= CHANNEL_WEIGHT_BASE &&
                avs_address < CHANNEL_WEIGHT_BASE + K_GROUP_MAX;
            wire [9:0] weight_address =
                weight_write ? (avs_address - CHANNEL_WEIGHT_BASE) : group_index;

`ifdef SYNTHESIS
            // Explicit single-port M10K storage prevents Quartus from
            // flattening the large banked array into flip-flops.
            altsyncram #(
                .operation_mode("SINGLE_PORT"),
                .width_a(24),
                .widthad_a(10),
                .numwords_a(768),
                .outdata_reg_a("UNREGISTERED"),
                .address_aclr_a("NONE"),
                .outdata_aclr_a("NONE"),
                .power_up_uninitialized("FALSE"),
                .ram_block_type("M10K"),
                .intended_device_family("Cyclone V")
            ) weight_ram (
                .clock0(clk),
                .address_a(weight_address),
                .data_a(avs_writedata[23:0]),
                .wren_a(weight_write),
                .q_a(weight_q[channel]),
                .aclr0(1'b0),
                .aclr1(1'b0),
                .address_b(1'b1),
                .addressstall_a(1'b0),
                .addressstall_b(1'b0),
                .byteena_a(1'b1),
                .byteena_b(1'b1),
                .clock1(1'b1),
                .clocken0(1'b1),
                .clocken1(1'b1),
                .clocken2(1'b1),
                .clocken3(1'b1),
                .data_b(1'b1),
                .eccstatus(),
                .q_b(),
                .rden_a(1'b1),
                .rden_b(1'b1),
                .wren_b(1'b0)
            );
`else
            logic [23:0] simulation_weight_mem [0:K_GROUP_MAX-1];
            logic [23:0] simulation_weight_q;
            always_ff @(posedge clk) begin
                if (weight_write)
                    simulation_weight_mem[weight_address] <= avs_writedata[23:0];
                if (feed_fire)
                    simulation_weight_q <= simulation_weight_mem[group_index];
            end
            assign weight_q[channel] = simulation_weight_q;
`endif

            logic signed [19:0] pair_comb;
            logic signed [17:0] logic_product_comb;
            logic signed [19:0] pair_reg;
            logic signed [17:0] logic_product_reg;

            int8_dot3_mixed dot3 (
                .a0(sx9(activation_q[7:0])),
                .a1(sx9(activation_q[15:8])),
                .a2(sx9(activation_q[23:16])),
                .b0(sx9(weight_q[channel][7:0])),
                .b1(sx9(weight_q[channel][15:8])),
                .b2(sx9(weight_q[channel][23:16])),
                .pair_result(pair_comb),
                .logic_product(logic_product_comb)
            );

            always_ff @(posedge clk) begin
                if (issue_valid) begin
                    pair_reg <= pair_comb;
                    logic_product_reg <= logic_product_comb;
                end
                if (multiply_valid)
                    dot3_sum[channel] <= pair_reg + logic_product_reg;
            end
        end
    endgenerate

    // The compute pipeline accepts one packed INT8 dot-3 group every cycle.
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            activation_q <= '0;
            issue_valid <= 1'b0;
            multiply_valid <= 1'b0;
            dot3_valid <= 1'b0;
            issue_last <= 1'b0;
            multiply_last <= 1'b0;
            dot3_last <= 1'b0;
            result_ready <= 1'b0;
            for (i = 0; i < OUTPUT_CHANNELS; i = i + 1) begin
                accumulator[i] <= '0;
                result_raw[i] <= '0;
            end
        end else begin
            if (reload_accumulators) begin
                for (i = 0; i < OUTPUT_CHANNELS; i = i + 1)
                    accumulator[i] <= bias[i];
            end
            issue_valid <= feed_fire;
            multiply_valid <= issue_valid;
            dot3_valid <= multiply_valid;
            issue_last <= feed_fire && ((group_index + 1'b1) == k_groups);
            multiply_last <= issue_last;
            dot3_last <= multiply_last;
            result_ready <= 1'b0;

            if (feed_fire)
                activation_q <= activation_beat[(beat_group_index * 32) +: 24];

            if (dot3_valid) begin
                for (i = 0; i < OUTPUT_CHANNELS; i = i + 1) begin
                    if (dot3_last) begin
                        result_raw[i] <= accumulator[i] + $signed(dot3_sum[i]);
                    end else begin
                        accumulator[i] <= accumulator[i] + $signed(dot3_sum[i]);
                    end
                end
                if (dot3_last)
                    result_ready <= 1'b1;
            end
        end
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state <= ST_IDLE;
            k_groups <= 10'd1;
            pixel_count <= 32'd1;
            input_base <= '0;
            input_stride <= 32'd16;
            output_base <= '0;
            active_channels <= OUTPUT_CHANNELS;
            activation_mode <= 2'd1;
            cycle_count <= '0;
            job_count <= '0;
            mac_count <= '0;
            pixel_index <= '0;
            input_pixel_ptr <= '0;
            output_ptr <= '0;
            read_ptr <= '0;
            group_index <= '0;
            groups_in_beat <= '0;
            beat_group_index <= '0;
            quant_index <= '0;
            activation_beat <= '0;
            output_beat <= '0;
            quant_product <= '0;
            quant_rounded <= '0;
            quant_shifted <= '0;
            quant_shift <= '0;
            quant_zero <= '0;
            quant_mode <= '0;
            quant_destination <= '0;
            quant_value <= '0;
            quant_output <= '0;
            reload_accumulators <= 1'b0;
            busy <= 1'b0;
            done <= 1'b0;
            error <= 1'b0;
            for (i = 0; i < OUTPUT_CHANNELS; i = i + 1) begin
                bias[i] <= '0;
                multiplier[i] <= 16'sh4000;
                right_shift[i] <= 6'd14;
                output_zero[i] <= '0;
            end
            for (i = 0; i < 256; i = i + 1)
                activation_lut[i] <= i[7:0];
        end else begin
            reload_accumulators <= 1'b0;
            if (busy)
                cycle_count <= cycle_count + 1'b1;

            case (state)
                ST_IDLE: begin
                    if (avs_write && avs_address == REG_CONTROL) begin
                        if (avs_writedata[1]) begin
                            done <= 1'b0;
                            error <= 1'b0;
                        end
                        if (avs_writedata[0]) begin
                            done <= 1'b0;
                            if (k_groups == 0 || k_groups > K_GROUP_MAX ||
                                    pixel_count == 0 ||
                                    active_channels == 0 ||
                                    active_channels > OUTPUT_CHANNELS ||
                                    input_base[3:0] != 0 ||
                                    output_base[3:0] != 0 ||
                                    input_stride[3:0] != 0 ||
                                    input_stride < (((k_groups + 3) >> 2) << 4) ||
                                    avs_writedata[9:8] == 0) begin
                                error <= 1'b1;
                            end else begin
                                activation_mode <= avs_writedata[9:8];
                                busy <= 1'b1;
                                error <= 1'b0;
                                cycle_count <= '0;
                                mac_count <= '0;
                                pixel_index <= '0;
                                input_pixel_ptr <= input_base;
                                output_ptr <= output_base;
                                read_ptr <= input_base;
                                group_index <= '0;
                                output_beat <= '0;
                                reload_accumulators <= 1'b1;
                                state <= ST_READ_REQUEST;
                            end
                        end
                    end
                end

                ST_READ_REQUEST: begin
                    if (!avm_waitrequest)
                        state <= ST_READ_WAIT;
                end

                ST_READ_WAIT: begin
                    if (avm_readdatavalid) begin
                        activation_beat <= avm_readdata;
                        beat_group_index <= '0;
                        if ((k_groups - group_index) >= 4)
                            groups_in_beat <= 3'd4;
                        else
                            groups_in_beat <= k_groups - group_index;
                        state <= ST_FEED;
                    end
                end

                ST_FEED: begin
                    if (feed_fire) begin
                        mac_count <= mac_count + (active_channels * 3);
                        group_index <= group_index + 1'b1;
                        beat_group_index <= beat_group_index + 1'b1;
                        if ((group_index + 1'b1) == k_groups) begin
                            state <= ST_DRAIN;
                        end else if ((beat_group_index + 1'b1) == groups_in_beat) begin
                            read_ptr <= read_ptr + 32'd16;
                            state <= ST_READ_REQUEST;
                        end
                    end
                end

                ST_DRAIN: begin
                    if (result_ready) begin
                        quant_index <= '0;
                        output_beat <= '0;
                        state <= ST_QUANT_START;
                    end
                end

                ST_QUANT_START: begin
                    quant_product <=
                        $signed(result_raw[quant_index]) *
                        $signed(multiplier[quant_index]);
                    quant_shift <= right_shift[quant_index];
                    quant_zero <= output_zero[quant_index];
                    quant_mode <= activation_mode;
                    quant_destination <= quant_index[3:0];
                    state <= ST_QUANT_BIAS;
                end

                ST_QUANT_BIAS: begin
                    if (quant_shift == 0) begin
                        quant_rounded <= quant_product;
                    end else if (quant_product >= 0) begin
                        quant_rounded <=
                            quant_product + (48'sd1 << (quant_shift - 1'b1));
                    end else begin
                        quant_rounded <=
                            quant_product - (48'sd1 << (quant_shift - 1'b1));
                    end
                    state <= ST_QUANT_SHIFT;
                end

                ST_QUANT_SHIFT: begin
                    quant_shifted <= quant_rounded >>> quant_shift;
                    state <= ST_QUANT_OFFSET;
                end

                ST_QUANT_OFFSET: begin
                    quant_value <= saturate_int8(
                        quant_shifted + $signed(quant_zero));
                    state <= ST_QUANT_ACTIVATE;
                end

                ST_QUANT_ACTIVATE: begin
                    if (quant_mode == 2'd2 && quant_value < quant_zero)
                        quant_output <= quant_zero;
                    else if (quant_mode == 2'd3)
                        quant_output <= activation_lut[quant_value + 8'd128];
                    else
                        quant_output <= quant_value;
                    state <= ST_QUANT_WRITE;
                end

                ST_QUANT_WRITE: begin
                    // An explicit destination decode prevents a variable
                    // 128-bit part-select from becoming a deep barrel mux.
                    case (quant_destination)
                        4'd0: output_beat[7:0]   <= quant_output;
                        4'd1: output_beat[15:8]  <= quant_output;
                        4'd2: output_beat[23:16] <= quant_output;
                        4'd3: output_beat[31:24] <= quant_output;
                        4'd4: output_beat[39:32] <= quant_output;
                        4'd5: output_beat[47:40] <= quant_output;
                        4'd6: output_beat[55:48] <= quant_output;
                        4'd7: output_beat[63:56] <= quant_output;
                        4'd8: output_beat[71:64] <= quant_output;
                        4'd9: output_beat[79:72] <= quant_output;
                        default: begin end
                    endcase
                    if ((quant_index + 1'b1) == active_channels) begin
                        state <= ST_WRITE_REQUEST;
                    end else begin
                        quant_index <= quant_index + 1'b1;
                        state <= ST_QUANT_START;
                    end
                end

                ST_WRITE_REQUEST: begin
                    if (!avm_waitrequest)
                        state <= ST_NEXT_PIXEL;
                end

                ST_NEXT_PIXEL: begin
                    if ((pixel_index + 1'b1) == pixel_count) begin
                        busy <= 1'b0;
                        done <= 1'b1;
                        job_count <= job_count + 1'b1;
                        state <= ST_IDLE;
                    end else begin
                        pixel_index <= pixel_index + 1'b1;
                        input_pixel_ptr <= input_pixel_ptr + input_stride;
                        output_ptr <= output_ptr + 32'd16;
                        read_ptr <= input_pixel_ptr + input_stride;
                        group_index <= '0;
                        output_beat <= '0;
                        reload_accumulators <= 1'b1;
                        state <= ST_READ_REQUEST;
                    end
                end

                default: state <= ST_IDLE;
            endcase

            if (state == ST_IDLE && avs_write) begin
                if (avs_address >= BIAS_BASE &&
                        avs_address < BIAS_BASE + OUTPUT_CHANNELS) begin
                    bias[avs_address - BIAS_BASE] <= avs_writedata;
                end else if (avs_address >= MULT_BASE &&
                        avs_address < MULT_BASE + OUTPUT_CHANNELS) begin
                    multiplier[avs_address - MULT_BASE] <= avs_writedata[15:0];
                end else if (avs_address >= SHIFT_ZERO_BASE &&
                        avs_address < SHIFT_ZERO_BASE + OUTPUT_CHANNELS) begin
                    right_shift[avs_address - SHIFT_ZERO_BASE] <= avs_writedata[13:8];
                    output_zero[avs_address - SHIFT_ZERO_BASE] <= avs_writedata[7:0];
                end else if (avs_address >= LUT_BASE &&
                        avs_address < LUT_BASE + 16'h0100) begin
                    activation_lut[avs_address[7:0]] <= avs_writedata[7:0];
                end else begin
                    case (avs_address)
                        REG_K_GROUPS:        k_groups <= avs_writedata[9:0];
                        REG_PIXELS:          pixel_count <= avs_writedata;
                        REG_INPUT_BASE:      input_base <= avs_writedata;
                        REG_INPUT_STRIDE:    input_stride <= avs_writedata;
                        REG_OUTPUT_BASE:     output_base <= avs_writedata;
                        REG_ACTIVE_CHANNELS: active_channels <= avs_writedata[4:0];
                        default: begin end
                    endcase
                end
            end
        end
    end
endmodule

module int8_dot3_mixed (
    input  logic signed [8:0] a0,
    input  logic signed [8:0] a1,
    input  logic signed [8:0] a2,
    input  logic signed [8:0] b0,
    input  logic signed [8:0] b1,
    input  logic signed [8:0] b2,
    output logic signed [19:0] pair_result,
    output logic signed [17:0] logic_product
);
`ifdef SYNTHESIS
    wire [17:0] packed_a = {a1, a0};
    wire [17:0] packed_b = {b1, b0};
    wire signed [19:0] pair_sum;
    wire signed [17:0] product2;

    altera_mult_add #(
        .number_of_multipliers(2),
        .width_a(9),
        .width_b(9),
        .width_result(20),
        .representation_a("SIGNED"),
        .representation_b("SIGNED"),
        .dedicated_multiplier_circuitry("YES"),
        .dsp_block_balancing("DSP BLOCKS"),
        .selected_device_family("Cyclone V")
    ) pair_dsp (
        .dataa(packed_a),
        .datab(packed_b),
        .result(pair_sum)
    );

    lpm_mult #(
        .lpm_widtha(9),
        .lpm_widthb(9),
        .lpm_widthp(18),
        .lpm_representation("SIGNED"),
        .lpm_pipeline(0),
        .lpm_hint("DEDICATED_MULTIPLIER_CIRCUITRY=NO,DSP_BLOCK_BALANCING=LOGIC_ELEMENTS")
    ) mult2 (
        .dataa(a2),
        .datab(b2),
        .result(product2)
    );

    always_comb begin
        pair_result = pair_sum;
        logic_product = product2;
    end
`else
    always_comb begin
        pair_result = (a0 * b0) + (a1 * b1);
        logic_product = a2 * b2;
    end
`endif
endmodule
