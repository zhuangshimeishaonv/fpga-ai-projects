`timescale 1ns/1ps

/*
 * AD7928 dual-channel acquisition engine.
 *
 * The command pipeline alternates ADC0/ADC1 while every returned sample is
 * tagged with the channel reported by the converter. The default aggregate
 * rate is 8 kS/s (4 kS/s/channel) for the time-stretched analog loop.
 */
module channel_adc_ad7928 #(
    parameter integer CLOCK_HZ = 100000000,
    parameter integer FIFO_DEPTH = 1024
) (
    input  logic        clk,
    input  logic        reset_n,

    input  logic [3:0]  avs_address,
    input  logic        avs_read,
    input  logic        avs_write,
    input  logic [31:0] avs_writedata,
    input  logic [3:0]  avs_byteenable,
    output logic [31:0] avs_readdata,
    output logic        avs_waitrequest,

    output logic        adc_cs_n,
    output logic        adc_din,
    input  logic        adc_dout,
    output logic        adc_sclk,

    output logic [15:0] sample_data,
    output logic        sample_valid,
    input  logic        sample_ready
);
    localparam integer FIFO_AW = $clog2(FIFO_DEPTH);
    localparam integer HALF_SCLK_CYCLES = CLOCK_HZ / 20000000;
    localparam integer TRANSFER_CYCLES = 32 * HALF_SCLK_CYCLES;
    logic avs_write_q;
    logic [3:0] avs_write_address_q;
    logic [31:0] avs_writedata_q;
    logic [3:0] avs_byteenable_q;
    logic avs_read_q;
    logic [3:0] avs_read_address_q;
    logic [31:0] avs_readdata_comb;
    (* preserve, dont_merge *) logic [31:0] avs_readdata_q;
    (* preserve, dont_merge *) logic fifo_reset_q;
    logic fifo_software_clear;
    logic fifo_clear;

    typedef enum logic [1:0] {
        ST_IDLE,
        ST_START,
        ST_TRANSFER
    } state_t;
    state_t state;
    logic adc_din_update_q;
    logic adc_din_value_q;

    logic [15:0] sample_period;
    logic [15:0] period_count;
    logic [7:0] half_count;
    logic serial_half_tick;
    logic serial_finish_pending;
    logic [4:0] falling_edges;
    logic [11:0] tx_shift;
    logic [14:0] rx_frame;
    logic [14:0] completed_frame;
    logic conversion_complete;
    logic [1:0] startup_cycles;
    logic [2:0] discard_count;
    logic [2:0] channel0;
    logic [2:0] channel1;
    logic alternate;
    logic next_select;
    logic [2:0] last_channel;
    logic [11:0] last_sample;
    logic [31:0] sample_counter;
    logic [31:0] overflow_counter;
    logic [31:0] stream_drop_counter;
    logic sample_counter_event;
    logic overflow_counter_event;
    logic stream_drop_counter_event;
    logic [15:0] decimation_factor;
    logic [15:0] decimation_count;
    logic enabled;
    logic overflow_sticky;

    logic [15:0] fifo_q;
    logic [FIFO_AW:0] fifo_used;
    logic fifo_empty;
    logic fifo_full;
    logic fifo_wrreq;
    logic fifo_rdreq;
    logic [15:0] accepted_sample;
    logic statistics_clear;

    assign statistics_clear =
        avs_write_q && avs_byteenable_q[0] &&
        avs_write_address_q == 4'd1 && avs_writedata_q[2];
    assign fifo_software_clear = avs_write_q &&
        avs_write_address_q == 4'd1 && avs_writedata_q[1];
    assign fifo_clear = fifo_reset_q || fifo_software_clear;

    /* Replicate the synchronized HPS reset at the ADC boundary.  Driving the
     * M10K FIFO sclr directly from the global reset controller creates a
     * device-wide 200 MHz path into every RAM address register. */
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n)
            fifo_reset_q <= 1'b1;
        else
            fifo_reset_q <= 1'b0;
    end

    channel_event_counter32 sample_count_accumulator (
        .clk,
        .reset_n,
        .clear(1'b0),
        .increment(sample_counter_event),
        .value(sample_counter)
    );

    channel_event_counter32 overflow_count_accumulator (
        .clk,
        .reset_n,
        .clear(statistics_clear),
        .increment(overflow_counter_event),
        .value(overflow_counter)
    );

    channel_event_counter32 stream_drop_count_accumulator (
        .clk,
        .reset_n,
        .clear(statistics_clear),
        .increment(stream_drop_counter_event),
        .value(stream_drop_counter)
    );

    /* Terminate HPS/Avalon write decode at local input registers. */
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            avs_write_q <= 1'b0;
            avs_write_address_q <= 0;
            avs_writedata_q <= 0;
            avs_byteenable_q <= 0;
            avs_read_q <= 1'b0;
            avs_read_address_q <= 0;
        end else begin
            avs_write_q <= avs_write;
            avs_read_q <= avs_read;
            if (avs_read)
                avs_read_address_q <= avs_address;
            if (avs_write) begin
                avs_write_address_q <= avs_address;
                avs_writedata_q <= avs_writedata;
                avs_byteenable_q <= avs_byteenable;
            end
        end
    end

`ifdef SYNTHESIS
    scfifo #(
        .add_ram_output_register("OFF"),
        .intended_device_family("Cyclone V"),
        .lpm_numwords(FIFO_DEPTH),
        .lpm_showahead("ON"),
        .lpm_type("scfifo"),
        .lpm_width(16),
        .lpm_widthu(FIFO_AW),
        .overflow_checking("ON"),
        .underflow_checking("ON"),
        .use_eab("ON")
    ) sample_fifo (
        .clock(clk),
        .sclr(fifo_clear),
        .data(accepted_sample),
        .wrreq(fifo_wrreq),
        .rdreq(fifo_rdreq),
        .q(fifo_q),
        .empty(fifo_empty),
        .full(fifo_full),
        .usedw(fifo_used[FIFO_AW-1:0]),
        .aclr(1'b0),
        .almost_empty(),
        .almost_full(),
        .eccstatus()
    );
    always_comb fifo_used[FIFO_AW] = fifo_full;
`else
    logic [15:0] fifo_mem [0:FIFO_DEPTH-1];
    logic [FIFO_AW-1:0] fifo_wptr;
    logic [FIFO_AW-1:0] fifo_rptr;
    assign fifo_q = fifo_mem[fifo_rptr];
    assign fifo_empty = (fifo_used == 0);
    assign fifo_full = (fifo_used == FIFO_DEPTH);
    always_ff @(posedge clk) begin
        if (fifo_clear) begin
            fifo_wptr <= 0;
            fifo_rptr <= 0;
            fifo_used <= 0;
        end else begin
            case ({fifo_wrreq && !fifo_full, fifo_rdreq && !fifo_empty})
                2'b10: begin
                    fifo_mem[fifo_wptr] <= accepted_sample;
                    fifo_wptr <= fifo_wptr + 1'b1;
                    fifo_used <= fifo_used + 1'b1;
                end
                2'b01: begin
                    fifo_rptr <= fifo_rptr + 1'b1;
                    fifo_used <= fifo_used - 1'b1;
                end
                2'b11: begin
                    fifo_mem[fifo_wptr] <= accepted_sample;
                    fifo_wptr <= fifo_wptr + 1'b1;
                    fifo_rptr <= fifo_rptr + 1'b1;
                end
                default: begin end
            endcase
        end
    end
`endif

    assign avs_waitrequest = 1'b0;
    /* Register the pop decision at the CSR boundary.  Besides making a
     * one-shot read deterministic with the show-ahead FIFO, this breaks the
     * address-decode -> SCFIFO used-word feedback path at 200 MHz. */
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n)
            fifo_rdreq <= 1'b0;
        else
            fifo_rdreq <= avs_read_q &&
                avs_read_address_q == 4'd4 && !fifo_empty;
    end

    always_comb begin
        case (avs_read_address_q)
            4'd0: avs_readdata_comb = 32'h4144_7932; // "ADy2"
            4'd1: avs_readdata_comb = {
                decimation_factor, 1'b0, channel1, 1'b0, channel0,
                4'd0, alternate, 2'd0, enabled
            };
            4'd2: avs_readdata_comb = {16'd0, sample_period};
            4'd3: avs_readdata_comb = {
                12'd0, (discard_count != 0), overflow_sticky, fifo_full,
                (state != ST_IDLE), 4'd0, next_select, fifo_used
            };
            4'd4: avs_readdata_comb = fifo_empty ? 32'h8000_0000 :
                                 {16'd0, fifo_q};
            4'd5: avs_readdata_comb = sample_counter;
            4'd6: avs_readdata_comb = overflow_counter;
            4'd7: avs_readdata_comb = stream_drop_counter;
            4'd8: avs_readdata_comb = {17'd0, last_channel, last_sample};
            default: avs_readdata_comb = 32'd0;
        endcase
    end

    /* Fixed one-cycle CSR read latency terminates the interconnect locally. */
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n)
            avs_readdata_q <= 0;
        else
            avs_readdata_q <= avs_readdata_comb;
    end
    assign avs_readdata = avs_readdata_q;

    function automatic logic [11:0] make_control(input logic [2:0] ch);
        make_control = {1'b1, 1'b0, 1'b0, ch, 2'b11,
                        1'b0, 1'b0, 1'b0, 1'b1};
    endfunction

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state <= ST_IDLE;
            sample_period <= CLOCK_HZ / 8000;
            period_count <= 0;
            half_count <= 0;
            serial_half_tick <= 1'b0;
            serial_finish_pending <= 1'b0;
            falling_edges <= 0;
            tx_shift <= 12'hfff;
            rx_frame <= 0;
            completed_frame <= 0;
            conversion_complete <= 1'b0;
            startup_cycles <= 0;
            discard_count <= 3;
            channel0 <= 0;
            channel1 <= 1;
            alternate <= 1'b1;
            next_select <= 1'b0;
            last_channel <= 0;
            last_sample <= 0;
            sample_counter_event <= 1'b0;
            overflow_counter_event <= 1'b0;
            stream_drop_counter_event <= 1'b0;
            serial_half_tick <= 1'b0;

            decimation_factor <= 1;
            decimation_count <= 0;
            enabled <= 0;
            overflow_sticky <= 0;
            adc_cs_n <= 1'b1;
            adc_din_update_q <= 1'b0;
            adc_din_value_q <= 1'b1;
            adc_sclk <= 1'b1;
            sample_data <= 0;
            sample_valid <= 0;
            fifo_wrreq <= 0;
            accepted_sample <= 0;
        end else begin
            fifo_wrreq <= 1'b0;
            sample_valid <= 1'b0;
            conversion_complete <= 1'b0;
            sample_counter_event <= 1'b0;
            overflow_counter_event <= 1'b0;
            stream_drop_counter_event <= 1'b0;
            serial_half_tick <= 1'b0;
            adc_din_update_q <= 1'b0;

            if (serial_finish_pending) begin
                adc_cs_n <= 1'b1;
                completed_frame <= rx_frame;
                conversion_complete <= 1'b1;
                state <= ST_IDLE;
                serial_finish_pending <= 1'b0;
            end

            /*
             * Process a completed SPI frame one clock after the serial state
             * machine closes CS.  This isolates the half-SCLK counter and
             * edge decoder from all statistics, FIFO, and stream counters.
             */
            if (conversion_complete) begin
                last_channel <= completed_frame[14:12];
                last_sample <= completed_frame[11:0];
                sample_counter_event <= 1'b1;
                if (startup_cycles < 2)
                    startup_cycles <= startup_cycles + 1'b1;
                if (discard_count != 0) begin
                    discard_count <= discard_count - 1'b1;
                end else if (completed_frame[14:12] == channel0 ||
                             completed_frame[14:12] == channel1) begin
                    accepted_sample <=
                        {1'b0, completed_frame[14:12],
                         completed_frame[11:0]};
                    sample_data <=
                        {1'b0, completed_frame[14:12],
                         completed_frame[11:0]};
                    if (sample_ready)
                        sample_valid <= 1'b1;
                    else
                        stream_drop_counter_event <= 1'b1;
                    if (decimation_count == 0) begin
                        decimation_count <= decimation_factor - 1'b1;
                        if (!fifo_full)
                            fifo_wrreq <= 1'b1;
                        else begin
                            overflow_sticky <= 1'b1;
                            overflow_counter_event <= 1'b1;
                        end
                    end else begin
                        decimation_count <=
                            decimation_count - 1'b1;
                    end
                end
            end

            if (avs_write_q && avs_byteenable_q[0] &&
                avs_write_address_q == 4'd1) begin
                enabled <= avs_writedata_q[0];
                alternate <= avs_writedata_q[3];
                channel0 <= avs_writedata_q[10:8];
                channel1 <= avs_writedata_q[14:12];
                decimation_factor <= avs_writedata_q[31:16] == 0 ?
                                     16'd1 : avs_writedata_q[31:16];
                decimation_count <= avs_writedata_q[31:16] == 0 ?
                                    16'd0 :
                                    avs_writedata_q[31:16] - 1'b1;
                if (!enabled && avs_writedata_q[0]) begin
                    startup_cycles <= 0;
                    discard_count <= 3;
                    next_select <= 0;
                end
                if (avs_writedata_q[2]) begin
                    overflow_sticky <= 0;
                end
            end
            if (avs_write_q && avs_write_address_q == 4'd2)
                if (avs_writedata_q < TRANSFER_CYCLES + 100)
                    sample_period <= TRANSFER_CYCLES + 100;
                else if (avs_writedata_q > 16'hffff)
                    sample_period <= 16'hffff;
                else
                    sample_period <= avs_writedata_q[15:0];

            case (state)
                ST_IDLE: begin
                    adc_cs_n <= 1'b1;
                    adc_sclk <= 1'b1;
                    if (!enabled) begin
                        period_count <= 0;
                    end else if (period_count == 0) begin
                        period_count <= sample_period -
                                        TRANSFER_CYCLES - 1;
                        state <= ST_START;
                    end else begin
                        period_count <= period_count - 1'b1;
                    end
                end

                /*
                 * Start the physical transfer from a registered state.  The
                 * 16-bit sample-period terminal comparator now ends at the
                 * state register instead of the ADC output registers.
                 */
                ST_START: begin
                        adc_cs_n <= 1'b1;
                        adc_sclk <= 1'b1;
                        half_count <= 0;
                        falling_edges <= 0;
                        rx_frame <= 0;
                        /*
                         * The first falling edge transmits the idle/start
                         * level already present on adc_din.  Preload bits
                         * 10..0 for subsequent edges so adc_din is driven
                         * from one fixed shift-register bit rather than a
                         * 12-to-1 variable-index mux.
                         */
                        tx_shift <= ((startup_cycles < 2) ? 12'hfff :
                                     make_control(next_select ?
                                                  channel1 : channel0)) << 1;
                        adc_din_update_q <= 1'b1;
                        adc_din_value_q <= 1'b1;
                        adc_cs_n <= 1'b0;
                        state <= ST_TRANSFER;
                        if (alternate)
                            next_select <= ~next_select;
                end

                ST_TRANSFER: begin
                    /*
                     * Register the divider terminal event before it reaches
                     * the serial-output state machine. The half-period
                     * counter/comparator therefore no longer terminates
                     * directly in the adc_din IO register.
                     */
                    if (!serial_finish_pending) begin
                        if (half_count + 1 >= HALF_SCLK_CYCLES) begin
                            half_count <= 0;
                            serial_half_tick <= 1'b1;
                        end else begin
                            half_count <= half_count + 1'b1;
                        end

                        if (serial_half_tick) begin
                            if (adc_sclk) begin
                                adc_sclk <= 1'b0;
                                falling_edges <= falling_edges + 1'b1;
                            end else begin
                                adc_sclk <= 1'b1;
                                if (falling_edges <= 15) begin
                                    rx_frame <=
                                        {rx_frame[13:0], adc_dout};
                                    adc_din_update_q <= 1'b1;
                                    adc_din_value_q <= tx_shift[11];
                                    tx_shift <=
                                        {tx_shift[10:0], 1'b0};
                                end else begin
                                    serial_finish_pending <= 1'b1;
                                end
                            end
                        end
                    end
                end
            endcase
        end
    end

    /* Keep state decoding away from the physical serial-data output.  The
     * update/value pair is registered one cycle before the IO register; the
     * AD7928 half-SCLK interval is many core clocks, so setup to the next
     * falling edge remains unchanged. */
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n)
            adc_din <= 1'b1;
        else if (adc_din_update_q)
            adc_din <= adc_din_value_q;
    end
endmodule

/*
 * Low-rate statistics counter with a registered carry between two 16-bit
 * halves. ADC events are separated by thousands of accelerator clocks, so
 * the one-clock delayed upper-half carry is exact while avoiding a 32-bit
 * carry path in the 200 MHz domain.
 */
module channel_event_counter32 (
    input  logic        clk,
    input  logic        reset_n,
    input  logic        clear,
    input  logic        increment,
    output logic [31:0] value
);
    logic [15:0] low;
    logic [15:0] high;
    logic carry_pending;

    assign value = {high, low};

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            low <= 0;
            high <= 0;
            carry_pending <= 1'b0;
        end else if (clear) begin
            low <= 0;
            high <= 0;
            carry_pending <= 1'b0;
        end else begin
            carry_pending <= increment && low == 16'hffff;
            if (increment)
                low <= low + 1'b1;
            if (carry_pending)
                high <= high + 1'b1;
        end
    end
endmodule
