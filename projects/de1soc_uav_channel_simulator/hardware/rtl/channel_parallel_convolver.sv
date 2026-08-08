`timescale 1ns/1ps

/*
 * 80-path real-input/complex-output channel convolution kernel.
 *
 * Throughput contract:
 *   - 40 lanes, one 16x16 real multiply for I and one for Q per lane.
 *   - Two consecutive path groups are issued for every accepted sample.
 *   - At 200 MHz, sample_ready is asserted every second cycle, sustaining
 *     the required 100 MS/s digital-mode input rate.
 *
 * Numerical contract:
 *   - x and H are signed Q1.20 (21-bit two's-complement).
 *   - every 21x21 product is reconstructed exactly from one 16x16 DSP
 *     product and ALM-based five-bit residual terms.
 *   - products are accumulated without truncation.
 *   - symmetric rounding followed by saturation produces signed Q1.20 I/Q.
 *
 * Memory architecture:
 *   - the 1024-sample delay line is replicated once per lane to provide
 *     40 independent reads per cycle;
 *   - each lane owns two paths, so coefficient storage has no read-port
 *     conflict;
 *   - coefficients have two banks. cfg_commit changes the active bank only
 *     between samples, with no bubble inside a snapshot.
 */
module channel_parallel_convolver #(
    parameter integer LANES = 40,
    parameter integer PATHS = 80,
    parameter integer HISTORY_DEPTH = 1024,
    parameter integer DATA_WIDTH = 21,
    parameter integer FRACTION_BITS = 20
) (
    input  logic                    clk,
    input  logic                    reset_n,
    input  logic                    soft_clear,

    input  logic                    cfg_write,
    input  logic                    cfg_bank,
    input  logic [6:0]              cfg_path,
    input  logic [9:0]              cfg_delay,
    input  logic signed [DATA_WIDTH-1:0] cfg_coeff_re,
    input  logic signed [DATA_WIDTH-1:0] cfg_coeff_im,
    input  logic                    cfg_commit,
    output logic                    active_bank,

    input  logic                    sample_valid,
    output logic                    sample_ready,
    input  logic signed [DATA_WIDTH-1:0] sample_in,

    output logic                    out_valid,
    output logic signed [DATA_WIDTH-1:0] out_re,
    output logic signed [DATA_WIDTH-1:0] out_im,
    output logic [31:0]             sample_count,
    output logic [31:0]             stall_count
);
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED" *)
    logic [1:0] local_reset_sync;
    wire core_reset_n = local_reset_sync[1];
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n)
            local_reset_sync <= 2'b00;
        else
            local_reset_sync <= {local_reset_sync[0], 1'b1};
    end

    /*
     * A DMA restart clears state across the complete 200 MHz pipeline.  Driving
     * every enable directly from the Avalon command register created a single
     * 10k+ fanout route.  Preserve eight local copies so each pipeline region
     * receives a short, registered clear tree.  The one-cycle delay is safe:
     * DMA read data cannot arrive in the command cycle, and the clear cycle
     * suppresses every valid stage before the first new sample is accepted.
     */
    (* preserve, dont_merge *) logic soft_clear_root;
    (* preserve, dont_merge *) logic [7:0] soft_clear_q;
    always_ff @(posedge clk or negedge core_reset_n) begin
        if (!core_reset_n) begin
            soft_clear_root <= 1'b0;
            soft_clear_q <= '0;
        end else begin
            soft_clear_root <= soft_clear;
            soft_clear_q <= {8{soft_clear_root}};
        end
    end
    localparam integer HISTORY_AW = $clog2(HISTORY_DEPTH);
    localparam integer FANOUT_GROUP_SIZE = 4;
    localparam integer FANOUT_GROUPS =
        (LANES + FANOUT_GROUP_SIZE - 1) / FANOUT_GROUP_SIZE;

    (* ramstyle = "logic" *)
    logic signed [DATA_WIDTH-1:0] coeff_re_b0_g0 [0:LANES-1];
    (* ramstyle = "logic" *)
    logic signed [DATA_WIDTH-1:0] coeff_re_b0_g1 [0:LANES-1];
    (* ramstyle = "logic" *)
    logic signed [DATA_WIDTH-1:0] coeff_re_b1_g0 [0:LANES-1];
    (* ramstyle = "logic" *)
    logic signed [DATA_WIDTH-1:0] coeff_re_b1_g1 [0:LANES-1];
    (* ramstyle = "logic" *)
    logic signed [DATA_WIDTH-1:0] coeff_im_b0_g0 [0:LANES-1];
    (* ramstyle = "logic" *)
    logic signed [DATA_WIDTH-1:0] coeff_im_b0_g1 [0:LANES-1];
    (* ramstyle = "logic" *)
    logic signed [DATA_WIDTH-1:0] coeff_im_b1_g0 [0:LANES-1];
    (* ramstyle = "logic" *)
    logic signed [DATA_WIDTH-1:0] coeff_im_b1_g1 [0:LANES-1];
    (* ramstyle = "logic" *)
    logic [HISTORY_AW-1:0] delay_b0_g0 [0:LANES-1];
    (* ramstyle = "logic" *)
    logic [HISTORY_AW-1:0] delay_b0_g1 [0:LANES-1];
    (* ramstyle = "logic" *)
    logic [HISTORY_AW-1:0] delay_b1_g0 [0:LANES-1];
    (* ramstyle = "logic" *)
    logic [HISTORY_AW-1:0] delay_b1_g1 [0:LANES-1];
    logic cfg_write_q;
    logic cfg_bank_q;
    logic cfg_path_half_q;
    logic [5:0] cfg_lane_index_q;
    logic [9:0] cfg_delay_q;
    logic signed [DATA_WIDTH-1:0] cfg_coeff_re_q;
    logic signed [DATA_WIDTH-1:0] cfg_coeff_im_q;
    (* preserve, dont_merge *) logic cfg_group_write [0:FANOUT_GROUPS-1];
    (* preserve, dont_merge *) logic cfg_group_bank [0:FANOUT_GROUPS-1];
    (* preserve, dont_merge *) logic cfg_group_path_half
        [0:FANOUT_GROUPS-1];
    (* preserve, dont_merge *)
    logic [5:0] cfg_group_lane_index [0:FANOUT_GROUPS-1];
    (* preserve, dont_merge *)
    logic [HISTORY_AW-1:0] cfg_group_delay [0:FANOUT_GROUPS-1];
    (* preserve, dont_merge *)
    logic signed [DATA_WIDTH-1:0] cfg_group_coeff_re [0:FANOUT_GROUPS-1];
    (* preserve, dont_merge *)
    logic signed [DATA_WIDTH-1:0] cfg_group_coeff_im [0:FANOUT_GROUPS-1];
    (* preserve, dont_merge *) logic cfg_lane_write [0:LANES-1];
    (* preserve, dont_merge *) logic cfg_lane_bank [0:LANES-1];
    (* preserve, dont_merge *) logic cfg_lane_group [0:LANES-1];
    (* preserve, dont_merge *)
    logic [HISTORY_AW-1:0] cfg_lane_delay [0:LANES-1];
    (* preserve, dont_merge *)
    logic signed [DATA_WIDTH-1:0] cfg_lane_coeff_re [0:LANES-1];
    (* preserve, dont_merge *)
    logic signed [DATA_WIDTH-1:0] cfg_lane_coeff_im [0:LANES-1];

    logic [HISTORY_AW-1:0] write_ptr;
    logic signed [DATA_WIDTH-1:0] history_q [0:LANES-1];
    logic history_write;
    (* preserve, dont_merge *) logic history_write_ingress_q;
    (* preserve, dont_merge *) logic [HISTORY_AW-1:0]
        history_write_address_ingress_q;
    (* preserve, dont_merge *) logic signed [DATA_WIDTH-1:0]
        history_write_data_ingress_q;
    /*
     * Explicit local copies keep one 21-bit source register from driving all
     * 40 physical M10K write ports.  The extra history-write pipeline is
     * harmless because delay-zero samples bypass RAM and every non-zero read
     * occurs after the preceding write has reached the M10K.
     */
    (* preserve, dont_merge *)
    logic history_write_q [0:FANOUT_GROUPS-1];
    (* preserve, dont_merge *)
    logic [HISTORY_AW-1:0] history_write_address_q
        [0:FANOUT_GROUPS-1];
    (* preserve, dont_merge *)
    logic signed [DATA_WIDTH-1:0] history_write_data_q
        [0:FANOUT_GROUPS-1];

    logic issue_second;
    logic commit_pending;

    /*
     * Path-table selection is isolated from address arithmetic and validity
     * comparison.  This extra stage lets the active-bank/group mux terminate
     * in local registers instead of crossing the delay comparator and the
     * replicated history address network in one 5 ns cycle.
     */
    logic [HISTORY_AW-1:0] select_delay [0:LANES-1];
    logic signed [DATA_WIDTH-1:0] select_coeff_re [0:LANES-1];
    logic signed [DATA_WIDTH-1:0] select_coeff_im [0:LANES-1];
    logic select_valid;
    logic select_group;
    logic [HISTORY_AW-1:0] select_write_ptr;
    (* preserve, dont_merge *)
    logic [HISTORY_AW:0] select_valid_history_count_group
        [0:FANOUT_GROUPS-1];
    (* preserve, dont_merge *)
    logic signed [DATA_WIDTH-1:0] select_current_sample_group
        [0:FANOUT_GROUPS-1];

    logic [HISTORY_AW-1:0] sched_addr [0:LANES-1];
    logic signed [DATA_WIDTH-1:0] sched_coeff_re [0:LANES-1];
    logic signed [DATA_WIDTH-1:0] sched_coeff_im [0:LANES-1];
    logic sched_bypass [0:LANES-1];
    logic sched_zero [0:LANES-1];
    logic sched_valid;
    logic sched_group;
    (* preserve, dont_merge *)
    logic signed [DATA_WIDTH-1:0] sched_current_sample_group
        [0:FANOUT_GROUPS-1];
    logic [HISTORY_AW:0] valid_history_count;

    /*
     * One extra local-address stage partitions the write-pointer/history-count
     * fanout into eight groups.  It also carries the selected coefficient and
     * sample data so every schedule operand remains cycle-aligned.
     */
    logic address_valid;
    logic address_group;
    (* preserve, dont_merge *)
    logic [HISTORY_AW-1:0] address_write_ptr_group
        [0:FANOUT_GROUPS-1];
    (* preserve, dont_merge *)
    logic [HISTORY_AW:0] address_valid_history_count_group
        [0:FANOUT_GROUPS-1];
    (* preserve, dont_merge *)
    logic signed [DATA_WIDTH-1:0] address_current_sample_group
        [0:FANOUT_GROUPS-1];
    logic [HISTORY_AW-1:0] address_delay [0:LANES-1];
    logic signed [DATA_WIDTH-1:0] address_coeff_re [0:LANES-1];
    logic signed [DATA_WIDTH-1:0] address_coeff_im [0:LANES-1];

    logic signed [DATA_WIDTH-1:0] read_bypass_sample [0:LANES-1];
    logic read_bypass [0:LANES-1];
    logic read_zero [0:LANES-1];
    logic signed [DATA_WIDTH-1:0] read_coeff_re [0:LANES-1];
    logic signed [DATA_WIDTH-1:0] read_coeff_im [0:LANES-1];
    logic read_valid;
    logic read_group;

    /* Keep this register bank physically close to the M10Ks.  The following
     * multiply operand bank may then pack into DSP input registers without a
     * direct M10K-to-DSP route at 200 MHz. */
    (* preserve, dont_merge *) logic signed [DATA_WIDTH-1:0]
        history_capture [0:LANES-1];
    logic signed [DATA_WIDTH-1:0] capture_bypass_sample [0:LANES-1];
    logic capture_bypass [0:LANES-1];
    logic capture_zero [0:LANES-1];
    logic signed [DATA_WIDTH-1:0] capture_coeff_re [0:LANES-1];
    logic signed [DATA_WIDTH-1:0] capture_coeff_im [0:LANES-1];
    logic capture_valid;
    logic capture_group;

    (* preserve, dont_merge *) logic signed [DATA_WIDTH-1:0]
        selected_sample [0:LANES-1];
    logic signed [DATA_WIDTH-1:0] selected_coeff_re [0:LANES-1];
    logic signed [DATA_WIDTH-1:0] selected_coeff_im [0:LANES-1];
    logic selected_valid;
    logic selected_group;

    (* preserve, dont_merge *) logic signed [DATA_WIDTH-1:0]
        multiply_sample_re [0:LANES-1];
    (* preserve, dont_merge *) logic signed [DATA_WIDTH-1:0]
        multiply_sample_im [0:LANES-1];
    logic signed [DATA_WIDTH-1:0] multiply_coeff_re [0:LANES-1];
    logic signed [DATA_WIDTH-1:0] multiply_coeff_im [0:LANES-1];
    /* Dedicated ALM-residual operand copies keep the low five-bit shift/add
     * trees physically independent from the 80 DSP input registers. */
    (* preserve, dont_merge *) logic signed [DATA_WIDTH-1:0]
        multiply_sample_re_residual [0:LANES-1];
    (* preserve, dont_merge *) logic signed [DATA_WIDTH-1:0]
        multiply_sample_im_residual [0:LANES-1];
    (* preserve, dont_merge *) logic signed [DATA_WIDTH-1:0]
        multiply_coeff_re_residual [0:LANES-1];
    (* preserve, dont_merge *) logic signed [DATA_WIDTH-1:0]
        multiply_coeff_im_residual [0:LANES-1];
    logic multiply_valid;
    logic multiply_group;

    (* multstyle = "dsp" *) logic signed [31:0] product_hi_re [0:LANES-1];
    (* multstyle = "dsp" *) logic signed [31:0] product_hi_im [0:LANES-1];
    logic signed [20:0] product_cross0_lower_re [0:LANES-1];
    logic signed [20:0] product_cross1_lower_re [0:LANES-1];
    logic signed [20:0] product_cross0_lower_im [0:LANES-1];
    logic signed [20:0] product_cross1_lower_im [0:LANES-1];
    logic signed [20:0] product_cross0_term4_re [0:LANES-1];
    logic signed [20:0] product_cross1_term4_re [0:LANES-1];
    logic signed [20:0] product_cross0_term4_im [0:LANES-1];
    logic signed [20:0] product_cross1_term4_im [0:LANES-1];
    logic [9:0] product_low_lower_re [0:LANES-1];
    logic [9:0] product_low_lower_im [0:LANES-1];
    logic [9:0] product_low_term4_re [0:LANES-1];
    logic [9:0] product_low_term4_im [0:LANES-1];
    logic product_partial_valid;
    logic product_partial_group;
    logic signed [31:0] product_hi_re_q [0:LANES-1];
    logic signed [31:0] product_hi_im_q [0:LANES-1];
    logic signed [20:0] product_cross0_re [0:LANES-1];
    logic signed [20:0] product_cross1_re [0:LANES-1];
    logic signed [20:0] product_cross0_im [0:LANES-1];
    logic signed [20:0] product_cross1_im [0:LANES-1];
    logic [9:0] product_low_re [0:LANES-1];
    logic [9:0] product_low_im [0:LANES-1];
    logic product_residual_valid;
    logic product_residual_group;
    logic signed [41:0] product_high_low_re [0:LANES-1];
    logic signed [41:0] product_high_low_im [0:LANES-1];
    logic signed [41:0] product_cross_re [0:LANES-1];
    logic signed [41:0] product_cross_im [0:LANES-1];
    logic product_combine_valid;
    logic product_combine_group;
    logic signed [41:0] product_re [0:LANES-1];
    logic signed [41:0] product_im [0:LANES-1];
    logic product_valid;
    logic product_group;

    logic signed [42:0] sum1_re [0:31];
    logic signed [42:0] sum1_im [0:31];
    logic signed [43:0] sum2_re [0:15];
    logic signed [43:0] sum2_im [0:15];
    logic signed [44:0] sum3_re [0:7];
    logic signed [44:0] sum3_im [0:7];
    logic signed [45:0] sum4_re [0:3];
    logic signed [45:0] sum4_im [0:3];
    logic signed [46:0] sum5_re [0:1];
    logic signed [46:0] sum5_im [0:1];
    logic signed [47:0] sum6_re;
    logic signed [47:0] sum6_im;
    logic [5:0] reduction_valid;
    logic [5:0] reduction_group;

    logic signed [48:0] first_group_re;
    logic signed [48:0] first_group_im;
    logic signed [48:0] final_sum_re;
    logic signed [48:0] final_sum_im;
    logic final_sum_valid;
    logic signed [48:0] rounded_sum_re;
    logic signed [48:0] rounded_sum_im;
    logic round_valid;
    logic signed [32:0] shifted_sum_re;
    logic signed [32:0] shifted_sum_im;
    logic shift_valid;
    logic signed [DATA_WIDTH-1:0] clamp_value_re;
    logic signed [DATA_WIDTH-1:0] clamp_value_im;
    logic clamp_high_re;
    logic clamp_high_im;
    logic clamp_low_re;
    logic clamp_low_im;
    logic clamp_valid;

    integer i;

    function automatic logic signed [20:0] multiply_s16_u4(
        input logic signed [15:0] value,
        input logic [3:0] residual
    );
        logic signed [20:0] extended;
        logic signed [20:0] pair01;
        logic signed [20:0] pair23;
        begin
            extended = {{5{value[15]}}, value};
            pair01 = (residual[0] ? extended : 21'sd0) +
                     (residual[1] ? (extended <<< 1) : 21'sd0);
            pair23 = (residual[2] ? (extended <<< 2) : 21'sd0) +
                     (residual[3] ? (extended <<< 3) : 21'sd0);
            multiply_s16_u4 = pair01 + pair23;
        end
    endfunction

    function automatic logic [9:0] multiply_u4(
        input logic [4:0] left,
        input logic [3:0] right
    );
        logic [9:0] extended;
        logic [9:0] pair01;
        logic [9:0] pair23;
        begin
            extended = {5'd0, left};
            pair01 = (right[0] ? extended : 10'd0) +
                     (right[1] ? (extended << 1) : 10'd0);
            pair23 = (right[2] ? (extended << 2) : 10'd0) +
                     (right[3] ? (extended << 3) : 10'd0);
            multiply_u4 = pair01 + pair23;
        end
    endfunction

    assign sample_ready = !issue_second;
    assign history_write = sample_valid && sample_ready;

    integer fanout_group;
    always_ff @(posedge clk or negedge core_reset_n) begin
        if (!core_reset_n) begin
            history_write_ingress_q <= 1'b0;
            for (fanout_group = 0; fanout_group < FANOUT_GROUPS;
                 fanout_group = fanout_group + 1) begin
                history_write_q[fanout_group] <= 1'b0;
            end
        end else if (soft_clear_q[0]) begin
            history_write_ingress_q <= 1'b0;
            for (fanout_group = 0; fanout_group < FANOUT_GROUPS;
                 fanout_group = fanout_group + 1)
                history_write_q[fanout_group] <= 1'b0;
        end else begin
            history_write_ingress_q <= history_write;
            for (fanout_group = 0; fanout_group < FANOUT_GROUPS;
                 fanout_group = fanout_group + 1) begin
                history_write_q[fanout_group] <=
                    history_write_ingress_q;
            end
        end
    end


    /* RAM address/data are ignored unless history_write_q is asserted.
     * Removing their asynchronous reset eliminates reset/enable muxes on the
     * replicated M10K write ports while the reset-qualified write enable
     * continues to guarantee that no uninitialised payload is committed. */
    always_ff @(posedge clk) begin
        history_write_address_ingress_q <= write_ptr;
        history_write_data_ingress_q <= sample_in;
        for (fanout_group = 0; fanout_group < FANOUT_GROUPS;
             fanout_group = fanout_group + 1) begin
            history_write_address_q[fanout_group] <=
                history_write_address_ingress_q;
            history_write_data_q[fanout_group] <=
                history_write_data_ingress_q;
        end
    end

    /*
     * Keep each read port in a physically independent M10K memory. A packed
     * two-dimensional array is expanded into ALUTs by Quartus for this access
     * pattern; explicit single-read RAM instances make the intended 40-port
     * replicated history deterministic.
     */
    genvar history_lane;
    generate
        for (history_lane = 0; history_lane < LANES;
             history_lane = history_lane + 1) begin : history_banks
            channel_history_ram #(
                .DEPTH(HISTORY_DEPTH),
                .ADDRESS_WIDTH(HISTORY_AW),
                .DATA_WIDTH(DATA_WIDTH)
            ) history_ram (
                .clk(clk),
                .write_enable(
                    history_write_q[
                        history_lane / FANOUT_GROUP_SIZE]),
                .write_address(
                    history_write_address_q[
                        history_lane / FANOUT_GROUP_SIZE]),
                .write_data(
                    history_write_data_q[
                        history_lane / FANOUT_GROUP_SIZE]),
                .read_address(sched_addr[history_lane]),
                .read_data(history_q[history_lane])
            );
        end
    endgenerate

    /*
     * Register the snapshot-loader interface before the distributed
     * coefficient/delay banks.  This terminates the accelerator-to-convolver
     * route once, rather than at 240 separate memory inputs.
     */
    /*
     * Only validity bits require reset.  Every configuration payload is
     * observed exclusively when the matching write-valid bit is asserted,
     * so resetting the 40 replicated payload pipelines only inserts a large
     * asynchronous-reset/data-enable mux into the 200 MHz path.
     */
    always_ff @(posedge clk or negedge core_reset_n) begin
        if (!core_reset_n) begin
            cfg_write_q <= 1'b0;
            for (i = 0; i < FANOUT_GROUPS; i = i + 1) begin
                cfg_group_write[i] <= 1'b0;
            end
            for (i = 0; i < LANES; i = i + 1) begin
                cfg_lane_write[i] <= 1'b0;
            end
        end else begin
            cfg_write_q <= cfg_write;
            for (i = 0; i < FANOUT_GROUPS; i = i + 1) begin
                cfg_group_write[i] <= cfg_write_q &&
                    (cfg_lane_index_q >= i * FANOUT_GROUP_SIZE) &&
                    (cfg_lane_index_q <
                     (i + 1) * FANOUT_GROUP_SIZE);
            end
            /*
             * One physical configuration pipeline per compute lane.  Each
             * copy drives only four local entries (two banks x two groups);
             * there is no central 160-entry write-data/address mux.
             */
            for (i = 0; i < LANES; i = i + 1) begin
                cfg_lane_write[i] <=
                    cfg_group_write[i / FANOUT_GROUP_SIZE] &&
                    (cfg_group_lane_index[
                        i / FANOUT_GROUP_SIZE] == i);
            end
        end
    end

    always_ff @(posedge clk) begin
        /* Always sampling removes the input enable mux; cfg_write_q supplies
         * the transaction qualification one pipeline stage later. */
        cfg_bank_q <= cfg_bank;
        cfg_path_half_q <= (cfg_path >= LANES);
        cfg_lane_index_q <=
            cfg_path >= LANES ? cfg_path - LANES : cfg_path;
        cfg_delay_q <= cfg_delay;
        cfg_coeff_re_q <= cfg_coeff_re;
        cfg_coeff_im_q <= cfg_coeff_im;

        for (i = 0; i < FANOUT_GROUPS; i = i + 1) begin
            cfg_group_bank[i] <= cfg_bank_q;
            cfg_group_path_half[i] <= cfg_path_half_q;
            cfg_group_lane_index[i] <= cfg_lane_index_q;
            cfg_group_delay[i] <= cfg_delay_q;
            cfg_group_coeff_re[i] <= cfg_coeff_re_q;
            cfg_group_coeff_im[i] <= cfg_coeff_im_q;
        end

        for (i = 0; i < LANES; i = i + 1) begin
            cfg_lane_bank[i] <=
                cfg_group_bank[i / FANOUT_GROUP_SIZE];
            cfg_lane_group[i] <=
                cfg_group_path_half[i / FANOUT_GROUP_SIZE];
            cfg_lane_delay[i] <=
                cfg_group_delay[i / FANOUT_GROUP_SIZE];
            cfg_lane_coeff_re[i] <=
                cfg_group_coeff_re[i / FANOUT_GROUP_SIZE];
            cfg_lane_coeff_im[i] <=
                cfg_group_coeff_im[i / FANOUT_GROUP_SIZE];
        end
    end

    genvar coeff_lane;
    generate
        for (coeff_lane = 0; coeff_lane < LANES;
             coeff_lane = coeff_lane + 1) begin : coefficient_lanes
            always_ff @(posedge clk) begin
                if (cfg_lane_write[coeff_lane]) begin
                    case ({cfg_lane_bank[coeff_lane],
                           cfg_lane_group[coeff_lane]})
                        2'b00: begin
                            coeff_re_b0_g0[coeff_lane] <=
                                cfg_lane_coeff_re[coeff_lane];
                            coeff_im_b0_g0[coeff_lane] <=
                                cfg_lane_coeff_im[coeff_lane];
                            delay_b0_g0[coeff_lane] <=
                                cfg_lane_delay[coeff_lane];
                        end
                        2'b01: begin
                            coeff_re_b0_g1[coeff_lane] <=
                                cfg_lane_coeff_re[coeff_lane];
                            coeff_im_b0_g1[coeff_lane] <=
                                cfg_lane_coeff_im[coeff_lane];
                            delay_b0_g1[coeff_lane] <=
                                cfg_lane_delay[coeff_lane];
                        end
                        2'b10: begin
                            coeff_re_b1_g0[coeff_lane] <=
                                cfg_lane_coeff_re[coeff_lane];
                            coeff_im_b1_g0[coeff_lane] <=
                                cfg_lane_coeff_im[coeff_lane];
                            delay_b1_g0[coeff_lane] <=
                                cfg_lane_delay[coeff_lane];
                        end
                        default: begin
                            coeff_re_b1_g1[coeff_lane] <=
                                cfg_lane_coeff_re[coeff_lane];
                            coeff_im_b1_g1[coeff_lane] <=
                                cfg_lane_coeff_im[coeff_lane];
                            delay_b1_g1[coeff_lane] <=
                                cfg_lane_delay[coeff_lane];
                        end
                    endcase
                end
            end
        end
    endgenerate

    /* Payload is refreshed every clock and is observable only with
     * select_valid. Keep it outside the reset tree so reset cannot become a
     * 40-bank RAM/DSP data mux. */
    always_ff @(posedge clk) begin
        select_write_ptr <= write_ptr;
        for (i = 0; i < FANOUT_GROUPS; i = i + 1) begin
            select_valid_history_count_group[i] <= valid_history_count;
            select_current_sample_group[i] <= sample_in;
        end
    end

    /* Issue one path group per cycle and register the selected path table. */
    always_ff @(posedge clk or negedge core_reset_n) begin
        if (!core_reset_n) begin
            write_ptr <= 0;
            issue_second <= 1'b0;
            select_valid <= 1'b0;
            select_group <= 1'b0;
            valid_history_count <= 0;
            active_bank <= 1'b0;
            commit_pending <= 1'b0;
            sample_count <= 0;
            stall_count <= 0;
        end else if (soft_clear_q[1]) begin
            write_ptr <= 0;
            issue_second <= 1'b0;
            select_valid <= 1'b0;
            select_group <= 1'b0;
            valid_history_count <= 0;
            commit_pending <= 1'b0;
            sample_count <= 0;
            stall_count <= 0;
        end else begin
            /* Exactly one second-group cycle follows every accepted sample.
             * Expressing the state transition directly avoids the priority
             * feedback mux inferred by two procedural assignments below. */
            issue_second <= sample_valid && !issue_second;
            /*
             * Selection data is refreshed every clock; select_valid alone
             * qualifies it.  No sample-valid enable is placed on the 40-lane
             * path-table registers.
             */
            select_valid <= issue_second || sample_valid;
            select_group <= issue_second;
            for (i = 0; i < LANES; i = i + 1) begin
                case ({active_bank, issue_second})
                    2'b00: begin
                        select_delay[i] <= delay_b0_g0[i];
                        select_coeff_re[i] <= coeff_re_b0_g0[i];
                        select_coeff_im[i] <= coeff_im_b0_g0[i];
                    end
                    2'b01: begin
                        select_delay[i] <= delay_b0_g1[i];
                        select_coeff_re[i] <= coeff_re_b0_g1[i];
                        select_coeff_im[i] <= coeff_im_b0_g1[i];
                    end
                    2'b10: begin
                        select_delay[i] <= delay_b1_g0[i];
                        select_coeff_re[i] <= coeff_re_b1_g0[i];
                        select_coeff_im[i] <= coeff_im_b1_g0[i];
                    end
                    default: begin
                        select_delay[i] <= delay_b1_g1[i];
                        select_coeff_re[i] <= coeff_re_b1_g1[i];
                        select_coeff_im[i] <= coeff_im_b1_g1[i];
                    end
                endcase
            end

            if (cfg_commit)
                commit_pending <= 1'b1;

            if (!issue_second && sample_valid) begin
                sample_count <= sample_count + 1'b1;
            end else if (issue_second) begin
                write_ptr <= write_ptr + 1'b1;
                if (valid_history_count < HISTORY_DEPTH - 1)
                    valid_history_count <= valid_history_count + 1'b1;
                /*
                 * Commit after the second path group has captured the old
                 * bank. The next sample can start on the following cycle
                 * with the new bank, so a snapshot change has no bubble.
                 */
                if (commit_pending || cfg_commit) begin
                    active_bank <= ~active_bank;
                    commit_pending <= 1'b0;
                end
            end else if (commit_pending) begin
                active_bank <= ~active_bank;
                commit_pending <= 1'b0;
            end

            if (sample_valid && !sample_ready)
                stall_count <= stall_count + 1'b1;
        end
    end

    /* Register and physically partition every schedule operand. */
    always_ff @(posedge clk or negedge core_reset_n) begin
        if (!core_reset_n) begin
            address_valid <= 1'b0;
            address_group <= 1'b0;
            for (i = 0; i < FANOUT_GROUPS; i = i + 1) begin
                address_write_ptr_group[i] <= 0;
                address_valid_history_count_group[i] <= 0;
                address_current_sample_group[i] <= 0;
            end
        end else if (soft_clear_q[2]) begin
            address_valid <= 1'b0;
            address_group <= 1'b0;
        end else begin
            address_valid <= select_valid;
            address_group <= select_group;
            for (i = 0; i < FANOUT_GROUPS; i = i + 1) begin
                address_write_ptr_group[i] <= select_write_ptr;
                address_valid_history_count_group[i] <=
                    select_valid_history_count_group[i];
                address_current_sample_group[i] <=
                    select_current_sample_group[i];
            end
        end
    end

    /*
     * These payload registers are qualified exclusively by address_valid, so
     * their reset values are unobservable.  Keeping 1,680 payload bits on the
     * reset controller's synchronous-clear tree created one 1,781-fanout
     * route and all four standard-corner setup failures.  Leave only the
     * control-valid pipeline reset and use ordinary data flops here.
     */
    always_ff @(posedge clk) begin
        for (i = 0; i < LANES; i = i + 1) begin
            address_delay[i] <= select_delay[i];
            address_coeff_re[i] <= select_coeff_re[i];
            address_coeff_im[i] <= select_coeff_im[i];
        end
    end

    /* Address/validity payload is qualified by sched_valid. It deliberately
     * has no reset or clear mux, preventing local_reset_sync from feeding the
     * read-enable logic of all 40 replicated M10Ks. */
    always_ff @(posedge clk) begin
        for (i = 0; i < FANOUT_GROUPS; i = i + 1)
            sched_current_sample_group[i] <=
                address_current_sample_group[i];
        for (i = 0; i < LANES; i = i + 1) begin
            sched_addr[i] <=
                address_write_ptr_group[i / FANOUT_GROUP_SIZE] -
                address_delay[i];
            sched_coeff_re[i] <= address_coeff_re[i];
            sched_coeff_im[i] <= address_coeff_im[i];
            sched_bypass[i] <= (address_delay[i] == 0);
            sched_zero[i] <=
                (address_delay[i] >
                 address_valid_history_count_group[
                     i / FANOUT_GROUP_SIZE]);
        end
    end

    /* Address/validity control keeps the only reset in this stage. */
    always_ff @(posedge clk or negedge core_reset_n) begin
        if (!core_reset_n) begin
            sched_valid <= 1'b0;
            sched_group <= 1'b0;
        end else if (soft_clear_q[3]) begin
            sched_valid <= 1'b0;
            sched_group <= 1'b0;
        end else begin
            sched_valid <= address_valid;
            sched_group <= address_group;
        end
    end

    /* Synchronous replicated-history reads and coefficient pipeline. */
    always_ff @(posedge clk) begin
        if (soft_clear_q[4]) begin
            read_valid <= 1'b0;
            read_group <= 1'b0;
        end else begin
            read_valid <= sched_valid;
            read_group <= sched_group;
        end
    end

    always_ff @(posedge clk) begin
        for (i = 0; i < LANES; i = i + 1) begin
            read_bypass_sample[i] <=
                sched_current_sample_group[i / FANOUT_GROUP_SIZE];
            read_bypass[i] <= sched_bypass[i];
            read_zero[i] <= sched_zero[i];
            read_coeff_re[i] <= sched_coeff_re[i];
            read_coeff_im[i] <= sched_coeff_im[i];
        end
    end

    always_ff @(posedge clk) begin
        if (soft_clear_q[4]) begin
            capture_valid <= 1'b0;
            capture_group <= 1'b0;
        end else begin
            capture_valid <= read_valid;
            capture_group <= read_group;
        end
    end


    always_ff @(posedge clk) begin
        for (i = 0; i < LANES; i = i + 1) begin
            history_capture[i] <= history_q[i];
            capture_bypass_sample[i] <= read_bypass_sample[i];
            capture_bypass[i] <= read_bypass[i];
            capture_zero[i] <= read_zero[i];
            capture_coeff_re[i] <= read_coeff_re[i];
            capture_coeff_im[i] <= read_coeff_im[i];
        end
    end

    /* Resolve zero/bypass/history selection in its own local stage. */
    always_ff @(posedge clk) begin
        if (soft_clear_q[5]) begin
            selected_valid <= 1'b0;
            selected_group <= 1'b0;
        end else begin
            selected_valid <= capture_valid;
            selected_group <= capture_group;
        end
    end

    always_ff @(posedge clk) begin
        for (i = 0; i < LANES; i = i + 1) begin
            if (capture_zero[i])
                selected_sample[i] <= 0;
            else if (capture_bypass[i])
                selected_sample[i] <= capture_bypass_sample[i];
            else
                selected_sample[i] <= history_capture[i];
            selected_coeff_re[i] <= capture_coeff_re[i];
            selected_coeff_im[i] <= capture_coeff_im[i];
        end
    end

    /* Duplicate only local selected-sample registers into the real and
     * imaginary DSP input banks. The DSP-facing path is now a direct
     * register copy with no M10K/bypass mux. */
    always_ff @(posedge clk) begin
        if (soft_clear_q[5]) begin
            multiply_valid <= 1'b0;
            multiply_group <= 1'b0;
        end else begin
            multiply_valid <= selected_valid;
            multiply_group <= selected_group;
        end
    end


    always_ff @(posedge clk) begin
        for (i = 0; i < LANES; i = i + 1) begin
            multiply_sample_re[i] <= selected_sample[i];
            multiply_sample_im[i] <= selected_sample[i];
            multiply_coeff_re[i] <= selected_coeff_re[i];
            multiply_coeff_im[i] <= selected_coeff_im[i];
            multiply_sample_re_residual[i] <= selected_sample[i];
            multiply_sample_im_residual[i] <= selected_sample[i];
            multiply_coeff_re_residual[i] <= selected_coeff_re[i];
            multiply_coeff_im_residual[i] <= selected_coeff_im[i];
        end
    end

    /*
     * Exactly 80 signed 16x16 DSP multipliers are inferred at LANES=40.
     * The five-bit low parts and both cross terms are shift/add ALM logic.
     * Bits 0-3 are reduced as a balanced tree here; bit 4 is carried in a
     * separate register and added in the following stage. This bounds the
     * residual multiplier to two adder levels at 200 MHz.
     */
    always_ff @(posedge clk) begin
        if (soft_clear_q[5]) begin
            product_partial_valid <= 1'b0;
            product_partial_group <= 1'b0;
        end else begin
            product_partial_valid <= multiply_valid;
            product_partial_group <= multiply_group;
        end
    end

    always_ff @(posedge clk) begin
        for (i = 0; i < LANES; i = i + 1) begin
                product_hi_re[i] <=
                    $signed(multiply_sample_re[i][20:5]) *
                    $signed(multiply_coeff_re[i][20:5]);
                product_hi_im[i] <=
                    $signed(multiply_sample_im[i][20:5]) *
                    $signed(multiply_coeff_im[i][20:5]);
                product_cross0_lower_re[i] <= multiply_s16_u4(
                    $signed(multiply_sample_re_residual[i][20:5]),
                    multiply_coeff_re_residual[i][3:0]);
                product_cross1_lower_re[i] <= multiply_s16_u4(
                    $signed(multiply_coeff_re_residual[i][20:5]),
                    multiply_sample_re_residual[i][3:0]);
                product_cross0_lower_im[i] <= multiply_s16_u4(
                    $signed(multiply_sample_im_residual[i][20:5]),
                    multiply_coeff_im_residual[i][3:0]);
                product_cross1_lower_im[i] <= multiply_s16_u4(
                    $signed(multiply_coeff_im_residual[i][20:5]),
                    multiply_sample_im_residual[i][3:0]);
                product_cross0_term4_re[i] <=
                    multiply_coeff_re_residual[i][4] ?
                    ($signed({{5{multiply_sample_re_residual[i][20]}},
                              multiply_sample_re_residual[i][20:5]}) <<< 4) : 21'sd0;
                product_cross1_term4_re[i] <=
                    multiply_sample_re_residual[i][4] ?
                    ($signed({{5{multiply_coeff_re_residual[i][20]}},
                              multiply_coeff_re_residual[i][20:5]}) <<< 4) : 21'sd0;
                product_cross0_term4_im[i] <=
                    multiply_coeff_im_residual[i][4] ?
                    ($signed({{5{multiply_sample_im_residual[i][20]}},
                              multiply_sample_im_residual[i][20:5]}) <<< 4) : 21'sd0;
                product_cross1_term4_im[i] <=
                    multiply_sample_im_residual[i][4] ?
                    ($signed({{5{multiply_coeff_im_residual[i][20]}},
                              multiply_coeff_im_residual[i][20:5]}) <<< 4) : 21'sd0;
                product_low_lower_re[i] <= multiply_u4(
                    multiply_sample_re_residual[i][4:0],
                    multiply_coeff_re_residual[i][3:0]);
                product_low_lower_im[i] <= multiply_u4(
                    multiply_sample_im_residual[i][4:0],
                    multiply_coeff_im_residual[i][3:0]);
                product_low_term4_re[i] <=
                    multiply_coeff_re_residual[i][4] ?
                    ({5'd0, multiply_sample_re_residual[i][4:0]} << 4) : 10'd0;
                product_low_term4_im[i] <=
                    multiply_coeff_im_residual[i][4] ?
                    ({5'd0, multiply_sample_im_residual[i][4:0]} << 4) : 10'd0;
        end
    end

    always_ff @(posedge clk) begin
        if (soft_clear_q[5]) begin
            product_residual_valid <= 1'b0;
            product_residual_group <= 1'b0;
        end else begin
            product_residual_valid <= product_partial_valid;
            product_residual_group <= product_partial_group;
        end
    end

    /* Residual payload is qualified by product_residual_valid.  It has no
     * soft-clear enable, so DSP high-word outputs terminate in plain local
     * registers rather than an extra data/hold mux. */
    always_ff @(posedge clk) begin
        for (i = 0; i < LANES; i = i + 1) begin
            product_hi_re_q[i] <= product_hi_re[i];
            product_hi_im_q[i] <= product_hi_im[i];
            product_cross0_re[i] <= product_cross0_lower_re[i] +
                                    product_cross0_term4_re[i];
            product_cross1_re[i] <= product_cross1_lower_re[i] +
                                    product_cross1_term4_re[i];
            product_cross0_im[i] <= product_cross0_lower_im[i] +
                                    product_cross0_term4_im[i];
            product_cross1_im[i] <= product_cross1_lower_im[i] +
                                    product_cross1_term4_im[i];
            product_low_re[i] <= product_low_lower_re[i] +
                                 product_low_term4_re[i];
            product_low_im[i] <= product_low_lower_im[i] +
                                 product_low_term4_im[i];
        end
    end

    /* Reconstruct the exact 42-bit product in two registered add stages.
     * This keeps both 42-bit adders at two inputs and isolates the ALM
     * residual tree from the following reduction network. */
    always_ff @(posedge clk) begin
        if (soft_clear_q[5]) begin
            product_combine_valid <= 1'b0;
            product_combine_group <= 1'b0;
        end else begin
            product_combine_valid <= product_residual_valid;
            product_combine_group <= product_residual_group;
        end
    end

    always_ff @(posedge clk) begin
        for (i = 0; i < LANES; i = i + 1) begin
                product_high_low_re[i] <=
                    ({{10{product_hi_re_q[i][31]}}, product_hi_re_q[i]} <<< 10) +
                    $signed({32'd0, product_low_re[i]});
                product_high_low_im[i] <=
                    ({{10{product_hi_im_q[i][31]}}, product_hi_im_q[i]} <<< 10) +
                    $signed({32'd0, product_low_im[i]});
                product_cross_re[i] <=
                    ({{21{product_cross0_re[i][20]}},
                      product_cross0_re[i]} <<< 5) +
                    ({{21{product_cross1_re[i][20]}},
                      product_cross1_re[i]} <<< 5);
                product_cross_im[i] <=
                    ({{21{product_cross0_im[i][20]}},
                      product_cross0_im[i]} <<< 5) +
                    ({{21{product_cross1_im[i][20]}},
                      product_cross1_im[i]} <<< 5);
        end
    end

    always_ff @(posedge clk) begin
        if (soft_clear_q[6]) begin
            product_valid <= 1'b0;
            product_group <= 1'b0;
        end else begin
            product_valid <= product_combine_valid;
            product_group <= product_combine_group;
        end
    end


    always_ff @(posedge clk) begin
        for (i = 0; i < LANES; i = i + 1) begin
            product_re[i] <= product_high_low_re[i] + product_cross_re[i];
            product_im[i] <= product_high_low_im[i] + product_cross_im[i];
        end
    end

    /* Fully registered 64-to-1 adder tree: no wide combinational fan-in. */
    always_ff @(posedge clk) begin
        if (soft_clear_q[6]) begin
            reduction_valid <= '0;
            reduction_group <= '0;
        end else begin
            reduction_valid[0] <= product_valid;
            reduction_group[0] <= product_group;
            reduction_valid[1] <= reduction_valid[0];
            reduction_group[1] <= reduction_group[0];
            reduction_valid[2] <= reduction_valid[1];
            reduction_group[2] <= reduction_group[1];
            reduction_valid[3] <= reduction_valid[2];
            reduction_group[3] <= reduction_group[2];
            reduction_valid[4] <= reduction_valid[3];
            reduction_group[4] <= reduction_group[3];
            reduction_valid[5] <= reduction_valid[4];
            reduction_group[5] <= reduction_group[4];
        end
    end

    always_ff @(posedge clk) begin
        for (i = 0; i < 32; i = i + 1) begin
            if ((2*i + 1) < LANES) begin
                sum1_re[i] <= product_re[2*i] + product_re[2*i+1];
                sum1_im[i] <= product_im[2*i] + product_im[2*i+1];
            end else begin
                sum1_re[i] <= 0;
                sum1_im[i] <= 0;
            end
        end

        for (i = 0; i < 16; i = i + 1) begin
            sum2_re[i] <= sum1_re[2*i] + sum1_re[2*i+1];
            sum2_im[i] <= sum1_im[2*i] + sum1_im[2*i+1];
        end

        for (i = 0; i < 8; i = i + 1) begin
            sum3_re[i] <= sum2_re[2*i] + sum2_re[2*i+1];
            sum3_im[i] <= sum2_im[2*i] + sum2_im[2*i+1];
        end
        for (i = 0; i < 4; i = i + 1) begin
            sum4_re[i] <= sum3_re[2*i] + sum3_re[2*i+1];
            sum4_im[i] <= sum3_im[2*i] + sum3_im[2*i+1];
        end

        for (i = 0; i < 2; i = i + 1) begin
            sum5_re[i] <= sum4_re[2*i] + sum4_re[2*i+1];
            sum5_im[i] <= sum4_im[2*i] + sum4_im[2*i+1];
        end

        sum6_re <= sum5_re[0] + sum5_re[1];
        sum6_im <= sum5_im[0] + sum5_im[1];
    end

    always_ff @(posedge clk or negedge core_reset_n) begin
        if (!core_reset_n) begin
            final_sum_valid <= 1'b0;
            round_valid <= 1'b0;
            shift_valid <= 1'b0;
            clamp_valid <= 1'b0;
            out_valid <= 1'b0;
        end else if (soft_clear_q[7]) begin
            final_sum_valid <= 1'b0;
            round_valid <= 1'b0;
            shift_valid <= 1'b0;
            clamp_valid <= 1'b0;
            out_valid <= 1'b0;
        end else begin
            final_sum_valid <= reduction_valid[5] && reduction_group[5];
            round_valid <= final_sum_valid;
            shift_valid <= round_valid;
            clamp_valid <= shift_valid;
            out_valid <= clamp_valid;
        end
    end

    always_ff @(posedge clk) begin
        if (final_sum_valid) begin
            rounded_sum_re <= final_sum_re +
                (final_sum_re >= 0 ? 49'sd524288 : 49'sd524287);
            rounded_sum_im <= final_sum_im +
                (final_sum_im >= 0 ? 49'sd524288 : 49'sd524287);
        end
        if (round_valid) begin
            shifted_sum_re <= rounded_sum_re >>> FRACTION_BITS;
            shifted_sum_im <= rounded_sum_im >>> FRACTION_BITS;
        end
        if (shift_valid) begin
            clamp_high_re <= shifted_sum_re > 1048575;
            clamp_high_im <= shifted_sum_im > 1048575;
            clamp_low_re <= shifted_sum_re < -1048576;
            clamp_low_im <= shifted_sum_im < -1048576;
        end
        if (reduction_valid[5]) begin
            if (!reduction_group[5]) begin
                first_group_re <= {sum6_re[47], sum6_re};
                first_group_im <= {sum6_im[47], sum6_im};
            end else begin
                final_sum_re <= first_group_re + {sum6_re[47], sum6_re};
                final_sum_im <= first_group_im + {sum6_im[47], sum6_im};
            end
        end
    end

    /* Output payload is meaningful only when its valid pipeline is high.
     * Keeping it resetless and enable-free removes reset/enable muxes from
     * the final 200 MHz clamp route. */
    always_ff @(posedge clk) begin
        clamp_value_re <= shifted_sum_re[DATA_WIDTH-1:0];
        clamp_value_im <= shifted_sum_im[DATA_WIDTH-1:0];
        if (clamp_high_re)
            out_re <= 21'sh0fffff;
        else if (clamp_low_re)
            out_re <= 21'sh100000;
        else
            out_re <= clamp_value_re;
        if (clamp_high_im)
            out_im <= 21'sh0fffff;
        else if (clamp_low_im)
            out_im <= 21'sh100000;
        else
            out_im <= clamp_value_im;
    end
endmodule

module channel_history_ram #(
    parameter integer DEPTH = 1024,
    parameter integer ADDRESS_WIDTH = 10,
    parameter integer DATA_WIDTH = 21
) (
    input  logic                            clk,
    input  logic                            write_enable,
    input  logic [ADDRESS_WIDTH-1:0]        write_address,
    input  logic signed [DATA_WIDTH-1:0]    write_data,
    input  logic [ADDRESS_WIDTH-1:0]        read_address,
    output logic signed [DATA_WIDTH-1:0]    read_data
);
    (* ramstyle = "M10K, no_rw_check" *)
    logic signed [DATA_WIDTH-1:0] memory [0:DEPTH-1];

    always_ff @(posedge clk) begin
        if (write_enable)
            memory[write_address] <= write_data;
        read_data <= memory[read_address];
    end
endmodule
