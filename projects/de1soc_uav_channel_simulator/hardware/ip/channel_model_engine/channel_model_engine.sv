`timescale 1ns/1ps

/*
 * Microcoded fixed-point model engine.
 *
 * Scalar register format is signed Q16.16 except CORDIC angles (Q3.28) and
 * CORDIC results (Q1.30). The four-lane vector port uses signed Q1.17 and
 * returns an unscaled signed Q2.34 dot product. Software or microcode selects
 * the required post shift for the original channel-model stage.
 *
 * Instruction:
 *   [31:28] opcode, [27:24] dst, [23:20] src_a, [19:16] src_b, [15:0] imm
 * Opcodes: 0 NOP, 1 ADD, 2 SUB, 3 MUL_Q16, 4 UNIFORM, 5 GAUSSIAN,
 *          6 SQRT, 7 SINCOS, 8 DOT, 9 MAC_Q16, A MARKOV, F HALT.
 */
module channel_model_engine #(
    parameter integer VECTOR_LANES = 4
) (
    input  logic         clk,
    input  logic         reset_n,
    input  logic [5:0]   avs_address,
    input  logic         avs_read,
    input  logic         avs_write,
    input  logic [31:0]  avs_writedata,
    input  logic [3:0]   avs_byteenable,
    output logic [31:0]  avs_readdata,
    output logic         avs_waitrequest
);
    /* Platform Designer shares a 200-MHz reset controller with this 100-MHz
     * block.  Re-synchronize deassertion locally so reset cannot become a
     * real cross-clock path into RAM write-enable registers. */
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED" *)
    logic [1:0] local_reset_sync;
    wire core_reset_n = local_reset_sync[1];
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n)
            local_reset_sync <= 2'b00;
        else
            local_reset_sync <= {local_reset_sync[0], 1'b1};
    end
    localparam logic [31:0] CORE_ID = 32'h4d4f_4431; // "MOD1"
    localparam logic [3:0] OP_NOP = 4'h0;
    localparam logic [3:0] OP_ADD = 4'h1;
    localparam logic [3:0] OP_SUB = 4'h2;
    localparam logic [3:0] OP_MUL = 4'h3;
    localparam logic [3:0] OP_UNIFORM = 4'h4;
    localparam logic [3:0] OP_GAUSSIAN = 4'h5;
    localparam logic [3:0] OP_SQRT = 4'h6;
    localparam logic [3:0] OP_SINCOS = 4'h7;
    localparam logic [3:0] OP_DOT = 4'h8;
    localparam logic [3:0] OP_MAC = 4'h9;
    localparam logic [3:0] OP_MARKOV = 4'ha;
    localparam logic [3:0] OP_HALT = 4'hf;

    typedef enum logic [3:0] {
        ST_IDLE, ST_FETCH, ST_DECODE, ST_EXEC, ST_GAUSS, ST_SQRT, ST_CORDIC,
        ST_DOT_WAIT, ST_MUL, ST_MUL_SIGN, ST_MUL_WRITE
    } engine_state_t;

    engine_state_t state;
    logic [31:0] program_mem [0:255];
    logic program_write_q;
    logic [31:0] program_writedata_q;
    logic signed [31:0] registers [0:15];
    logic signed [17:0] vector_a [0:VECTOR_LANES-1];
    logic signed [17:0] vector_b [0:VECTOR_LANES-1];
    logic [7:0] program_index;
    logic [5:0] vector_index;
    logic vector_bank;
    logic [3:0] register_index;
    logic [7:0] start_pc;
    logic [7:0] end_pc;
    logic [7:0] pc;
    logic [31:0] instruction;
    logic running;
    logic done;
    logic error;
    logic [31:0] cycle_count;
    logic [31:0] rng_state;

    logic [3:0] pending_dst;
    logic [15:0] pending_dst_onehot;
    logic [3:0] pending_src_a;
    logic [3:0] pending_src_b;
    logic [3:0] pending_opcode;
    logic signed [31:0] pending_operand_a;
    logic signed [31:0] pending_operand_b;
    logic hw_write_valid;
    logic [15:0] hw_write_mask;
    logic signed [31:0] hw_write_data;
    logic hw_write2_valid;
    logic [15:0] hw_write2_mask;
    logic signed [31:0] hw_write2_data;

    logic [3:0] gaussian_count;
    logic signed [23:0] gaussian_sum;

    logic [47:0] sqrt_radicand;
    logic [49:0] sqrt_remainder;
    logic [23:0] sqrt_root;
    logic [4:0] sqrt_count;

    logic signed [33:0] cordic_x;
    logic signed [33:0] cordic_y;
    logic signed [31:0] cordic_z;
    logic [4:0] cordic_count;

    /*
     * Direct Q3.29 -> Q1.30 CORDIC port for the mechanically ported Vitis
     * DMA API.  This engine is independent of the microcode sequencer, so a
     * batch of phase samples does not need program/register traffic.
     */
    logic direct_cordic_busy;
    logic direct_cordic_valid;
    logic signed [33:0] direct_cordic_x;
    logic signed [33:0] direct_cordic_y;
    logic signed [31:0] direct_cordic_z;
    logic [4:0] direct_cordic_count;
    logic signed [31:0] direct_cordic_cos;
    logic signed [31:0] direct_cordic_sin;
    logic [31:0] direct_cordic_samples;
    logic direct_cordic_batch;

    /*
     * The Vitis model naturally submits ten rays at a time.  A 16-entry
     * phase/result queue removes the per-ray posted-write acknowledgement and
     * status polling across the lightweight HPS bridge.  Address 23 pops one
     * complete cosine/sine pair after its sine word has been sampled.
     */
    logic signed [31:0] batch_phase_fifo [0:15];
    logic signed [31:0] batch_cos_fifo [0:15];
    logic signed [31:0] batch_sin_fifo [0:15];
    logic [3:0] batch_phase_write_ptr;
    logic [3:0] batch_phase_read_ptr;
    logic [3:0] batch_result_write_ptr;
    logic [3:0] batch_result_read_ptr;
    logic [4:0] batch_phase_count;
    logic [4:0] batch_result_count;
    logic batch_phase_push;
    logic batch_phase_start;
    logic batch_result_pop;
    logic legacy_direct_start;
    logic batch_write_q;
    logic signed [31:0] batch_writedata_q;

    (* multstyle = "logic" *)
    logic signed [35:0] vector_product [0:63];
    logic signed [36:0] dot_sum1 [0:31];
    logic signed [37:0] dot_sum2 [0:15];
    logic signed [38:0] dot_sum3 [0:7];
    logic signed [39:0] dot_sum4 [0:3];
    logic signed [40:0] dot_sum5 [0:1];
    logic signed [41:0] dot_sum6;
    logic [6:0] dot_valid;
    logic signed [63:0] dot_result;

    logic [31:0] mul_multiplier;
    logic [63:0] mul_accumulator;
    logic [63:0] mul_shifted;
    logic [5:0] mul_count;
    logic mul_negative;
    logic mul_mac;
    logic signed [63:0] mul_signed_result;
    integer i;

    function automatic logic [31:0] xorshift32(input logic [31:0] value);
        logic [31:0] next_value;
        begin
            next_value = value ^ (value << 13);
            next_value = next_value ^ (next_value >> 17);
            next_value = next_value ^ (next_value << 5);
            xorshift32 = next_value;
        end
    endfunction

    function automatic logic signed [31:0] cordic_angle(
        input logic [4:0] index
    );
        begin
            case (index)
                0:  cordic_angle = 32'sd210828714; // atan(2^-0) * 2^28
                1:  cordic_angle = 32'sd124459457;
                2:  cordic_angle = 32'sd65760959;
                3:  cordic_angle = 32'sd33381290;
                4:  cordic_angle = 32'sd16755422;
                5:  cordic_angle = 32'sd8385879;
                6:  cordic_angle = 32'sd4193963;
                7:  cordic_angle = 32'sd2097109;
                8:  cordic_angle = 32'sd1048571;
                9:  cordic_angle = 32'sd524287;
                10: cordic_angle = 32'sd262144;
                11: cordic_angle = 32'sd131072;
                12: cordic_angle = 32'sd65536;
                13: cordic_angle = 32'sd32768;
                14: cordic_angle = 32'sd16384;
                default: cordic_angle = 32'sd8192;
            endcase
        end
    endfunction

    /*
     * Direct-port phases use Q3.29.  Keep a native-Q29 table instead of
     * shifting the microcode Q28 table so iterations 16..29 retain their
     * low-order angle bits.  Thirty iterations make the result comparable
     * to the original 32-bit Xilinx CORDIC rather than the former 16-step
     * approximation.
     */
    function automatic logic signed [31:0] direct_cordic_angle(
        input logic [4:0] index
    );
        begin
            case (index)
                0:  direct_cordic_angle = 32'sd421657428;
                1:  direct_cordic_angle = 32'sd248918914;
                2:  direct_cordic_angle = 32'sd131521918;
                3:  direct_cordic_angle = 32'sd66762580;
                4:  direct_cordic_angle = 32'sd33510844;
                5:  direct_cordic_angle = 32'sd16771758;
                6:  direct_cordic_angle = 32'sd8387926;
                7:  direct_cordic_angle = 32'sd4194218;
                8:  direct_cordic_angle = 32'sd2097142;
                9:  direct_cordic_angle = 32'sd1048574;
                10: direct_cordic_angle = 32'sd524288;
                11: direct_cordic_angle = 32'sd262144;
                12: direct_cordic_angle = 32'sd131072;
                13: direct_cordic_angle = 32'sd65536;
                14: direct_cordic_angle = 32'sd32768;
                15: direct_cordic_angle = 32'sd16384;
                16: direct_cordic_angle = 32'sd8192;
                17: direct_cordic_angle = 32'sd4096;
                18: direct_cordic_angle = 32'sd2048;
                19: direct_cordic_angle = 32'sd1024;
                20: direct_cordic_angle = 32'sd512;
                21: direct_cordic_angle = 32'sd256;
                22: direct_cordic_angle = 32'sd128;
                23: direct_cordic_angle = 32'sd64;
                24: direct_cordic_angle = 32'sd32;
                25: direct_cordic_angle = 32'sd16;
                26: direct_cordic_angle = 32'sd8;
                27: direct_cordic_angle = 32'sd4;
                28: direct_cordic_angle = 32'sd2;
                default: direct_cordic_angle = 32'sd1;
            endcase
        end
    endfunction

    assign avs_waitrequest = 1'b0;
    assign legacy_direct_start =
        avs_write && avs_byteenable[0] && avs_address == 6'd15 &&
        !direct_cordic_busy;
    assign batch_phase_push =
        batch_write_q &&
        batch_phase_count < 16;
    assign batch_phase_start =
        !direct_cordic_busy && batch_phase_count != 0 &&
        !legacy_direct_start;
    assign batch_result_pop =
        avs_read && avs_address == 6'd23 && batch_result_count != 0;

    always_comb begin
        case (avs_address)
            6'd0: avs_readdata = CORE_ID;
            6'd1: avs_readdata = {29'd0, error, done, running};
            6'd2: avs_readdata = {16'd0, pc, 4'd0, state};
            6'd3: avs_readdata = rng_state;
            6'd4: avs_readdata = {24'd0, program_index};
            /* Program readback is unused by the runtime.  Keeping this port
             * asynchronous prevents M10K inference and creates thousands of
             * CSR-to-memory timing endpoints. */
            6'd5: avs_readdata = 32'd0;
            6'd6: avs_readdata = {16'd0, end_pc, start_pc};
            6'd7: avs_readdata = {28'd0, register_index};
            6'd8: avs_readdata = registers[register_index];
            6'd9: avs_readdata = {24'd0, vector_bank, vector_index};
            6'd10: avs_readdata = vector_bank ?
                {{14{vector_b[vector_index][17]}}, vector_b[vector_index]} :
                {{14{vector_a[vector_index][17]}}, vector_a[vector_index]};
            6'd11: avs_readdata = dot_result[31:0];
            6'd12: avs_readdata = dot_result[63:32];
            6'd13: avs_readdata = cycle_count;
            6'd14: avs_readdata = {16'd0, rng_state[31:16]};
            6'd15: avs_readdata = 32'd0;
            6'd16: avs_readdata =
                {30'd0, direct_cordic_valid, direct_cordic_busy};
            6'd17: avs_readdata = direct_cordic_cos;
            6'd18: avs_readdata = direct_cordic_sin;
            6'd19: avs_readdata = direct_cordic_samples;
            6'd20: avs_readdata = 32'd0;
            6'd21: avs_readdata =
                {15'd0, direct_cordic_busy, 3'd0, batch_result_count,
                 3'd0, batch_phase_count};
            6'd22: avs_readdata =
                batch_result_count != 0 ?
                batch_cos_fifo[batch_result_read_ptr] : 32'd0;
            6'd23: avs_readdata =
                batch_result_count != 0 ?
                batch_sin_fifo[batch_result_read_ptr] : 32'd0;
            6'd24: avs_readdata = 32'd0;
            default: avs_readdata = 32'd0;
        endcase
    end

    /* Physical SIMD multipliers followed by a fully registered reduction. */
    always_ff @(posedge clk or negedge core_reset_n) begin
        if (!core_reset_n) begin
            dot_valid <= 0;
            dot_result <= 0;
        end else begin
            dot_valid[0] <= state == ST_EXEC &&
                            pending_opcode == OP_DOT;
            for (i = 0; i < 64; i = i + 1) begin
                if (i < VECTOR_LANES)
                    vector_product[i] <= vector_a[i] * vector_b[i];
                else
                    vector_product[i] <= 0;
            end
            dot_valid[1] <= dot_valid[0];
            for (i = 0; i < 32; i = i + 1)
                dot_sum1[i] <= vector_product[2*i] + vector_product[2*i+1];
            dot_valid[2] <= dot_valid[1];
            for (i = 0; i < 16; i = i + 1)
                dot_sum2[i] <= dot_sum1[2*i] + dot_sum1[2*i+1];
            dot_valid[3] <= dot_valid[2];
            for (i = 0; i < 8; i = i + 1)
                dot_sum3[i] <= dot_sum2[2*i] + dot_sum2[2*i+1];
            dot_valid[4] <= dot_valid[3];
            for (i = 0; i < 4; i = i + 1)
                dot_sum4[i] <= dot_sum3[2*i] + dot_sum3[2*i+1];
            dot_valid[5] <= dot_valid[4];
            for (i = 0; i < 2; i = i + 1)
                dot_sum5[i] <= dot_sum4[2*i] + dot_sum4[2*i+1];
            dot_valid[6] <= dot_valid[5];
            dot_sum6 <= dot_sum5[0] + dot_sum5[1];
            if (dot_valid[6])
                dot_result <= {{22{dot_sum6[41]}}, dot_sum6};
        end
    end

    /*
     * Program storage is intentionally not part of the asynchronously-reset
     * execution process.  The contents are software-loaded before start and
     * need no reset value; a synchronous-only write port avoids a false
     * reset-network data path into every program-memory bit.
     */
    always_ff @(posedge clk) begin
        if (!core_reset_n) begin
            program_write_q <= 1'b0;
            program_writedata_q <= 32'd0;
        end else begin
            program_write_q <= avs_write && avs_byteenable[0] &&
                               avs_address == 6'd5;
            program_writedata_q <= avs_writedata;
            if (program_write_q)
                program_mem[program_index] <= program_writedata_q;
        end
    end

    always_ff @(posedge clk or negedge core_reset_n) begin
        logic [31:0] next_rng;
        logic [49:0] shifted_remainder;
        logic [49:0] sqrt_trial;
        logic signed [33:0] next_cordic_x;
        logic signed [33:0] next_cordic_y;
        logic signed [33:0] next_direct_cordic_x;
        logic signed [33:0] next_direct_cordic_y;
        if (!core_reset_n) begin
            state <= ST_IDLE;
            running <= 1'b0;
            done <= 1'b0;
            error <= 1'b0;
            program_index <= 0;
            vector_index <= 0;
            vector_bank <= 0;
            register_index <= 0;
            start_pc <= 0;
            end_pc <= 8'hff;
            pc <= 0;
            instruction <= 0;
            cycle_count <= 0;
            rng_state <= 32'h1ace_b00c;
            pending_dst <= 0;
            pending_dst_onehot <= 0;
            pending_src_a <= 0;
            pending_src_b <= 0;
            pending_opcode <= 0;
            pending_operand_a <= 0;
            pending_operand_b <= 0;
            hw_write_valid <= 0;
            hw_write_mask <= 0;
            hw_write_data <= 0;
            hw_write2_valid <= 0;
            hw_write2_mask <= 0;
            hw_write2_data <= 0;
            gaussian_count <= 0;
            gaussian_sum <= 0;
            sqrt_radicand <= 0;
            sqrt_remainder <= 0;
            sqrt_root <= 0;
            sqrt_count <= 0;
            cordic_x <= 0;
            cordic_y <= 0;
            cordic_z <= 0;
            cordic_count <= 0;
            direct_cordic_busy <= 1'b0;
            direct_cordic_valid <= 1'b0;
            direct_cordic_x <= 0;
            direct_cordic_y <= 0;
            direct_cordic_z <= 0;
            direct_cordic_count <= 0;
            direct_cordic_cos <= 0;
            direct_cordic_sin <= 0;
            direct_cordic_samples <= 0;
            direct_cordic_batch <= 1'b0;
            batch_write_q <= 1'b0;
            batch_phase_write_ptr <= 0;
            batch_phase_read_ptr <= 0;
            batch_result_write_ptr <= 0;
            batch_result_read_ptr <= 0;
            batch_phase_count <= 0;
            batch_result_count <= 0;
            mul_multiplier <= 0;
            mul_accumulator <= 0;
            mul_shifted <= 0;
            mul_count <= 0;
            mul_negative <= 1'b0;
            mul_mac <= 1'b0;
            mul_signed_result <= 0;
            for (i = 0; i < 16; i = i + 1)
                registers[i] <= 0;
            for (i = 0; i < VECTOR_LANES; i = i + 1) begin
                vector_a[i] <= 0;
                vector_b[i] <= 0;
            end
        end else begin
            hw_write_valid <= 1'b0;
            hw_write2_valid <= 1'b0;
            for (i = 0; i < 16; i = i + 1) begin
                if (hw_write_valid && hw_write_mask[i])
                    registers[i] <= hw_write_data;
                if (hw_write2_valid && hw_write2_mask[i])
                    registers[i] <= hw_write2_data;
            end
            batch_write_q <= avs_write && avs_byteenable[0] &&
                             avs_address == 6'd20;
            batch_writedata_q <= avs_writedata;
            if (running)
                cycle_count <= cycle_count + 1'b1;

            if (avs_write && avs_byteenable[0]) begin
                case (avs_address)
                    6'd1: begin
                        if (avs_writedata[2]) begin
                            state <= ST_IDLE;
                            running <= 1'b0;
                            done <= 1'b0;
                            error <= 1'b0;
                            cycle_count <= 0;
                        end
                        if (avs_writedata[1]) begin
                            state <= ST_IDLE;
                            running <= 1'b0;
                        end
                        if (avs_writedata[0] && !running) begin
                            pc <= start_pc;
                            state <= ST_FETCH;
                            running <= 1'b1;
                            done <= 1'b0;
                            error <= 1'b0;
                            cycle_count <= 0;
                        end
                    end
                    6'd3: rng_state <=
                        avs_writedata == 0 ? 32'h1ace_b00c :
                        avs_writedata;
                    6'd4: program_index <= avs_writedata[7:0];
                    6'd5: begin end
                    6'd6: begin
                        start_pc <= avs_writedata[7:0];
                        end_pc <= avs_writedata[15:8];
                    end
                    6'd7: register_index <= avs_writedata[3:0];
                    6'd8: registers[register_index] <= avs_writedata;
                    6'd9: begin
                        vector_index <= avs_writedata[5:0];
                        vector_bank <= avs_writedata[6];
                    end
                    6'd10: begin
                        if (vector_index < VECTOR_LANES) begin
                            if (vector_bank)
                                vector_b[vector_index] <=
                                    avs_writedata[17:0];
                            else
                                vector_a[vector_index] <=
                                    avs_writedata[17:0];
                        end
                    end
                    6'd15: begin
                        if (!direct_cordic_busy) begin
                            /*
                             * The original Vitis input is phase*2^29 over
                             * [-pi,+pi]. Pre-rotate the outer quadrants so
                             * the 30-step CORDIC always starts inside its
                             * convergence interval.
                             */
                            if ($signed(avs_writedata) >
                                32'sd843314857) begin
                                direct_cordic_x <= -34'sd652032874;
                                direct_cordic_z <=
                                    $signed(avs_writedata) -
                                    32'sd1686629713;
                            end else if ($signed(avs_writedata) <
                                         -32'sd843314857) begin
                                direct_cordic_x <= -34'sd652032874;
                                direct_cordic_z <=
                                    $signed(avs_writedata) +
                                    32'sd1686629713;
                            end else begin
                                direct_cordic_x <= 34'sd652032874;
                                direct_cordic_z <=
                                    $signed(avs_writedata);
                            end
                            direct_cordic_y <= 0;
                            direct_cordic_count <= 0;
                            direct_cordic_busy <= 1'b1;
                            direct_cordic_valid <= 1'b0;
                            direct_cordic_batch <= 1'b0;
                            direct_cordic_samples <=
                                direct_cordic_samples + 1'b1;
                        end
                    end
                    6'd20: begin end
                    6'd24: begin
                        if (avs_writedata[0] &&
                            !direct_cordic_busy) begin
                            batch_phase_write_ptr <= 0;
                            batch_phase_read_ptr <= 0;
                            batch_result_write_ptr <= 0;
                            batch_result_read_ptr <= 0;
                        end
                    end
                    default: begin end
                endcase
            end

            if (batch_phase_push) begin
                batch_phase_fifo[batch_phase_write_ptr] <=
                    batch_writedata_q;
                batch_phase_write_ptr <=
                    batch_phase_write_ptr + 1'b1;
            end

            if (batch_phase_start) begin
                if (batch_phase_fifo[batch_phase_read_ptr] >
                    32'sd843314857) begin
                    direct_cordic_x <= -34'sd652032874;
                    direct_cordic_z <=
                        batch_phase_fifo[batch_phase_read_ptr] -
                        32'sd1686629713;
                end else if (batch_phase_fifo[batch_phase_read_ptr] <
                             -32'sd843314857) begin
                    direct_cordic_x <= -34'sd652032874;
                    direct_cordic_z <=
                        batch_phase_fifo[batch_phase_read_ptr] +
                        32'sd1686629713;
                end else begin
                    direct_cordic_x <= 34'sd652032874;
                    direct_cordic_z <=
                        batch_phase_fifo[batch_phase_read_ptr];
                end
                direct_cordic_y <= 0;
                direct_cordic_count <= 0;
                direct_cordic_busy <= 1'b1;
                direct_cordic_valid <= 1'b0;
                direct_cordic_batch <= 1'b1;
                direct_cordic_samples <= direct_cordic_samples + 1'b1;
                batch_phase_read_ptr <= batch_phase_read_ptr + 1'b1;
            end

            if (direct_cordic_busy) begin
                if (direct_cordic_z >= 0) begin
                    next_direct_cordic_x =
                        direct_cordic_x -
                        (direct_cordic_y >>> direct_cordic_count);
                    next_direct_cordic_y =
                        direct_cordic_y +
                        (direct_cordic_x >>> direct_cordic_count);
                    direct_cordic_z <= direct_cordic_z -
                        direct_cordic_angle(direct_cordic_count);
                end else begin
                    next_direct_cordic_x =
                        direct_cordic_x +
                        (direct_cordic_y >>> direct_cordic_count);
                    next_direct_cordic_y =
                        direct_cordic_y -
                        (direct_cordic_x >>> direct_cordic_count);
                    direct_cordic_z <= direct_cordic_z +
                        direct_cordic_angle(direct_cordic_count);
                end
                direct_cordic_x <= next_direct_cordic_x;
                direct_cordic_y <= next_direct_cordic_y;
                if (direct_cordic_count == 29) begin
                    direct_cordic_cos <= next_direct_cordic_x[31:0];
                    direct_cordic_sin <= next_direct_cordic_y[31:0];
                    if (direct_cordic_batch &&
                        batch_result_count < 16) begin
                        batch_cos_fifo[batch_result_write_ptr] <=
                            next_direct_cordic_x[31:0];
                        batch_sin_fifo[batch_result_write_ptr] <=
                            next_direct_cordic_y[31:0];
                        batch_result_write_ptr <=
                            batch_result_write_ptr + 1'b1;
                    end
                    direct_cordic_busy <= 1'b0;
                    direct_cordic_valid <= 1'b1;
                end else begin
                    direct_cordic_count <=
                        direct_cordic_count + 1'b1;
                end
            end

            if (batch_result_pop)
                batch_result_read_ptr <= batch_result_read_ptr + 1'b1;

            if (avs_write && avs_byteenable[0] &&
                avs_address == 6'd24 && avs_writedata[0] &&
                !direct_cordic_busy) begin
                batch_phase_count <= 0;
                batch_result_count <= 0;
            end else begin
                case ({batch_phase_push, batch_phase_start})
                    2'b10: batch_phase_count <= batch_phase_count + 1'b1;
                    2'b01: batch_phase_count <= batch_phase_count - 1'b1;
                    default: begin end
                endcase
                case ({direct_cordic_busy &&
                       direct_cordic_count == 29 &&
                       direct_cordic_batch &&
                       batch_result_count < 16,
                       batch_result_pop})
                    2'b10: batch_result_count <= batch_result_count + 1'b1;
                    2'b01: batch_result_count <= batch_result_count - 1'b1;
                    default: begin end
                endcase
            end

            case (state)
                ST_IDLE: begin end
                ST_FETCH: begin
                    instruction <= program_mem[pc];
                    state <= ST_DECODE;
                end
                ST_DECODE: begin
                    pending_opcode <= instruction[31:28];
                    pending_dst <= instruction[27:24];
                    pending_dst_onehot <= 16'b1 << instruction[27:24];
                    pending_src_a <= instruction[23:20];
                    pending_src_b <= instruction[19:16];
                    pending_operand_a <= registers[instruction[23:20]];
                    pending_operand_b <= registers[instruction[19:16]];
                    state <= ST_EXEC;
                end
                ST_EXEC: begin
                    case (pending_opcode)
                        OP_NOP: begin
                            pc <= pc + 1'b1;
                            state <= ST_FETCH;
                        end
                        OP_ADD: begin
                            hw_write_valid <= 1'b1;
                            hw_write_mask <= pending_dst_onehot;
                            hw_write_data <= pending_operand_a +
                                             pending_operand_b;
                            pc <= pc + 1'b1;
                            state <= ST_FETCH;
                        end
                        OP_SUB: begin
                            hw_write_valid <= 1'b1;
                            hw_write_mask <= pending_dst_onehot;
                            hw_write_data <= pending_operand_a -
                                             pending_operand_b;
                            pc <= pc + 1'b1;
                            state <= ST_FETCH;
                        end
                        OP_MUL, OP_MAC: begin
                            /*
                             * Iterative signed 32x32 multiply.  The former
                             * single-cycle logic multiplier produced a
                             * roughly 15 ns register-to-register path.  A
                             * 64-bit add/shift step per clock uses more
                             * registers but closes the 100 MHz model domain
                             * without consuming DSPs reserved by convolution.
                             */
                            mul_multiplier <= pending_operand_b[31] ?
                                -pending_operand_b : pending_operand_b;
                            mul_shifted <= {32'd0,
                                pending_operand_a[31] ?
                                -pending_operand_a : pending_operand_a};
                            mul_accumulator <= 0;
                            mul_count <= 0;
                            mul_negative <=
                                pending_operand_a[31] ^ pending_operand_b[31];
                            mul_mac <= pending_opcode == OP_MAC;
                            state <= ST_MUL;
                        end
                        OP_UNIFORM: begin
                            next_rng = xorshift32(rng_state);
                            rng_state <= next_rng;
                            hw_write_valid <= 1'b1;
                            hw_write_mask <= pending_dst_onehot;
                            hw_write_data <= {16'd0, next_rng[31:16]};
                            pc <= pc + 1'b1;
                            state <= ST_FETCH;
                        end
                        OP_GAUSSIAN: begin
                            gaussian_count <= 0;
                            gaussian_sum <= 0;
                            state <= ST_GAUSS;
                        end
                        OP_SQRT: begin
                            if (pending_operand_a[31]) begin
                                hw_write_valid <= 1'b1;
                                hw_write_mask <= pending_dst_onehot;
                                hw_write_data <= 0;
                                error <= 1'b1;
                                pc <= pc + 1'b1;
                                state <= ST_FETCH;
                            end else begin
                                sqrt_radicand <=
                                    {pending_operand_a, 16'd0};
                                sqrt_remainder <= 0;
                                sqrt_root <= 0;
                                sqrt_count <= 0;
                                state <= ST_SQRT;
                            end
                        end
                        OP_SINCOS: begin
                            cordic_x <= 34'sd652032874; // 0.607252935 Q1.30
                            cordic_y <= 0;
                            cordic_z <= pending_operand_a;
                            cordic_count <= 0;
                            state <= ST_CORDIC;
                        end
                        OP_DOT: state <= ST_DOT_WAIT;
                        OP_MARKOV: begin
                            next_rng = xorshift32(rng_state);
                            rng_state <= next_rng;
                            if (next_rng[31:16] <
                                pending_operand_a[15:0])
                                begin
                                    hw_write_valid <= 1'b1;
                                    hw_write_mask <= pending_dst_onehot;
                                    hw_write_data <= pending_operand_b;
                                end
                            pc <= pc + 1'b1;
                            state <= ST_FETCH;
                        end
                        OP_HALT: begin
                            running <= 1'b0;
                            done <= 1'b1;
                            state <= ST_IDLE;
                        end
                        default: begin
                            error <= 1'b1;
                            running <= 1'b0;
                            state <= ST_IDLE;
                        end
                    endcase
                    if (pc == end_pc &&
                        pending_opcode != OP_HALT) begin
                        running <= 1'b0;
                        done <= 1'b1;
                        state <= ST_IDLE;
                    end
                end
                ST_GAUSS: begin
                    next_rng = xorshift32(rng_state);
                    rng_state <= next_rng;
                    gaussian_sum <= gaussian_sum +
                                    $signed({1'b0, next_rng[31:16]});
                    if (gaussian_count == 11) begin
                        hw_write_valid <= 1'b1;
                        hw_write_mask <= pending_dst_onehot;
                        hw_write_data <= gaussian_sum +
                                         $signed({1'b0,
                                                  next_rng[31:16]}) -
                                         24'sd393216;
                        pc <= pc + 1'b1;
                        state <= ST_FETCH;
                    end else
                        gaussian_count <= gaussian_count + 1'b1;
                end
                ST_SQRT: begin
                    shifted_remainder =
                        (sqrt_remainder << 2) | sqrt_radicand[47:46];
                    sqrt_trial = {24'd0, sqrt_root, 2'b01};
                    sqrt_radicand <= sqrt_radicand << 2;
                    if (shifted_remainder >= sqrt_trial) begin
                        sqrt_remainder <= shifted_remainder - sqrt_trial;
                        sqrt_root <= {sqrt_root[22:0], 1'b1};
                    end else begin
                        sqrt_remainder <= shifted_remainder;
                        sqrt_root <= {sqrt_root[22:0], 1'b0};
                    end
                    if (sqrt_count == 23) begin
                        hw_write_valid <= 1'b1;
                        hw_write_mask <= pending_dst_onehot;
                        hw_write_data <= {8'd0, sqrt_root[22:0],
                                          shifted_remainder >= sqrt_trial};
                        pc <= pc + 1'b1;
                        state <= ST_FETCH;
                    end else
                        sqrt_count <= sqrt_count + 1'b1;
                end
                ST_CORDIC: begin
                    if (cordic_z >= 0) begin
                        next_cordic_x =
                            cordic_x - (cordic_y >>> cordic_count);
                        next_cordic_y =
                            cordic_y + (cordic_x >>> cordic_count);
                        cordic_z <= cordic_z -
                                    cordic_angle(cordic_count);
                    end else begin
                        next_cordic_x =
                            cordic_x + (cordic_y >>> cordic_count);
                        next_cordic_y =
                            cordic_y - (cordic_x >>> cordic_count);
                        cordic_z <= cordic_z +
                                    cordic_angle(cordic_count);
                    end
                    cordic_x <= next_cordic_x;
                    cordic_y <= next_cordic_y;
                    if (cordic_count == 15) begin
                        hw_write_valid <= 1'b1;
                        hw_write_mask <= pending_dst_onehot;
                        hw_write_data <= next_cordic_x[31:0];
                        hw_write2_valid <= 1'b1;
                        hw_write2_mask <= {pending_dst_onehot[14:0],
                                           pending_dst_onehot[15]};
                        hw_write2_data <= next_cordic_y[31:0];
                        pc <= pc + 1'b1;
                        state <= ST_FETCH;
                    end else
                        cordic_count <= cordic_count + 1'b1;
                end
                ST_DOT_WAIT: begin
                    if (dot_valid[6]) begin
                        hw_write_valid <= 1'b1;
                        hw_write_mask <= pending_dst_onehot;
                        hw_write_data <= dot_sum6[33:2];
                        pc <= pc + 1'b1;
                        state <= ST_FETCH;
                    end
                end
                ST_MUL: begin
                    if (mul_multiplier[0])
                        mul_accumulator <=
                            mul_accumulator + mul_shifted;
                    mul_multiplier <= mul_multiplier >> 1;
                    mul_shifted <= mul_shifted << 1;
                    if (mul_count == 31) begin
                        state <= ST_MUL_SIGN;
                    end else
                        mul_count <= mul_count + 1'b1;
                end
                ST_MUL_SIGN: begin
                    mul_signed_result <= mul_negative ?
                        -$signed(mul_accumulator) :
                         $signed(mul_accumulator);
                    state <= ST_MUL_WRITE;
                end
                ST_MUL_WRITE: begin
                    hw_write_valid <= 1'b1;
                    hw_write_mask <= pending_dst_onehot;
                    hw_write_data <= (mul_signed_result >>> 16) +
                                     (mul_mac ?
                                      registers[pending_dst] : 0);
                    pc <= pc + 1'b1;
                    state <= ST_FETCH;
                end
                default: state <= ST_IDLE;
            endcase
        end
    end
endmodule
