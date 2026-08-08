module doomgpu_csr #(
    parameter logic [31:0] FEATURES = 32'h0000_0000,
    parameter logic [31:0] BUILD_ID = 32'h0000_0000
) (
    input  logic        clk,
    input  logic        reset_n,

    input  logic [9:0]  avs_address,
    input  logic        avs_read,
    input  logic        avs_write,
    input  logic [3:0]  avs_byteenable,
    input  logic [31:0] avs_writedata,
    output logic [31:0] avs_readdata,
    output logic        avs_readdatavalid,
    output logic        avs_waitrequest,

    input  logic        engine_busy,
    input  logic        engine_halted,
    input  logic [7:0]  engine_error,
    input  logic        flip_pending,
    input  logic        in_vblank,
    input  logic [31:0] ring_head,
    input  logic [31:0] vblank_count,
    input  logic [31:0] underflow_count,
    input  logic [31:0] completed_fence,
    input  logic [31:0] command_count,
    input  logic [31:0] pixel_count,

    input  logic        fence_event,
    input  logic        vblank_event,
    input  logic        error_event,
    input  logic        underflow_event,

    output logic        run_enable,
    output logic        soft_reset_pulse,
    output logic        clear_error_pulse,
    output logic        doorbell_pulse,
    output logic        config_error_pulse,
    output logic        config_error_latched,
    output logic [31:0] irq_status,
    output logic [31:0] irq_enable,
    output logic        irq,

    output logic [31:0] arena_base,
    output logic [31:0] arena_size,
    output logic [31:0] ring_offset,
    output logic [31:0] ring_size,
    output logic [31:0] ring_tail,
    output logic [31:0] front_offset,
    output logic [31:0] back_offset,
    output logic [31:0] stride,
    output logic [31:0] scan_format,

    output logic        palette_write,
    input  logic        palette_write_ready,
    output logic [7:0]  palette_write_index,
    output logic [7:0]  palette_index,
    output logic [23:0] palette_data,

    output logic        direct_command_valid,
    input  logic        direct_command_ready,
    output logic [31:0] direct_command_data
);
    timeunit 1ns;
    timeprecision 1ps;

    import doomgpu_pkg::*;

    logic [31:0] read_mux;
    logic [31:0] status_word;
    logic [31:0] event_mask;
    logic [31:0] irq_clear_mask;
    logic direct_command_access;
    logic direct_command_full_word;
    logic palette_data_access;
    logic palette_data_full_write;
    logic command_halted;
    logic protected_config_access;
    logic config_write_invalid;

    function automatic logic [31:0] merge_bytes(
        input logic [31:0] previous_value,
        input logic [31:0] write_value,
        input logic [3:0] byte_enable
    );
        logic [31:0] result;
        result = previous_value;
        for (int byte_index = 0; byte_index < 4; byte_index = byte_index + 1) begin
            if (byte_enable[byte_index])
                result[byte_index * 8 +: 8] =
                    write_value[byte_index * 8 +: 8];
        end
        return result;
    endfunction

    always_comb begin
        status_word = 32'h0;
        if (engine_busy)
            status_word = status_word | STATUS_BUSY;
        if (engine_halted || config_error_latched)
            status_word = status_word | STATUS_HALTED;
        if (flip_pending)
            status_word = status_word | STATUS_FLIP_PENDING;
        if (in_vblank)
            status_word = status_word | STATUS_VBLANK;

        event_mask = 32'h0;
        if (fence_event)
            event_mask = event_mask | IRQ_FENCE;
        if (vblank_event)
            event_mask = event_mask | IRQ_VBLANK;
        if (error_event || config_error_pulse)
            event_mask = event_mask | IRQ_ERROR;
        if (underflow_event)
            event_mask = event_mask | IRQ_UNDERFLOW;

        irq_clear_mask = 32'h0;
        if (avs_write && !avs_waitrequest &&
            (avs_address == CSR_WORD_IRQ_STATUS))
            irq_clear_mask = merge_bytes(32'h0, avs_writedata,
                                         avs_byteenable);

        unique case (avs_address)
            CSR_WORD_ID:              read_mux = DOOMGPU_DEVICE_ID;
            CSR_WORD_VERSION:         read_mux = DOOMGPU_ABI_VERSION;
            CSR_WORD_FEATURES:        read_mux = FEATURES;
            CSR_WORD_STATUS:          read_mux = status_word;
            CSR_WORD_CONTROL:         read_mux = run_enable ? CONTROL_RUN : 32'h0;
            CSR_WORD_IRQ_STATUS:      read_mux = irq_status;
            CSR_WORD_IRQ_ENABLE:      read_mux = irq_enable;
            CSR_WORD_ERROR:           read_mux =
                (engine_error != ERR_NONE) ? {24'h0, engine_error} :
                (config_error_latched ? {24'h0, ERR_RING_STATE} : 32'h0);
            CSR_WORD_ARENA_BASE:      read_mux = arena_base;
            CSR_WORD_ARENA_SIZE:      read_mux = arena_size;
            CSR_WORD_RING_OFFSET:     read_mux = ring_offset;
            CSR_WORD_RING_SIZE:       read_mux = ring_size;
            CSR_WORD_RING_TAIL:       read_mux = ring_tail;
            CSR_WORD_RING_HEAD:       read_mux = ring_head;
            CSR_WORD_FRONT_OFFSET:    read_mux = front_offset;
            CSR_WORD_BACK_OFFSET:     read_mux = back_offset;
            CSR_WORD_STRIDE:          read_mux = stride;
            CSR_WORD_SCAN_FORMAT:     read_mux = scan_format;
            CSR_WORD_VBLANK_COUNT:    read_mux = vblank_count;
            CSR_WORD_UNDERFLOW_COUNT: read_mux = underflow_count;
            CSR_WORD_COMPLETED_FENCE: read_mux = completed_fence;
            CSR_WORD_COMMAND_COUNT:   read_mux = command_count;
            CSR_WORD_PIXEL_COUNT:     read_mux = pixel_count;
            CSR_WORD_BUILD_ID:        read_mux = BUILD_ID;
            CSR_WORD_PALETTE_INDEX:   read_mux = {24'h0, palette_index};
            CSR_WORD_PALETTE_DATA:    read_mux = {8'h0, palette_data};
            default:                  read_mux = 32'h0;
        endcase
    end

    assign direct_command_access = avs_write &&
                                   (avs_address == CSR_WORD_DIRECT_CMD);
    assign direct_command_full_word = &avs_byteenable;
    assign palette_data_access = avs_write &&
                                 (avs_address == CSR_WORD_PALETTE_DATA);
    assign palette_data_full_write = &avs_byteenable[2:0];
    assign command_halted = engine_halted || config_error_latched;
    assign avs_waitrequest =
        (direct_command_access &&
         (!reset_n ||
          (direct_command_full_word && run_enable && !command_halted &&
           !direct_command_ready))) ||
        (palette_data_access && palette_data_full_write &&
         (!reset_n || !palette_write_ready));
    assign direct_command_valid = reset_n && direct_command_access &&
                                  direct_command_full_word && run_enable &&
                                  !command_halted;
    assign direct_command_data = avs_writedata;
    assign protected_config_access =
        (avs_address == CSR_WORD_ARENA_BASE) ||
        (avs_address == CSR_WORD_ARENA_SIZE) ||
        (avs_address == CSR_WORD_RING_OFFSET) ||
        (avs_address == CSR_WORD_RING_SIZE) ||
        (avs_address == CSR_WORD_FRONT_OFFSET) ||
        (avs_address == CSR_WORD_BACK_OFFSET) ||
        (avs_address == CSR_WORD_STRIDE) ||
        (avs_address == CSR_WORD_SCAN_FORMAT);
    assign config_write_invalid = avs_write && !avs_waitrequest &&
        ((protected_config_access && (run_enable || engine_busy)) ||
         ((avs_address == CSR_WORD_RING_TAIL) &&
          !direct_command_full_word) ||
         ((avs_address == CSR_WORD_PALETTE_DATA) &&
          !palette_data_full_write) ||
         ((avs_address == CSR_WORD_DIRECT_CMD) &&
          (!direct_command_full_word || !run_enable || command_halted)) ||
         ((avs_address == CSR_WORD_CONTROL) && avs_byteenable[0] &&
          avs_writedata[0] && command_halted));
    assign irq = |(irq_status & irq_enable &
                   (IRQ_FENCE | IRQ_VBLANK | IRQ_ERROR | IRQ_UNDERFLOW));

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            avs_readdata <= 32'h0;
            avs_readdatavalid <= 1'b0;
            run_enable <= 1'b0;
            soft_reset_pulse <= 1'b0;
            clear_error_pulse <= 1'b0;
            doorbell_pulse <= 1'b0;
            config_error_pulse <= 1'b0;
            config_error_latched <= 1'b0;
            irq_status <= 32'h0;
            irq_enable <= 32'h0;
            arena_base <= 32'h0;
            arena_size <= 32'h0;
            ring_offset <= 32'h0;
            ring_size <= 32'h0;
            ring_tail <= 32'h0;
            front_offset <= 32'h0;
            back_offset <= 32'h0;
            stride <= DOOMGPU_FRAME_WIDTH;
            scan_format <= 32'h0;
            palette_write <= 1'b0;
            palette_write_index <= 8'h0;
            palette_index <= 8'h0;
            palette_data <= 24'h0;
        end else begin
            avs_readdatavalid <= avs_read && !avs_waitrequest;
            if (avs_read && !avs_waitrequest)
                avs_readdata <= read_mux;

            soft_reset_pulse <= 1'b0;
            clear_error_pulse <= 1'b0;
            doorbell_pulse <= 1'b0;
            config_error_pulse <= config_write_invalid;
            palette_write <= 1'b0;

            irq_status <= (irq_status & ~irq_clear_mask) | event_mask;

            if (config_write_invalid) begin
                config_error_latched <= 1'b1;
                run_enable <= 1'b0;
            end

            if (avs_write && !avs_waitrequest) begin
                unique case (avs_address)
                    CSR_WORD_CONTROL: begin
                        if (avs_byteenable[0]) begin
                            if (avs_writedata[0] && command_halted)
                                run_enable <= 1'b0;
                            else
                                run_enable <= avs_writedata[0];
                            soft_reset_pulse <= avs_writedata[1];
                            clear_error_pulse <= avs_writedata[2];
                            doorbell_pulse <= avs_writedata[3];
                            if (avs_writedata[1]) begin
                                run_enable <= 1'b0;
                                irq_status <= event_mask;
                            end
                            if ((avs_writedata[1] || avs_writedata[2]) &&
                                !config_write_invalid)
                                config_error_latched <= 1'b0;
                        end
                    end
                    CSR_WORD_IRQ_ENABLE:
                        irq_enable <= merge_bytes(irq_enable,
                                                  avs_writedata,
                                                  avs_byteenable) & 32'hf;
                    CSR_WORD_ARENA_BASE: begin
                        if (!run_enable && !engine_busy)
                            arena_base <= merge_bytes(arena_base,
                                                      avs_writedata,
                                                      avs_byteenable);
                        else
                            config_error_pulse <= 1'b1;
                    end
                    CSR_WORD_ARENA_SIZE: begin
                        if (!run_enable && !engine_busy)
                            arena_size <= merge_bytes(arena_size,
                                                      avs_writedata,
                                                      avs_byteenable);
                        else
                            config_error_pulse <= 1'b1;
                    end
                    CSR_WORD_RING_OFFSET: begin
                        if (!run_enable && !engine_busy)
                            ring_offset <= merge_bytes(ring_offset,
                                                       avs_writedata,
                                                       avs_byteenable);
                        else
                            config_error_pulse <= 1'b1;
                    end
                    CSR_WORD_RING_SIZE: begin
                        if (!run_enable && !engine_busy)
                            ring_size <= merge_bytes(ring_size,
                                                     avs_writedata,
                                                     avs_byteenable);
                        else
                            config_error_pulse <= 1'b1;
                    end
                    CSR_WORD_RING_TAIL: begin
                        if (direct_command_full_word)
                            ring_tail <= avs_writedata;
                        else
                            config_error_pulse <= 1'b1;
                    end
                    CSR_WORD_FRONT_OFFSET: begin
                        if (!run_enable && !engine_busy)
                            front_offset <= merge_bytes(front_offset,
                                                        avs_writedata,
                                                        avs_byteenable);
                        else
                            config_error_pulse <= 1'b1;
                    end
                    CSR_WORD_BACK_OFFSET: begin
                        if (!run_enable && !engine_busy)
                            back_offset <= merge_bytes(back_offset,
                                                       avs_writedata,
                                                       avs_byteenable);
                        else
                            config_error_pulse <= 1'b1;
                    end
                    CSR_WORD_STRIDE: begin
                        if (!run_enable && !engine_busy)
                            stride <= merge_bytes(stride,
                                                  avs_writedata,
                                                  avs_byteenable);
                        else
                            config_error_pulse <= 1'b1;
                    end
                    CSR_WORD_SCAN_FORMAT: begin
                        if (!run_enable && !engine_busy)
                            scan_format <= merge_bytes(scan_format,
                                                       avs_writedata,
                                                       avs_byteenable);
                        else
                            config_error_pulse <= 1'b1;
                    end
                    CSR_WORD_PALETTE_INDEX:
                        if (avs_byteenable[0])
                            palette_index <= avs_writedata[7:0];
                    CSR_WORD_PALETTE_DATA: begin
                        if (palette_data_full_write) begin
                            palette_write_index <= palette_index;
                            palette_data <= avs_writedata[23:0];
                            palette_write <= 1'b1;
                            palette_index <= palette_index + 1'b1;
                        end else begin
                            config_error_pulse <= 1'b1;
                        end
                    end
                    CSR_WORD_DIRECT_CMD: begin
                        if (!direct_command_full_word)
                            config_error_pulse <= 1'b1;
                    end
                    default: begin
                    end
                endcase
            end
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge clk) begin
        if (reset_n) begin
            assert (!direct_command_valid ||
                    (direct_command_access && direct_command_full_word))
                else $fatal(1, "direct command valid lacked a full write");
            assert (!(direct_command_valid && !direct_command_ready) ||
                    avs_waitrequest)
                else $fatal(1, "stalled direct command did not backpressure Avalon");
            assert ((irq_status & ~32'hf) == 32'h0)
                else $fatal(1, "undefined IRQ status bit became set");
        end
    end
`endif
endmodule
