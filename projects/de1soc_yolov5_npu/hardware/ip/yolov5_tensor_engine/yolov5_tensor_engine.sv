`timescale 1ns/1ps
module yolov5_tensor_engine (
    input  logic         clk,
    input  logic         reset_n,
    input  logic [15:0]  avs_address,
    input  logic         avs_read,
    output logic [31:0]  avs_readdata,
    input  logic         avs_write,
    input  logic [31:0]  avs_writedata,
    input  logic [3:0]   avs_byteenable,
    output logic         avs_waitrequest
);
    localparam int OUTPUT_CHANNELS = 29;
    localparam int DOT3_UNITS      = 87;
    localparam int K_GROUP_MAX     = 256;
    localparam int MACS_PER_CYCLE  = 261;

    localparam logic [31:0] ENGINE_ID = 32'h4e50_5532; // "NPU2"
    localparam logic [31:0] CAPS      = 32'h091d_5700; // 9 lanes, 29 OC, 87 physical DSP
    localparam logic [1:0] OP_DOT      = 2'd1;
    localparam logic [1:0] OP_DOT_RELU = 2'd2;

    localparam logic [15:0] REG_ID       = 16'h0000;
    localparam logic [15:0] REG_CAPS     = 16'h0001;
    localparam logic [15:0] REG_PEAK_MAC = 16'h0002;
    localparam logic [15:0] REG_CONTROL  = 16'h0004;
    localparam logic [15:0] REG_STATUS   = 16'h0005;
    localparam logic [15:0] REG_K_GROUPS = 16'h0006;
    localparam logic [15:0] REG_CYCLES   = 16'h0007;
    localparam logic [15:0] REG_JOBS     = 16'h0008;
    localparam logic [15:0] REG_MACS     = 16'h0009;
    localparam logic [15:0] BIAS_BASE    = 16'h0100;
    localparam logic [15:0] RESULT_BASE  = 16'h0140;
    localparam logic [15:0] ACT_LO_BASE  = 16'h0400;
    localparam logic [15:0] ACT_MID_BASE = 16'h0500;
    localparam logic [15:0] ACT_HI_BASE  = 16'h0600;
    localparam logic [15:0] WEIGHT_BASE  = 16'h1000;
    localparam logic [15:0] WEIGHT_LAST  = 16'h66ff;

    logic [31:0] act_mem_lo  [0:K_GROUP_MAX-1];
    logic [31:0] act_mem_mid [0:K_GROUP_MAX-1];
    logic [7:0]  act_mem_hi  [0:K_GROUP_MAX-1];
    logic [23:0] weight_mem  [0:DOT3_UNITS-1][0:K_GROUP_MAX-1];

    logic signed [31:0] bias          [0:OUTPUT_CHANNELS-1];
    logic signed [31:0] accumulator   [0:OUTPUT_CHANNELS-1];
    logic signed [31:0] result_raw    [0:OUTPUT_CHANNELS-1];
    logic signed [31:0] result_output [0:OUTPUT_CHANNELS-1];

    logic [71:0] act_q;
    logic [23:0] weight_q [0:DOT3_UNITS-1];
    logic signed [19:0] dot3_sum [0:DOT3_UNITS-1];
    logic signed [21:0] block_sum [0:OUTPUT_CHANNELS-1];

    logic [8:0] k_groups;
    logic [8:0] issue_count;
    logic [1:0] active_opcode;
    logic [31:0] cycle_count;
    logic [31:0] job_count;
    logic [31:0] mac_count;
    logic busy;
    logic done;
    logic error;
    logic issue_valid;
    logic multiply_valid;
    logic dot3_valid;
    logic reduce_valid;
    logic issue_last;
    logic multiply_last;
    logic dot3_last;
    logic reduce_last;
    logic issue_fire;

    integer index;

    function automatic logic signed [8:0] sx9(input logic [7:0] value);
        sx9 = $signed({value[7], value});
    endfunction

    assign issue_fire = busy && (issue_count < k_groups);

    always_comb begin
        avs_waitrequest = 1'b0;
        avs_readdata = 32'h0000_0000;
        if (avs_read) begin
            case (avs_address)
                REG_ID:       avs_readdata = ENGINE_ID;
                REG_CAPS:     avs_readdata = CAPS;
                REG_PEAK_MAC: avs_readdata = MACS_PER_CYCLE;
                REG_CONTROL:  avs_readdata = {22'd0, active_opcode, 8'd0};
                REG_STATUS:   avs_readdata = {29'd0, error, done, busy};
                REG_K_GROUPS: avs_readdata = {23'd0, k_groups};
                REG_CYCLES:   avs_readdata = cycle_count;
                REG_JOBS:     avs_readdata = job_count;
                REG_MACS:     avs_readdata = mac_count;
                default: begin
                    if (avs_address >= BIAS_BASE &&
                            avs_address < BIAS_BASE + OUTPUT_CHANNELS)
                        avs_readdata = bias[avs_address - BIAS_BASE];
                    else if (avs_address >= RESULT_BASE &&
                            avs_address < RESULT_BASE + OUTPUT_CHANNELS)
                        avs_readdata = result_output[avs_address - RESULT_BASE];
                end
            endcase
        end
    end

    // Memories intentionally have no reset so Quartus can infer M10K blocks.
    always_ff @(posedge clk) begin
        if (avs_write && !busy) begin
            if (avs_address >= ACT_LO_BASE && avs_address < ACT_LO_BASE + 16'h0100)
                act_mem_lo[avs_address[7:0]] <= avs_writedata;
            else if (avs_address >= ACT_MID_BASE && avs_address < ACT_MID_BASE + 16'h0100)
                act_mem_mid[avs_address[7:0]] <= avs_writedata;
            else if (avs_address >= ACT_HI_BASE && avs_address < ACT_HI_BASE + 16'h0100)
                act_mem_hi[avs_address[7:0]] <= avs_writedata[7:0];
        end
    end

    // First pipeline stage: one synchronous read from every memory bank.
    always_ff @(posedge clk) begin
        if (issue_fire) begin
            act_q <= {
                act_mem_hi[issue_count[7:0]],
                act_mem_mid[issue_count[7:0]],
                act_mem_lo[issue_count[7:0]]
            };
        end
    end

    // 87 dot-3 units. Each uses one dual-multiply DSP plus one ALM multiplier,
    // mapping the array deterministically to all 87 physical Cyclone V
    // variable-precision DSP blocks on 5CSEMA5F31C6.
    genvar bank;
    generate
        for (bank = 0; bank < DOT3_UNITS; bank = bank + 1) begin : gen_dot3
            localparam int LANE0 = (bank % 3) * 3;
            localparam logic [15:0] BANK_BASE = WEIGHT_BASE + (bank * 16'h0100);
            always_ff @(posedge clk) begin
                if (avs_write && !busy &&
                        avs_address >= BANK_BASE &&
                        avs_address < BANK_BASE + 16'h0100)
                    weight_mem[bank][avs_address[7:0]] <= avs_writedata[23:0];
                if (issue_fire)
                    weight_q[bank] <= weight_mem[bank][issue_count[7:0]];
            end
            logic signed [19:0] pair_comb;
            logic signed [17:0] logic_product_comb;
            logic signed [19:0] pair_reg;
            logic signed [17:0] logic_product_reg;
            int8_dot3_dsp dot3_dsp (
                .a0(sx9(act_q[(LANE0 * 8) +: 8])),
                .a1(sx9(act_q[((LANE0 + 1) * 8) +: 8])),
                .a2(sx9(act_q[((LANE0 + 2) * 8) +: 8])),
                .b0(sx9(weight_q[bank][7:0])),
                .b1(sx9(weight_q[bank][15:8])),
                .b2(sx9(weight_q[bank][23:16])),
                .pair_result(pair_comb),
                .logic_product(logic_product_comb)
            );
            always_ff @(posedge clk) begin
                if (issue_valid) begin
                    pair_reg          <= pair_comb;
                    logic_product_reg <= logic_product_comb;
                end
                if (multiply_valid)
                    dot3_sum[bank] <= pair_reg + logic_product_reg;
            end
        end
    endgenerate

    genvar channel;
    generate
        for (channel = 0; channel < OUTPUT_CHANNELS; channel = channel + 1) begin : gen_reduce
            always_ff @(posedge clk) begin
                if (dot3_valid) begin
                    block_sum[channel] <=
                        $signed(dot3_sum[channel * 3])
                      + $signed(dot3_sum[channel * 3 + 1])
                      + $signed(dot3_sum[channel * 3 + 2]);
                end
            end
        end
    endgenerate

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            k_groups       <= 9'd1;
            issue_count    <= '0;
            active_opcode  <= '0;
            cycle_count    <= '0;
            job_count      <= '0;
            mac_count      <= '0;
            busy           <= 1'b0;
            done           <= 1'b0;
            error          <= 1'b0;
            issue_valid    <= 1'b0;
            multiply_valid <= 1'b0;
            dot3_valid     <= 1'b0;
            reduce_valid   <= 1'b0;
            issue_last     <= 1'b0;
            multiply_last  <= 1'b0;
            dot3_last      <= 1'b0;
            reduce_last    <= 1'b0;
            for (index = 0; index < OUTPUT_CHANNELS; index = index + 1) begin
                bias[index]          <= '0;
                accumulator[index]   <= '0;
                result_raw[index]    <= '0;
                result_output[index] <= '0;
            end
        end else begin
            if (busy) begin
                cycle_count    <= cycle_count + 1'b1;
                issue_valid    <= issue_fire;
                issue_last     <= issue_fire && ((issue_count + 1'b1) == k_groups);
                multiply_valid <= issue_valid;
                multiply_last  <= issue_last;
                dot3_valid     <= multiply_valid;
                dot3_last      <= multiply_last;
                reduce_valid   <= dot3_valid;
                reduce_last    <= dot3_last;

                if (issue_fire) begin
                    issue_count <= issue_count + 1'b1;
                    mac_count   <= mac_count + MACS_PER_CYCLE;
                end

                if (reduce_valid) begin
                    for (index = 0; index < OUTPUT_CHANNELS; index = index + 1) begin
                        if (reduce_last) begin
                            result_raw[index] <= accumulator[index] + $signed(block_sum[index]);
                            if (active_opcode == OP_DOT_RELU &&
                                    (accumulator[index] + $signed(block_sum[index])) < 0)
                                result_output[index] <= 32'sd0;
                            else
                                result_output[index] <= accumulator[index] + $signed(block_sum[index]);
                        end else begin
                            accumulator[index] <= accumulator[index] + $signed(block_sum[index]);
                        end
                    end
                    if (reduce_last) begin
                        busy      <= 1'b0;
                        done      <= 1'b1;
                        job_count <= job_count + 1'b1;
                    end
                end
            end else begin
                issue_valid    <= 1'b0;
                multiply_valid <= 1'b0;
                dot3_valid     <= 1'b0;
                reduce_valid   <= 1'b0;
                issue_last     <= 1'b0;
                multiply_last  <= 1'b0;
                dot3_last      <= 1'b0;
                reduce_last    <= 1'b0;
            end

            if (avs_write && !busy) begin
                if (avs_address >= BIAS_BASE &&
                        avs_address < BIAS_BASE + OUTPUT_CHANNELS) begin
                    for (index = 0; index < 4; index = index + 1)
                        if (avs_byteenable[index])
                            bias[avs_address - BIAS_BASE][(index * 8) +: 8]
                                <= avs_writedata[(index * 8) +: 8];
                end else begin
                    case (avs_address)
                        REG_CONTROL: begin
                            if (avs_writedata[1]) begin
                                done  <= 1'b0;
                                error <= 1'b0;
                            end
                            if (avs_writedata[0]) begin
                                done <= 1'b0;
                                if (k_groups == 0 || k_groups > K_GROUP_MAX ||
                                        ((avs_writedata[9:8] != OP_DOT) &&
                                         (avs_writedata[9:8] != OP_DOT_RELU))) begin
                                    error <= 1'b1;
                                end else begin
                                    active_opcode  <= avs_writedata[9:8];
                                    issue_count    <= 9'd0;
                                    cycle_count    <= 32'd0;
                                    mac_count      <= 32'd0;
                                    error          <= 1'b0;
                                    busy           <= 1'b1;
                                    issue_valid    <= 1'b0;
                                    multiply_valid <= 1'b0;
                                    dot3_valid     <= 1'b0;
                                    reduce_valid   <= 1'b0;
                                    for (index = 0; index < OUTPUT_CHANNELS; index = index + 1)
                                        accumulator[index] <= bias[index];
                                end
                            end
                        end
                        REG_K_GROUPS: if (avs_byteenable[0] || avs_byteenable[1])
                            k_groups <= avs_writedata[8:0];
                        default: begin end
                    endcase
                end
            end
        end
    end
endmodule

// Use one deterministic two-multiply DSP plus one explicitly logic-based
// signed 9x9 multiplier. This prevents Quartus's array-size-dependent packing
// heuristic while preserving one dot-3 result per cycle.
module int8_dot3_dsp (
    input  logic signed [8:0]  a0,
    input  logic signed [8:0]  a1,
    input  logic signed [8:0]  a2,
    input  logic signed [8:0]  b0,
    input  logic signed [8:0]  b1,
    input  logic signed [8:0]  b2,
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
        pair_result   = pair_sum;
        logic_product = product2;
    end
`else
    always_comb begin
        pair_result   = (a0 * b0) + (a1 * b1);
        logic_product = a2 * b2;
    end
`endif
endmodule
