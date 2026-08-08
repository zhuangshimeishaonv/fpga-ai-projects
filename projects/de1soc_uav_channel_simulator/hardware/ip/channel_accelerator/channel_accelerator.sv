`timescale 1ns/1ps

module channel_accelerator #(
    parameter integer LANES = 40,
    parameter integer PATHS = 80
) (
    input  logic         clk,
    input  logic         reset_n,

    input  logic [5:0]   avs_address,
    input  logic         avs_read,
    input  logic         avs_write,
    input  logic [31:0]  avs_writedata,
    input  logic [3:0]   avs_byteenable,
    output logic [31:0]  avs_readdata,
    output logic         avs_waitrequest,

    output logic [31:0]  dma_address,
    output logic         dma_read,
    output logic         dma_write,
    output logic [127:0] dma_writedata,
    output logic [15:0]  dma_byteenable,
    output logic [7:0]   dma_burstcount,
    input  logic         dma_waitrequest,
    input  logic [127:0] dma_readdata,
    input  logic         dma_readdatavalid,

    input  logic [15:0]  adc_data,
    input  logic         adc_valid,
    output logic         adc_ready
);
    localparam logic [31:0] CORE_ID = 32'h5541_5631; // "UAV1"

    logic enabled;
    logic analog_mode;
    logic [6:0] cfg_path_reg;
    logic cfg_bank_reg;
    logic [5:0] cfg_snapshot_reg;
    logic [9:0] cfg_delay_reg;
    logic signed [20:0] cfg_coeff_re_reg;
    logic signed [20:0] cfg_coeff_im_reg;
    logic cfg_write;
    logic cfg_commit;
    logic active_bank;
    logic core_cfg_bank;
    logic [6:0] core_cfg_path;
    logic [9:0] core_cfg_delay;
    logic signed [20:0] core_cfg_coeff_re;
    logic signed [20:0] core_cfg_coeff_im;

    localparam integer SNAPSHOTS = 41;
    localparam integer SNAPSHOT_STORE_DEPTH = 4096;
    logic avs_write_q;
    logic [5:0] avs_write_address_q;
    logic [31:0] avs_writedata_q;
    logic [3:0] avs_byteenable_q;
    logic [27:0] avs_read_select_q;
    logic [31:0] avs_readdata_comb;
    (* preserve, dont_merge *) logic [31:0] avs_readdata_q;
    (* preserve, dont_merge *) logic [31:0] avs_readdata_q2;
    (* ramstyle = "M10K, no_rw_check" *)
    logic [51:0] snapshot_store [0:SNAPSHOT_STORE_DEPTH-1];
    logic snapshot_store_write;
    logic [11:0] snapshot_store_write_address;
    logic [51:0] snapshot_store_write_data;
    logic [11:0] snapshot_store_read_address;
    logic [51:0] snapshot_store_read_data;
    logic [11:0] snapshot_debug_read_address;
    logic [51:0] snapshot_debug_read_data;

    typedef enum logic [1:0] {
        SEQ_IDLE,
        SEQ_READ,
        SEQ_WRITE,
        SEQ_DRAIN
    } snapshot_seq_state_t;
    snapshot_seq_state_t snapshot_seq_state;
    logic [1:0] snapshot_seq_kind;
    logic [5:0] snapshot_seq_snapshot;
    logic snapshot_seq_bank;
    logic [6:0] snapshot_seq_path;
    logic snapshot_prime_request;
    logic snapshot_prefetch_pending;
    logic [5:0] snapshot_prefetch_snapshot;
    logic snapshot_prefetch_bank;
    logic snapshot_coeff_ready;
    logic snapshot_prefetch_error;
    logic snapshot_auto_commit;
    logic snapshot_boundary_advance;
    logic [1:0] snapshot_drain_count;
    logic [5:0] snapshot_prefetch_cursor;
    logic [31:0] snapshot_length;
    logic snapshot_length_write_q;
    logic snapshot_length_zero_q;
    logic [31:0] snapshot_length_data_q;
    logic [31:0] snapshot_samples_remaining;
    logic [5:0] snapshot_count;
    logic snapshot_count_write_q;
    logic snapshot_count_invalid_q;
    logic [5:0] snapshot_count_data_q;
    logic [5:0] active_snapshot;

    logic input_pending;
    logic signed [20:0] input_data_reg;
    (* preserve, dont_merge *) logic source_analog_mode;
    (* preserve, dont_merge *) logic source_select_analog_q;
    logic source_stage_valid;
    logic signed [20:0] source_stage_data;
    logic source_stage_has_more_dma;
    logic core_input_valid;
    logic signed [20:0] core_input_data;
    logic core_input_has_more_dma;
    (* preserve, dont_merge *) logic signed [20:0] input_sample;
    logic core_sample_valid;
    logic core_sample_ready;
    logic core_sample_accept;
    logic core_out_valid;
    logic signed [20:0] core_out_re;
    logic signed [20:0] core_out_im;
    logic [31:0] core_sample_count;
    logic [31:0] core_stall_count;
    logic [31:0] core_stall_count_read_q;

    logic output_pending;
    logic signed [20:0] output_re;
    logic signed [20:0] output_im;
    logic [31:0] output_count;
    logic [31:0] output_overrun_count;
    logic [31:0] adc_drop_count;
    logic nondma_output_valid_q;
    logic nondma_output_overrun_q;
    logic signed [20:0] nondma_output_re_q;
    logic signed [20:0] nondma_output_im_q;

    logic [31:0] dma_input_base;
    logic [31:0] dma_output_base;
    logic [31:0] dma_length;
    logic [31:0] dma_last_sample_index;
    logic dma_active;
    logic dma_done;
    logic dma_error;
    logic [31:0] dma_read_beat;
    logic [31:0] dma_receive_beat;
    logic [31:0] dma_write_beat;
    logic [31:0] dma_input_samples;
    logic [31:0] dma_output_samples;
    /* This FIFO is only 16x128.  Implementing it in ALMs removes the M10K
     * address-stall control path from the 200 MHz scheduler. */
    (* ramstyle = "logic" *)
    logic [127:0] input_fifo [0:15];
    logic [3:0] input_fifo_wr;
    logic [3:0] input_fifo_rd;
    logic [4:0] input_fifo_count;
    logic input_fifo_write_pending_q;
    logic [3:0] input_fifo_write_address_q;
    logic [127:0] input_fifo_write_data_q;
    logic dma_unpack_valid;
    (* preserve, dont_merge *) logic dma_unpack_take_valid;
    logic [127:0] dma_unpack_shift;
    logic [106:0] dma_unpack_shifted_q;
    logic [2:0] dma_unpack_slot;
    logic dma_unpack_next_valid;
    logic [127:0] dma_unpack_next_data;
    logic dma_input_beat_load_request;
    logic dma_input_beat_load;
    logic dma_input_read_pending;
    logic [3:0] dma_input_read_address;
    logic dma_source_advance_q;
    (* preserve, dont_merge *) logic dma_unpack_advance_q;
    logic dma_source_last_q;
    logic dma_has_more_after_take_q;
    logic dma_output_last_q;
    /*
     * F2SDRAM can assert waitrequest for long refresh/arbitration bursts.
     * A 16-beat FIFO overflowed on the real HPS DDR port even though its
     * average bandwidth was sufficient.  Sixty-four beats absorb those
     * bursts; registered high-water backpressure stops new samples before
     * the remaining convolver pipeline can consume the reserved headroom.
     */
    /* A synchronous M10K FIFO preserves 64-beat elasticity without placing
     * nine thousand payload bits in the congested 200-MHz ALM fabric. */
    (* ramstyle = "M10K" *) logic [143:0] output_fifo_memory [0:63];
    logic [5:0] output_fifo_wr;
    logic [5:0] output_fifo_rd;
    logic [6:0] output_fifo_count;
    logic dma_output_capacity_q;
    logic output_fifo_write_pending_q;
    logic [5:0] output_fifo_write_address_q;
    logic [143:0] output_fifo_write_entry_q;
    logic output_fifo_read_pending_q;
    logic [143:0] output_fifo_memory_read_q;
    logic output_fifo_read_request;
    logic output_fifo_head_valid_q;
    logic [127:0] output_fifo_head_data_q;
    logic [15:0] output_fifo_head_be_q;
    logic [41:0] output_pack_word0;
    logic [41:0] output_pack_word1;
    logic [1:0] output_pack_count;
    logic [31:0] dma_total_read_beats;
    logic [31:0] dma_total_write_beats;
    logic [31:0] dma_last_write_beat_index;
    logic [31:0] dma_reads_outstanding;
    logic [31:0] dma_reads_remaining;
    logic dma_reads_nonzero_q;
    logic dma_reads_one_q;
    logic dma_write_available_q;
    logic dma_read_available_q;
    logic dma_command_valid;
    logic dma_command_write;
    logic [31:0] dma_command_address;
    logic [127:0] dma_command_writedata;
    logic [15:0] dma_command_byteenable;
    logic dma_issue_pending;
    logic dma_issue_write;
    logic [31:0] dma_issue_address;
    logic [127:0] dma_issue_writedata;
    logic [15:0] dma_issue_byteenable;
    logic [31:0] dma_next_read_address;
    logic [31:0] dma_next_write_address;
    logic dma_bus_accept_q;
    logic dma_bus_accept_write_q;
    logic dma_select_valid;
    logic dma_select_write;
    logic dma_start_request;
    logic dma_start_command_q;
    logic dma_clear_status_request;
    logic dma_complete_pending;
    logic dma_abort_request;
    logic dma_input_fire;
    logic dma_input_push;
    logic source_dma_take;
    logic [127:0] dma_readdata_q;
    logic dma_readdatavalid_q;
    (* preserve, dont_merge *) logic dma_input_push_q;
    logic [127:0] dma_input_push_data_q;
    logic dma_output_push;
    logic dma_output_pop;
    logic [127:0] dma_push_data;
    logic [15:0] dma_push_be;
    logic dma_pack_clear;
    logic dma_finalize_pending;
    logic [1:0] dma_finalize_count;
    logic [41:0] dma_finalize_sample;
    logic [41:0] dma_finalize_word0;
    logic [41:0] dma_finalize_word1;

    logic adc_is_channel0;
    logic signed [15:0] adc_centered;

    assign avs_waitrequest = 1'b0;
    assign adc_is_channel0 = (adc_data[14:12] == 3'd0);
    assign adc_centered = $signed({1'b0, adc_data[11:0]}) - 16'sd2048;
    assign adc_ready = enabled && analog_mode && snapshot_coeff_ready &&
                       !source_stage_valid;
    assign dma_reads_outstanding = dma_read_beat - dma_receive_beat;
    assign dma_burstcount = 8'd1;
    /*
     * Avalon-MM commands are fully registered and held until accepted.
     * This removes the former dma_length -> interconnect combinational path
     * while preserving protocol stability under waitrequest.
     */
    assign dma_write = dma_command_valid && dma_command_write;
    assign dma_read = dma_command_valid && !dma_command_write;
    assign dma_address = dma_command_address;
    assign dma_writedata = dma_command_writedata;
    assign dma_byteenable = dma_command_byteenable;
    assign core_sample_valid = core_input_valid;
    assign core_sample_accept = core_input_valid && core_sample_ready;
    assign source_dma_take =
        !source_stage_valid && enabled && snapshot_coeff_ready &&
        !source_analog_mode && dma_active &&
        dma_unpack_take_valid && dma_output_capacity_q;
    assign dma_input_fire = source_dma_take;
    assign dma_input_push = dma_input_push_q;
    assign dma_input_beat_load_request =
        dma_active && !dma_input_read_pending &&
        !dma_unpack_next_valid && !dma_input_beat_load &&
        input_fifo_count != 0;
    assign dma_output_pop =
        dma_bus_accept_q && dma_bus_accept_write_q;
    assign output_fifo_read_request =
        !output_fifo_head_valid_q && !output_fifo_read_pending_q &&
        output_fifo_count != 0;
    assign snapshot_store_read_address =
        ({6'd0, snapshot_seq_snapshot} << 6) +
        ({6'd0, snapshot_seq_snapshot} << 4) +
        {5'd0, snapshot_seq_path};
    assign snapshot_debug_read_address =
        ({6'd0, cfg_snapshot_reg} << 6) +
        ({6'd0, cfg_snapshot_reg} << 4) +
        {5'd0, cfg_path_reg};
    assign cfg_write = snapshot_seq_state == SEQ_WRITE;
    assign cfg_commit = snapshot_auto_commit;
    assign core_cfg_bank = snapshot_seq_bank;
    assign core_cfg_path = snapshot_seq_path;
    assign core_cfg_delay = snapshot_store_read_data[9:0];
    assign core_cfg_coeff_re = snapshot_store_read_data[30:10];
    assign core_cfg_coeff_im = snapshot_store_read_data[51:31];

    /*
     * Register every Avalon write at the IP boundary.  HPS/interconnect
     * address decoding now terminates here; the registered command is applied
     * one clock later and cannot fan directly into the DMA, snapshot, FIFO,
     * or counter control cones.
     */
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            avs_write_q <= 1'b0;
            avs_write_address_q <= 0;
            avs_writedata_q <= 0;
            avs_byteenable_q <= 0;
            avs_read_select_q <= 28'd1;
            dma_abort_request <= 1'b0;
            dma_start_request <= 1'b0;
            dma_start_command_q <= 1'b0;
            dma_clear_status_request <= 1'b0;
            snapshot_store_write <= 1'b0;
            snapshot_store_write_address <= 0;
            snapshot_store_write_data <= 0;
        end else begin
            avs_write_q <= avs_write;
            /* Predecode the CSR word at the boundary.  The one-hot register
             * splits address decoding from the wide read-data mux. */
            case (avs_address)
                6'd0:  avs_read_select_q <= 28'h0000001;
                6'd1:  avs_read_select_q <= 28'h0000002;
                6'd2:  avs_read_select_q <= 28'h0000004;
                6'd3:  avs_read_select_q <= 28'h0000008;
                6'd4:  avs_read_select_q <= 28'h0000010;
                6'd5:  avs_read_select_q <= 28'h0000020;
                6'd6:  avs_read_select_q <= 28'h0000040;
                6'd7:  avs_read_select_q <= 28'h0000080;
                6'd8:  avs_read_select_q <= 28'h0000100;
                6'd9:  avs_read_select_q <= 28'h0000200;
                6'd10: avs_read_select_q <= 28'h0000400;
                6'd11: avs_read_select_q <= 28'h0000800;
                6'd12: avs_read_select_q <= 28'h0001000;
                6'd13: avs_read_select_q <= 28'h0002000;
                6'd14: avs_read_select_q <= 28'h0004000;
                6'd15: avs_read_select_q <= 28'h0008000;
                6'd16: avs_read_select_q <= 28'h0010000;
                6'd17: avs_read_select_q <= 28'h0020000;
                6'd18: avs_read_select_q <= 28'h0040000;
                6'd19: avs_read_select_q <= 28'h0080000;
                6'd20: avs_read_select_q <= 28'h0100000;
                6'd21: avs_read_select_q <= 28'h0200000;
                6'd22: avs_read_select_q <= 28'h0400000;
                6'd23: avs_read_select_q <= 28'h0800000;
                6'd24: avs_read_select_q <= 28'h1000000;
                6'd25: avs_read_select_q <= 28'h2000000;
                6'd26: avs_read_select_q <= 28'h4000000;
                6'd27: avs_read_select_q <= 28'h8000000;
                default: avs_read_select_q <= 28'd0;
            endcase
            dma_abort_request <= avs_write_q &&
                avs_write_address_q == 6'd19 && avs_writedata_q[1];
            dma_start_command_q <= avs_write_q && avs_byteenable_q[0] &&
                avs_write_address_q == 6'd19 && avs_writedata_q[0] &&
                avs_writedata_q[31:16] == 16'hc35a;
            dma_start_request <= dma_start_command_q &&
                !analog_mode && dma_length != 0;
            dma_clear_status_request <= avs_write_q &&
                avs_byteenable_q[0] &&
                avs_write_address_q == 6'd19 && avs_writedata_q[2];
            snapshot_store_write <= avs_write_q &&
                avs_byteenable_q[0] &&
                avs_write_address_q == 6'd26 &&
                cfg_snapshot_reg < SNAPSHOTS && cfg_path_reg < PATHS;
            if (avs_write_q && avs_byteenable_q[0] &&
                avs_write_address_q == 6'd26 &&
                cfg_snapshot_reg < SNAPSHOTS && cfg_path_reg < PATHS) begin
                snapshot_store_write_address <=
                    ({6'd0, cfg_snapshot_reg} << 6) +
                    ({6'd0, cfg_snapshot_reg} << 4) +
                    {5'd0, cfg_path_reg};
                snapshot_store_write_data <= {
                    avs_writedata_q[20:0], cfg_coeff_re_reg,
                    cfg_delay_reg
                };
            end
            if (avs_write) begin
                avs_write_address_q <= avs_address;
                avs_writedata_q <= avs_writedata;
                avs_byteenable_q <= avs_byteenable;
            end
        end
    end

    /*
     * Split the CSR13 zero-normalisation from the state register.  The old
     * direct assignment placed a 32-bit zero detector, data mux and reset mux
     * between avs_writedata_q and snapshot_length in one 200 MHz cycle.
     * Data/zero are meaningful only with the reset-qualified write pulse.
     */
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n)
            snapshot_length_write_q <= 1'b0;
        else
            snapshot_length_write_q <= avs_write_q &&
                avs_byteenable_q[0] && avs_write_address_q == 6'd13;
    end

    /* Snapshot count is a cold configuration register.  Pipeline its
     * 32-bit range check before the state register so a CSR data bit cannot
     * traverse the comparator, select and reset mux in one 200-MHz cycle. */
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n)
            snapshot_count_write_q <= 1'b0;
        else
            snapshot_count_write_q <= avs_write_q &&
                avs_byteenable_q[0] && avs_write_address_q == 6'd14;
    end

    always_ff @(posedge clk) begin
        snapshot_length_data_q <= avs_writedata_q;
        snapshot_length_zero_q <= (avs_writedata_q == 0);
        snapshot_count_data_q <= avs_writedata_q[5:0];
        snapshot_count_invalid_q <=
            (avs_writedata_q == 0 || avs_writedata_q > SNAPSHOTS);
        /* Pre-register the constant 21-bit shift.  The unpack state machine
         * then selects between local registers instead of combining its
         * state/reset mux with a 128-bit cross-region route. */
        dma_unpack_shifted_q <= dma_unpack_shift[127:21];
    end

    /* Isolate the non-DMA mailbox/counters from dma_active and the wide
     * convolver output region.  At most one result arrives every two clocks,
     * so the extra capture stage cannot reduce throughput. */
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n)
            nondma_output_valid_q <= 1'b0;
        else
            nondma_output_valid_q <= core_out_valid && !dma_active;
    end

    /* Turn the multi-term FIFO availability test into a local one-cycle
     * prefetch event.  The self-inhibit makes this a pulse even though the
     * read-pending state is updated by the consumer one clock later. */
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n)
            dma_input_beat_load <= 1'b0;
        else
            dma_input_beat_load <= dma_input_beat_load_request;
    end


    always_ff @(posedge clk) begin
        nondma_output_overrun_q <= output_pending;
        nondma_output_re_q <= core_out_re;
        nondma_output_im_q <= core_out_im;
    end

    /*
     * Register the F2SDRAM read-return channel at the IP boundary. Avalon
     * readdatavalid is already a synchronous pulse; delaying data and valid
     * together by one cycle preserves every beat while isolating the
     * interconnect from FIFO RAM inputs and accounting counters.
     */
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            dma_readdatavalid_q <= 1'b0;
            dma_input_push_q <= 1'b0;
        end else begin
            dma_readdatavalid_q <= dma_readdatavalid;
            dma_input_push_q <= dma_active && dma_readdatavalid_q;
        end
    end

    /* The return payload is meaningful only when its registered valid pulse
     * is asserted.  Keep the 256 payload bits out of the asynchronous-reset
     * process: resetting them creates a high-fanout reset/data mux across the
     * F2SDRAM boundary without changing protocol-visible behaviour. */
    always_ff @(posedge clk) begin
        if (dma_readdatavalid)
            dma_readdata_q <= dma_readdata;
        if (dma_active && dma_readdatavalid_q)
            dma_input_push_data_q <= dma_readdata_q;
    end

    always_ff @(posedge clk) begin
        if (snapshot_store_write)
            snapshot_store[snapshot_store_write_address] <=
                snapshot_store_write_data;
        snapshot_store_read_data <=
            snapshot_store[snapshot_store_read_address];
        /* Independent observation port: software can render the exact H/D
         * records currently stored in PL without disturbing prefetch. */
        snapshot_debug_read_data <=
            snapshot_store[snapshot_debug_read_address];
    end

    channel_parallel_convolver #(
        .LANES(LANES),
        .PATHS(PATHS),
        .HISTORY_DEPTH(1024)
    ) convolver (
        .clk,
        .reset_n,
        .soft_clear(dma_start_request),
        .cfg_write,
        .cfg_bank(core_cfg_bank),
        .cfg_path(core_cfg_path),
        .cfg_delay(core_cfg_delay),
        .cfg_coeff_re(core_cfg_coeff_re),
        .cfg_coeff_im(core_cfg_coeff_im),
        .cfg_commit,
        .active_bank,
        .sample_valid(core_sample_valid),
        .sample_ready(core_sample_ready),
        .sample_in(input_sample),
        .out_valid(core_out_valid),
        .out_re(core_out_re),
        .out_im(core_out_im),
        .sample_count(core_sample_count),
        .stall_count(core_stall_count)
    );

    always_comb begin
        unique case (1'b1)
            avs_read_select_q[0]:  avs_readdata_comb = CORE_ID;
            avs_read_select_q[1]:  avs_readdata_comb = {30'd0, analog_mode, enabled};
            avs_read_select_q[2]:  avs_readdata_comb = {
                20'd0, snapshot_prefetch_error, snapshot_coeff_ready,
                dma_error, dma_done, dma_active,
                adc_ready, input_pending, output_pending,
                core_sample_ready, active_bank, analog_mode, enabled
            };
            avs_read_select_q[3]:  avs_readdata_comb = {
                18'd0, cfg_snapshot_reg, cfg_bank_reg, cfg_path_reg
            };
            avs_read_select_q[4]:  avs_readdata_comb = {22'd0, cfg_delay_reg};
            avs_read_select_q[5]:  avs_readdata_comb = 32'd0;
            avs_read_select_q[6]:  avs_readdata_comb = 32'd0;
            avs_read_select_q[7]:  avs_readdata_comb = output_pending ?
                                   {11'd0, output_re} : 32'h8000_0000;
            avs_read_select_q[8]:  avs_readdata_comb = core_sample_count;
            avs_read_select_q[9]:  avs_readdata_comb =
                                   core_stall_count_read_q;
            avs_read_select_q[10]: avs_readdata_comb = output_count;
            avs_read_select_q[11]: avs_readdata_comb = output_overrun_count;
            avs_read_select_q[12]: avs_readdata_comb = adc_drop_count;
            avs_read_select_q[13]: avs_readdata_comb = snapshot_length;
            avs_read_select_q[14]: avs_readdata_comb = {26'd0, snapshot_count};
            avs_read_select_q[15]: avs_readdata_comb = {
                16'd0, snapshot_seq_path, active_snapshot,
                snapshot_prefetch_error, snapshot_coeff_ready,
                (snapshot_seq_state != SEQ_IDLE)
            };
            avs_read_select_q[16]: avs_readdata_comb = dma_input_base;
            avs_read_select_q[17]: avs_readdata_comb = dma_output_base;
            avs_read_select_q[18]: avs_readdata_comb = dma_length;
            avs_read_select_q[19]: avs_readdata_comb = {
                13'd0, output_fifo_count, input_fifo_count,
                dma_error, dma_done, dma_active
            };
            avs_read_select_q[20]: avs_readdata_comb = dma_output_samples;
            avs_read_select_q[21]: avs_readdata_comb = dma_read_beat;
            avs_read_select_q[22]: avs_readdata_comb = dma_write_beat;
            avs_read_select_q[23]: avs_readdata_comb =
                {22'd0, snapshot_debug_read_data[9:0]};
            avs_read_select_q[24]: avs_readdata_comb =
                {{11{snapshot_debug_read_data[30]}},
                 snapshot_debug_read_data[30:10]};
            avs_read_select_q[25]: avs_readdata_comb = 32'h5244_4231; // "RDB1"
            avs_read_select_q[26]: avs_readdata_comb =
                {{11{snapshot_debug_read_data[51]}},
                 snapshot_debug_read_data[51:31]};
            avs_read_select_q[27]: avs_readdata_comb =
                {{11{output_im[20]}}, output_im};
            default: avs_readdata_comb = 32'd0;
        endcase
    end

    /* Two registered CSR stages terminate both address and read-data paths locally. */
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            avs_readdata_q <= 0;
            avs_readdata_q2 <= 0;
            core_stall_count_read_q <= 0;
        end else begin
            core_stall_count_read_q <= core_stall_count;
            avs_readdata_q <= avs_readdata_comb;
            avs_readdata_q2 <= avs_readdata_q;
        end
    end
    assign avs_readdata = avs_readdata_q2;

    /*
     * Keep the payload RAM writes out of the asynchronously-reset control
     * process.  Leaving unreset memories inside that process makes Quartus
     * synthesize reset-controlled data muxes and creates long reset-network
     * paths into every FIFO payload bit.
     */
    always_ff @(posedge clk) begin
        if (input_fifo_write_pending_q)
            input_fifo[input_fifo_write_address_q] <= input_fifo_write_data_q;

        if (output_fifo_write_pending_q)
            output_fifo_memory[output_fifo_write_address_q] <=
                output_fifo_write_entry_q;
        if (output_fifo_read_request)
            output_fifo_memory_read_q <= output_fifo_memory[output_fifo_rd];
    end

    /*
     * Snapshot preload sequencer.
     *
     * The host writes all 41x80 H/D entries once into the M10K snapshot
     * store. On prime, snapshots 0 and 1 are copied into the convolver's
     * two coefficient banks. While one bank is active, the next snapshot is
     * copied into the inactive bank in 160 clocks (read/write per path).
     * The commit pulse is aligned to the final accepted sample, and the
     * convolver toggles banks after issuing that sample's second path group.
     */
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            snapshot_seq_state <= SEQ_IDLE;
            snapshot_seq_kind <= 0;
            snapshot_seq_snapshot <= 0;
            snapshot_seq_bank <= 0;
            snapshot_seq_path <= 0;
            snapshot_prefetch_pending <= 1'b0;
            snapshot_prefetch_snapshot <= 0;
            snapshot_prefetch_bank <= 0;
            snapshot_coeff_ready <= 1'b0;
            snapshot_prefetch_error <= 1'b0;
            snapshot_auto_commit <= 1'b0;
            snapshot_boundary_advance <= 1'b0;
            snapshot_drain_count <= 0;
            snapshot_prefetch_cursor <= 0;
            snapshot_samples_remaining <= 1;
            active_snapshot <= 0;
        end else begin
            snapshot_auto_commit <= 1'b0;
            snapshot_boundary_advance <= 1'b0;

            if (snapshot_prime_request) begin
                snapshot_seq_state <= SEQ_READ;
                snapshot_seq_kind <= 0;
                snapshot_seq_snapshot <= 0;
                snapshot_seq_bank <= active_bank;
                snapshot_seq_path <= 0;
                snapshot_prefetch_pending <= 1'b0;
                snapshot_coeff_ready <= 1'b0;
                snapshot_prefetch_error <= 1'b0;
                snapshot_drain_count <= 0;
                snapshot_prefetch_cursor <=
                    snapshot_count > 2 ? 6'd2 : 6'd0;
                snapshot_samples_remaining <= snapshot_length;
                active_snapshot <= 0;
            end else begin
                if (core_sample_accept && snapshot_coeff_ready) begin
                    if (snapshot_samples_remaining <= 1) begin
                        snapshot_samples_remaining <= snapshot_length;
                        if (snapshot_count > 1 &&
                            (analog_mode || !dma_active ||
                             core_input_has_more_dma)) begin
                            snapshot_auto_commit <= 1'b1;
                            /*
                             * Commit must be generated on the accepted
                             * boundary sample.  The lower-priority preload
                             * bookkeeping is intentionally delayed one clock
                             * so the 32-bit sample-length comparator does not
                             * feed every prefetch register at 200 MHz.
                             */
                            snapshot_boundary_advance <= 1'b1;
                        end
                    end else begin
                        snapshot_samples_remaining <=
                            snapshot_samples_remaining - 1'b1;
                    end
                end

                if (snapshot_boundary_advance) begin
                    active_snapshot <=
                        (active_snapshot + 1 >= snapshot_count) ?
                        0 : active_snapshot + 1'b1;
                    if (snapshot_seq_state != SEQ_IDLE ||
                        snapshot_prefetch_pending) begin
                        snapshot_prefetch_error <= 1'b1;
                    end else begin
                        snapshot_prefetch_pending <= 1'b1;
                        snapshot_prefetch_snapshot <=
                            snapshot_prefetch_cursor;
                        /*
                         * active_bank is still the just-finished bank on the
                         * group-1/commit edge. It is the bank to refill.
                         */
                        snapshot_prefetch_bank <= active_bank;
                        snapshot_prefetch_cursor <=
                            (snapshot_prefetch_cursor + 1 >=
                             snapshot_count) ?
                            0 : snapshot_prefetch_cursor + 1'b1;
                    end
                end

                case (snapshot_seq_state)
                    SEQ_IDLE: begin
                        if (snapshot_prefetch_pending) begin
                            snapshot_seq_kind <= 2;
                            snapshot_seq_snapshot <=
                                snapshot_prefetch_snapshot;
                            snapshot_seq_bank <= snapshot_prefetch_bank;
                            snapshot_seq_path <= 0;
                            snapshot_seq_state <= SEQ_READ;
                            snapshot_prefetch_pending <= 1'b0;
                        end
                    end

                    SEQ_READ:
                        snapshot_seq_state <= SEQ_WRITE;

                    SEQ_WRITE: begin
                        if (snapshot_seq_path == PATHS - 1) begin
                            if (snapshot_seq_kind == 0) begin
                                snapshot_seq_kind <= 1;
                                snapshot_seq_snapshot <=
                                    snapshot_count > 1 ? 1 : 0;
                                snapshot_seq_bank <= ~active_bank;
                                snapshot_seq_path <= 0;
                                snapshot_seq_state <= SEQ_READ;
                            end else begin
                                /*
                                 * The convolver registers cfg_* at its
                                 * boundary and fans into lane-local storage.
                                 * Drain all configuration pipeline stages so
                                 * path 79 is committed
                                 * before ready/idle.
                                 */
                                snapshot_seq_state <= SEQ_DRAIN;
                                snapshot_drain_count <= 0;
                            end
                        end else begin
                            snapshot_seq_path <=
                                snapshot_seq_path + 1'b1;
                            snapshot_seq_state <= SEQ_READ;
                        end
                    end

                    SEQ_DRAIN: begin
                        if (snapshot_drain_count != 2) begin
                            snapshot_drain_count <=
                                snapshot_drain_count + 1'b1;
                        end else begin
                            snapshot_drain_count <= 0;
                            snapshot_seq_state <= SEQ_IDLE;
                            if (snapshot_seq_kind == 1)
                                snapshot_coeff_ready <= 1'b1;
                        end
                    end

                    default:
                        snapshot_seq_state <= SEQ_IDLE;
                endcase
            end
        end
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            enabled <= 1'b0;
            analog_mode <= 1'b0;
            cfg_path_reg <= 0;
            cfg_bank_reg <= 1'b1;
            cfg_snapshot_reg <= 0;
            cfg_delay_reg <= 0;
            cfg_coeff_re_reg <= 0;
            cfg_coeff_im_reg <= 0;
            snapshot_prime_request <= 1'b0;
            snapshot_length <= 32'd512;
            snapshot_count <= SNAPSHOTS;
            input_pending <= 1'b0;
            input_data_reg <= 0;
            source_analog_mode <= 1'b0;
            source_select_analog_q <= 1'b0;
            source_stage_valid <= 1'b0;
            source_stage_data <= 0;
            source_stage_has_more_dma <= 1'b0;
            core_input_valid <= 1'b0;
            core_input_data <= 0;
            core_input_has_more_dma <= 1'b0;
            output_pending <= 1'b0;
            output_re <= 0;
            output_im <= 0;
            output_count <= 0;
            output_overrun_count <= 0;
            adc_drop_count <= 0;
            dma_input_base <= 0;
            dma_output_base <= 0;
            dma_length <= 0;
            dma_last_sample_index <= 0;
            dma_total_read_beats <= 0;
            dma_total_write_beats <= 0;
            dma_last_write_beat_index <= 0;
            dma_active <= 1'b0;
            dma_done <= 1'b0;
            dma_error <= 1'b0;
            dma_read_beat <= 0;
            dma_receive_beat <= 0;
            dma_write_beat <= 0;
            dma_input_samples <= 0;
            dma_output_samples <= 0;
            input_fifo_wr <= 0;
            input_fifo_rd <= 0;
            input_fifo_count <= 0;
            input_fifo_write_pending_q <= 1'b0;
            input_fifo_write_address_q <= 0;
            input_fifo_write_data_q <= 0;
            dma_unpack_valid <= 1'b0;
            dma_unpack_take_valid <= 1'b0;
            dma_unpack_shift <= 0;
            dma_unpack_slot <= 0;
            dma_unpack_next_valid <= 1'b0;
            dma_unpack_next_data <= 0;
            dma_input_read_pending <= 1'b0;
            dma_input_read_address <= 0;
            dma_source_advance_q <= 1'b0;
            dma_unpack_advance_q <= 1'b0;
            dma_source_last_q <= 1'b0;
            dma_has_more_after_take_q <= 1'b0;
            dma_output_last_q <= 1'b0;
            output_fifo_wr <= 0;
            output_fifo_rd <= 0;
            output_fifo_count <= 0;
            dma_output_capacity_q <= 1'b1;
            output_fifo_write_pending_q <= 1'b0;
            output_fifo_write_address_q <= 0;
            output_fifo_write_entry_q <= 0;
            output_fifo_read_pending_q <= 1'b0;
            output_fifo_head_valid_q <= 1'b0;
            output_fifo_head_data_q <= 0;
            output_fifo_head_be_q <= 0;
            output_pack_word0 <= 0;
            output_pack_word1 <= 0;
            output_pack_count <= 0;
            dma_command_valid <= 1'b0;
            dma_command_write <= 1'b0;
            dma_command_address <= 0;
            dma_command_writedata <= 0;
            dma_command_byteenable <= 0;
            dma_issue_pending <= 1'b0;
            dma_issue_write <= 1'b0;
            dma_issue_address <= 0;
            dma_issue_writedata <= 0;
            dma_issue_byteenable <= 0;
            dma_next_read_address <= 0;
            dma_next_write_address <= 0;
            dma_bus_accept_q <= 1'b0;
            dma_bus_accept_write_q <= 1'b0;
            dma_reads_remaining <= 0;
            dma_reads_nonzero_q <= 1'b0;
            dma_reads_one_q <= 1'b0;
            dma_write_available_q <= 1'b0;
            dma_read_available_q <= 1'b0;
            dma_select_valid <= 1'b0;
            dma_select_write <= 1'b0;
            dma_complete_pending <= 1'b0;
            dma_output_push <= 1'b0;
            dma_push_data <= 0;
            dma_push_be <= 0;
            dma_pack_clear <= 1'b0;
            dma_finalize_pending <= 1'b0;
            dma_finalize_count <= 0;
            dma_finalize_sample <= 0;
            dma_finalize_word0 <= 0;
            dma_finalize_word1 <= 0;
        end else begin
            if (snapshot_length_write_q)
                snapshot_length <= snapshot_length_zero_q ?
                    32'd1 : snapshot_length_data_q;
            if (snapshot_count_write_q)
                snapshot_count <= snapshot_count_invalid_q ?
                    SNAPSHOTS : snapshot_count_data_q;
            snapshot_prime_request <= 1'b0;
            dma_complete_pending <= 1'b0;
            source_analog_mode <= analog_mode;
            source_select_analog_q <= analog_mode;
            dma_output_push <= 1'b0;
            output_fifo_write_pending_q <= dma_output_push;
            input_fifo_write_pending_q <= dma_input_push;
            if (dma_input_push) begin
                input_fifo_write_address_q <= input_fifo_wr;
                input_fifo_write_data_q <= dma_input_push_data_q;
            end
            if (dma_output_push) begin
                output_fifo_write_address_q <= output_fifo_wr;
                output_fifo_write_entry_q <= {dma_push_be, dma_push_data};
            end
            dma_pack_clear <= 1'b0;
            dma_finalize_pending <= 1'b0;
            dma_bus_accept_q <= dma_command_valid &&
                                !dma_waitrequest;
            if (dma_command_valid && !dma_waitrequest)
                dma_bus_accept_write_q <= dma_command_write;
            dma_source_advance_q <= source_dma_take;
            dma_unpack_advance_q <= source_dma_take;
            if (source_dma_take)
                dma_source_last_q <=
                    !dma_has_more_after_take_q;
            dma_has_more_after_take_q <=
                (dma_input_samples != dma_last_sample_index);
            dma_output_last_q <=
                (dma_output_samples == dma_last_sample_index);
            dma_write_available_q <=
                output_fifo_head_valid_q && !dma_output_pop;
            dma_output_capacity_q <= output_fifo_count < 7'd48;

            /* First stage reads all four short banks with a local 16:1 mux;
             * the following cycle selects one registered bank. */
            if (output_fifo_read_request) begin
                output_fifo_read_pending_q <= 1'b1;
            end
            if (output_fifo_read_pending_q) begin
                output_fifo_head_data_q <= output_fifo_memory_read_q[127:0];
                output_fifo_head_be_q <= output_fifo_memory_read_q[143:128];
                output_fifo_head_valid_q <= 1'b1;
                output_fifo_read_pending_q <= 1'b0;
            end
            if (dma_output_pop)
                output_fifo_head_valid_q <= 1'b0;
            dma_read_available_q <=
                dma_reads_nonzero_q &&
                !(dma_bus_accept_q && !dma_bus_accept_write_q &&
                  dma_reads_one_q) &&
                ((input_fifo_count + dma_reads_outstanding) < 12);

            /*
             * Flush context was captured on the preceding clock.  The wide
             * output mux now sees only local registered operands and no DMA
             * length/count comparison.
             */
            if (dma_finalize_pending) begin
                dma_output_push <= 1'b1;
                case (dma_finalize_count)
                    0: begin
                        dma_push_data <= {
                            86'd0, dma_finalize_sample
                        };
                        dma_push_be <= 16'h003f;
                    end
                    1: begin
                        dma_push_data <= {
                            44'd0, dma_finalize_sample,
                            dma_finalize_word0
                        };
                        dma_push_be <= 16'h07ff;
                    end
                    default: begin
                        dma_push_data <= {
                            2'd0,
                            dma_finalize_sample,
                            dma_finalize_word0,
                            dma_finalize_word1
                        };
                        dma_push_be <= 16'hffff;
                    end
                endcase
            end

            if (avs_write_q && avs_byteenable_q[0]) begin
                case (avs_write_address_q)
                    6'd1: begin
                        enabled <= avs_writedata_q[0];
                        analog_mode <= avs_writedata_q[1];
                        if (!avs_writedata_q[0]) begin
                            core_input_valid <= 1'b0;
                            source_stage_valid <= 1'b0;
                        end
                        if (avs_writedata_q[2])
                            snapshot_prime_request <= 1'b1;
                        if (avs_writedata_q[3]) begin
                            output_count <= 0;
                            output_overrun_count <= 0;
                            adc_drop_count <= 0;
                        end
                        if (avs_writedata_q[4])
                            output_pending <= 1'b0;
                    end
                    6'd3: begin
                        cfg_path_reg <= avs_writedata_q[6:0];
                        cfg_bank_reg <= avs_writedata_q[8];
                        cfg_snapshot_reg <= avs_writedata_q[14:9];
                    end
                    6'd4: cfg_delay_reg <= avs_writedata_q[9:0];
                    6'd5: begin
                        cfg_coeff_re_reg <= avs_writedata_q[20:0];
                    end
                    6'd26: begin
                        cfg_coeff_im_reg <= avs_writedata_q[20:0];
                    end
                    6'd6: if (!analog_mode && !input_pending) begin
                        input_data_reg <= avs_writedata_q[20:0];
                        input_pending <= 1'b1;
                    end
                    6'd13: begin end
                    6'd14: begin end
                    6'd16: dma_input_base <=
                        {avs_writedata_q[31:4], 4'b0};
                    6'd17: dma_output_base <=
                        {avs_writedata_q[31:4], 4'b0};
                    6'd18: begin
                        dma_length <= avs_writedata_q;
                        dma_last_sample_index <=
                            avs_writedata_q == 0 ?
                            0 : avs_writedata_q - 1'b1;
                    end
                    /* The control CPU supplies packed-beat counts. Keeping
                     * division by 3/6 out of this 200 MHz clock domain
                     * removes a 34-level combinational divider. */
                    6'd28: dma_total_read_beats <= avs_writedata_q;
                    6'd29: begin
                        dma_total_write_beats <= avs_writedata_q;
                        dma_last_write_beat_index <=
                            avs_writedata_q == 0 ?
                            0 : avs_writedata_q - 1'b1;
                    end
                    6'd19: begin end
                    default: begin end
                endcase
            end

            if (core_sample_accept)
                core_input_valid <= 1'b0;

            /*
             * Two one-entry source stages. Arbitration/FIFO extraction
             * terminates in source_stage_*; the convolver-facing register
             * receives only a local register-to-register transfer.  The
             * source stage refills on each group-0 accept, preserving one
             * accepted sample every two 200-MHz clocks.
             */
            if (!core_input_valid && source_stage_valid && enabled) begin
                core_input_data <= source_stage_data;
                /* Dedicated physical copy for the convolver input fanout.
                 * It is cycle-identical to core_input_data but can be placed
                 * beside the ten local sample groups. */
                input_sample <= source_stage_data;
                core_input_has_more_dma <= source_stage_has_more_dma;
                core_input_valid <= 1'b1;
                source_stage_valid <= 1'b0;
            end

            if (!source_stage_valid && enabled &&
                snapshot_coeff_ready) begin
                if (source_select_analog_q && adc_valid &&
                    adc_is_channel0) begin
                    source_stage_data <=
                        $signed({{5{adc_centered[15]}}, adc_centered}) <<< 9;
                    source_stage_valid <= 1'b1;
                    source_stage_has_more_dma <= 1'b1;
                end else if (source_dma_take) begin
                    source_stage_data <= dma_unpack_shift[20:0];
                    source_stage_valid <= 1'b1;
                    source_stage_has_more_dma <=
                        dma_has_more_after_take_q;
                end else if (!source_select_analog_q && !dma_active &&
                             input_pending) begin
                    source_stage_data <= input_data_reg;
                    source_stage_valid <= 1'b1;
                    source_stage_has_more_dma <= 1'b1;
                    input_pending <= 1'b0;
                end
            end

            /*
             * Two-level beat prefetch and a fixed low-word shift remove the
             * 16x128 RAM/slot mux from the 100-MS/s sample path.  The next beat
             * is fetched while six samples from the current beat are being
             * consumed, so the sample acceptance interval remains two clocks.
             */
            if (dma_input_beat_load) begin
                dma_input_read_address <= input_fifo_rd;
                dma_input_read_pending <= 1'b1;
                input_fifo_rd <= input_fifo_rd + 1'b1;
            end
            if (dma_input_read_pending) begin
                dma_unpack_next_data <=
                    input_fifo[dma_input_read_address];
                dma_unpack_next_valid <= 1'b1;
                dma_input_read_pending <= 1'b0;
            end
            if (!dma_unpack_valid && dma_unpack_next_valid) begin
                dma_unpack_shift <= dma_unpack_next_data;
                dma_unpack_slot <= 0;
                dma_unpack_valid <= 1'b1;
                dma_unpack_take_valid <= 1'b1;
                dma_unpack_next_valid <= 1'b0;
            end
            if (source_dma_take) begin
                dma_input_samples <= dma_input_samples + 1'b1;
            end
            if (dma_unpack_advance_q) begin
                if (dma_unpack_slot == 3'd5 ||
                    dma_source_last_q) begin
                    if (dma_unpack_next_valid) begin
                        dma_unpack_shift <= dma_unpack_next_data;
                        dma_unpack_slot <= 0;
                        dma_unpack_valid <= 1'b1;
                        dma_unpack_take_valid <= 1'b1;
                        dma_unpack_next_valid <= 1'b0;
                    end else begin
                        dma_unpack_valid <= 1'b0;
                        dma_unpack_take_valid <= 1'b0;
                    end
                end else begin
                    dma_unpack_shift <= {21'd0, dma_unpack_shifted_q};
                    dma_unpack_slot <= dma_unpack_slot + 1'b1;
                end
            end

            if (dma_bus_accept_q && !dma_bus_accept_write_q)
                dma_read_beat <= dma_read_beat + 1'b1;
            if (dma_bus_accept_q && !dma_bus_accept_write_q &&
                dma_reads_nonzero_q) begin
                dma_reads_remaining <= dma_reads_remaining - 1'b1;
                dma_reads_nonzero_q <= !dma_reads_one_q;
                dma_reads_one_q <= dma_reads_remaining == 2;
            end
            if (dma_bus_accept_q) begin
                if (dma_bus_accept_write_q)
                    dma_next_write_address <=
                        dma_next_write_address + 32'd16;
                else
                    dma_next_read_address <=
                        dma_next_read_address + 32'd16;
            end

            if (dma_command_valid) begin
                if (!dma_waitrequest)
                    dma_command_valid <= 1'b0;
            end else if (dma_bus_accept_q) begin
                /*
                 * Keep one local accounting cycle after an accepted command.
                 * This lets waitrequest terminate at the small accept register
                 * rather than at FIFO counters and completion state.
                 */
            end else if (dma_issue_pending) begin
                dma_command_valid <= 1'b1;
                dma_command_write <= dma_issue_write;
                dma_command_address <= dma_issue_address;
                dma_command_writedata <= dma_issue_writedata;
                dma_command_byteenable <= dma_issue_byteenable;
                dma_issue_pending <= 1'b0;
            end else if (dma_select_valid) begin
                dma_issue_pending <= 1'b1;
                dma_issue_write <= dma_select_write;
                if (dma_select_write) begin
                    dma_issue_address <= dma_next_write_address;
                    dma_issue_writedata <= output_fifo_head_data_q;
                    dma_issue_byteenable <= output_fifo_head_be_q;
                end else begin
                    dma_issue_address <= dma_next_read_address;
                    dma_issue_byteenable <= 16'hffff;
                end
                dma_select_valid <= 1'b0;
            end else if (dma_active) begin
                /*
                  * Writes take priority so the output FIFO cannot back up. A
                  * request stage captures all fields from local state; only
                  * that stage can drive the held Avalon command registers.
                  */
                if (dma_write_available_q) begin
                    dma_select_valid <= 1'b1;
                    dma_select_write <= 1'b1;
                end else if (dma_read_available_q) begin
                    dma_select_valid <= 1'b1;
                    dma_select_write <= 1'b0;
                end
            end

            /* Abort changes only scheduler-valid state.  Keeping it out of
             * the enclosing datapath mux prevents one CSR address bit from
             * becoming a timing path to all 128 dma_issue_writedata bits. */
            if (dma_abort_request) begin
                dma_active <= 1'b0;
                dma_command_valid <= 1'b0;
                dma_issue_pending <= 1'b0;
                dma_select_valid <= 1'b0;
                dma_reads_nonzero_q <= 1'b0;
                dma_reads_one_q <= 1'b0;
            end

            if (dma_clear_status_request) begin
                dma_done <= 1'b0;
                dma_error <= 1'b0;
            end

            if (dma_input_push) begin
                if (input_fifo_count == 16 && !dma_input_beat_load) begin
                    dma_error <= 1'b1;
                end
                /* Every asserted push is an already accepted F2SDRAM return
                 * beat.  Upstream high-water flow control makes overflow an
                 * error-only condition, so do not put the count/full cone on
                 * the write pointer enable path. */
                input_fifo_wr <= input_fifo_wr + 1'b1;
                dma_receive_beat <= dma_receive_beat + 1'b1;
            end

            case ({dma_input_push &&
                   (input_fifo_count != 16 || dma_input_beat_load),
                   dma_input_beat_load})
                2'b10: input_fifo_count <= input_fifo_count + 1'b1;
                2'b01: input_fifo_count <= input_fifo_count - 1'b1;
                default: begin end
            endcase

            if (adc_valid && adc_is_channel0 && enabled && analog_mode &&
                !adc_ready)
                adc_drop_count <= adc_drop_count + 1'b1;

            if (nondma_output_valid_q) begin
                if (nondma_output_overrun_q)
                    output_overrun_count <= output_overrun_count + 1'b1;
                output_re <= nondma_output_re_q;
                output_im <= nondma_output_im_q;
                output_pending <= 1'b1;
                output_count <= output_count + 1'b1;
            end

            if (dma_pack_clear) begin
                dma_output_push <= 1'b0;
                dma_finalize_pending <= 1'b0;
                output_pack_word0 <= 0;
                output_pack_word1 <= 0;
                output_pack_count <= 0;
            end else if (dma_active && core_out_valid) begin
                dma_output_samples <= dma_output_samples + 1'b1;
                /*
                 * Fixed shift on every output: no pack-count-controlled
                 * write mux on the three 32-bit staging words.
                 * word0 is newest and word2 is oldest.
                 */
                output_pack_word1 <= output_pack_word0;
                output_pack_word0 <= {core_out_im, core_out_re};
                /*
                 * Capture the four-word context on every output.  Only the
                 * one-bit pending event depends on the full/last comparator,
                 * so that comparator no longer drives 131 data registers.
                 */
                dma_finalize_count <= output_pack_count;
                dma_finalize_sample <= {core_out_im, core_out_re};
                dma_finalize_word0 <= output_pack_word0;
                dma_finalize_word1 <= output_pack_word1;
                if (output_pack_count == 2 ||
                    dma_output_last_q) begin
                    dma_finalize_pending <= 1'b1;
                    output_pack_count <= 0;
                end else begin
                    output_pack_count <= output_pack_count + 1'b1;
                end
            end

            if (output_fifo_write_pending_q) begin
                if (output_fifo_count == 64 && !dma_output_pop) begin
                    dma_error <= 1'b1;
                end else begin
                    output_fifo_wr <= output_fifo_wr + 1'b1;
                end
            end

            if (dma_output_pop) begin
                output_fifo_rd <= output_fifo_rd + 1'b1;
                dma_write_beat <= dma_write_beat + 1'b1;
                if (dma_write_beat == dma_last_write_beat_index)
                    dma_complete_pending <= 1'b1;
            end
            case ({output_fifo_write_pending_q && !(output_fifo_count == 64 &&
                                        !dma_output_pop), dma_output_pop})
                2'b10: output_fifo_count <= output_fifo_count + 1'b1;
                2'b01: output_fifo_count <= output_fifo_count - 1'b1;
                default: begin end
            endcase

            if (dma_complete_pending) begin
                dma_active <= 1'b0;
                dma_done <= 1'b1;
            end

            /*
             * The CSR decoder produces only this one-bit event.  All wide
             * counters, pointers, addresses and payload state are reset from
             * the registered event one clock later, so the HPS write bus is
             * absent from every DMA data/control endpoint.
             */
            if (dma_start_request) begin
                dma_active <= 1'b1;
                dma_done <= 1'b0;
                dma_error <= 1'b0;
                dma_read_beat <= 0;
                dma_reads_remaining <= dma_total_read_beats;
                dma_reads_nonzero_q <= 1'b1;
                dma_reads_one_q <= dma_total_read_beats == 1;
                dma_receive_beat <= 0;
                dma_write_beat <= 0;
                dma_input_samples <= 0;
                dma_output_samples <= 0;
                input_fifo_wr <= 0;
                input_fifo_rd <= 0;
                input_fifo_count <= 0;
                input_fifo_write_pending_q <= 1'b0;
                dma_unpack_valid <= 1'b0;
                dma_unpack_take_valid <= 1'b0;
                dma_unpack_shift <= 0;
                dma_unpack_slot <= 0;
                dma_unpack_next_valid <= 1'b0;
                dma_input_read_pending <= 1'b0;
                dma_source_advance_q <= 1'b0;
                output_fifo_wr <= 0;
                output_fifo_rd <= 0;
                output_fifo_count <= 0;
                dma_output_capacity_q <= 1'b1;
                output_fifo_write_pending_q <= 1'b0;
                output_fifo_read_pending_q <= 1'b0;
                output_fifo_head_valid_q <= 1'b0;
                source_stage_valid <= 1'b0;
                core_input_valid <= 1'b0;
                dma_command_valid <= 1'b0;
                dma_issue_pending <= 1'b0;
                dma_select_valid <= 1'b0;
                dma_next_read_address <= dma_input_base;
                dma_next_write_address <= dma_output_base;
                dma_pack_clear <= 1'b1;
            end

            if (avs_read && avs_address == 6'd7)
                output_pending <= 1'b0;
        end
    end
endmodule
