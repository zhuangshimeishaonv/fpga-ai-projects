module doomgpu_platform_component #(
    parameter logic [31:0] BUILD_ID = 32'h444f_4f4d
) (
    input  logic         gpu_clk,
    input  logic         gpu_reset_n,
    input  logic         pixel_clk,
    input  logic         pixel_reset_n,

    input  logic [9:0]   avs_csr_address,
    input  logic         avs_csr_read,
    input  logic         avs_csr_write,
    input  logic [3:0]   avs_csr_byteenable,
    input  logic [31:0]  avs_csr_writedata,
    output logic [31:0]  avs_csr_readdata,
    output logic         avs_csr_readdatavalid,
    output logic         avs_csr_waitrequest,

    output logic [31:0]  avm_ddr_address,
    output logic         avm_ddr_read,
    output logic         avm_ddr_write,
    output logic [7:0]   avm_ddr_burstcount,
    output logic [15:0]  avm_ddr_byteenable,
    output logic [127:0] avm_ddr_writedata,
    input  logic         avm_ddr_waitrequest,
    input  logic [127:0] avm_ddr_readdata,
    input  logic         avm_ddr_readdatavalid,

    output logic         irq,

    output logic [7:0]   vga_r,
    output logic [7:0]   vga_g,
    output logic [7:0]   vga_b,
    output logic         vga_hsync,
    output logic         vga_vsync,
    output logic         vga_blank_n,
    output logic         vga_sync_n
);
    timeunit 1ns;
    timeprecision 1ps;

    import doomgpu_pkg::*;

    localparam logic [31:0] PRODUCTION_FEATURES =
        FEATURE_CLEAR |
        FEATURE_FILL_RECT |
        FEATURE_COPY_RECT |
        FEATURE_FENCE |
        FEATURE_DRAW_COLUMN |
        FEATURE_TRANSLATED_COLUMN |
        FEATURE_FUZZ_COLUMN |
        FEATURE_DRAW_SPAN |
        FEATURE_PALETTE |
        FEATURE_IRQ |
        FEATURE_DDR_DMA |
        FEATURE_DIRECT_COMMAND;
    localparam logic [31:0] FRAME_BYTES = 32'd64_000;

    typedef enum logic [1:0] {
        ENGINE_NONE,
        ENGINE_BASIC,
        ENGINE_DOOM
    } active_engine_t;

    active_engine_t active_engine;

    logic run_enable;
    logic soft_reset_pulse;
    logic clear_error_pulse;
    logic doorbell_pulse;
    logic config_error_pulse;
    logic config_error_latched;
    logic [31:0] irq_status;
    logic [31:0] irq_enable;
    logic [31:0] arena_base;
    logic [31:0] arena_size;
    logic [31:0] ring_offset;
    logic [31:0] ring_size;
    logic [31:0] ring_tail;
    logic [31:0] front_offset;
    logic [31:0] back_offset;
    logic [31:0] stride;
    logic [31:0] scan_format;
    logic palette_write;
    logic palette_write_ready;
    logic [7:0] palette_write_index;
    logic [7:0] palette_index;
    logic [23:0] palette_data;
    logic direct_command_valid;
    logic direct_command_ready;
    logic [31:0] direct_command_data;

    logic [31:0] completed_fence;
    logic [31:0] command_count;
    logic [31:0] pixel_count;
    logic [31:0] vblank_count;
    logic [31:0] underflow_count;
    logic fence_event;
    logic vblank_event;
    logic error_event;
    logic underflow_event;
    logic engine_busy;
    logic engine_halted;
    logic [7:0] engine_error;
    logic in_vblank;

    logic [31:0] command_fifo_data;
    logic command_fifo_valid;
    logic command_fifo_ready;
    logic [6:0] command_fifo_level;
    logic [511:0] assembled_command;
    logic assembled_command_valid;
    logic assembled_command_ready;
    logic [4:0] partial_word_count;
    logic pipeline_clear;

    logic raster_command_valid;
    logic raster_command_ready;
    logic raster_pixel_valid;
    logic raster_pixel_ready;
    logic [15:0] raster_pixel_address;
    logic [7:0] raster_pixel_data;
    logic raster_pixel_buffer_select;
    logic raster_completion_valid;
    logic raster_completion_ready;
    logic [31:0] raster_completion_fence;
    logic [31:0] raster_completion_pixels;
    logic [7:0] raster_completion_error;
    logic raster_completion_irq;
    logic raster_busy;
    logic raster_halted;

    logic doom_command_valid;
    logic doom_command_ready;
    logic doom_mem_req_valid;
    logic doom_mem_req_ready;
    logic doom_mem_req_write;
    logic [31:0] doom_mem_req_offset;
    logic [7:0] doom_mem_req_wdata;
    logic doom_mem_rsp_valid;
    logic [7:0] doom_mem_rsp_data;
    logic doom_mem_rsp_error;
    logic doom_completion_valid;
    logic doom_completion_ready;
    logic [31:0] doom_completion_fence;
    logic [31:0] doom_completion_pixels;
    logic [7:0] doom_completion_error;
    logic doom_completion_irq;
    logic doom_busy;
    logic doom_halted;

    logic bridge_req_valid;
    logic bridge_req_ready;
    logic bridge_req_write;
    logic [31:0] bridge_req_offset;
    logic [7:0] bridge_req_wdata;
    logic bridge_rsp_valid;
    logic [7:0] bridge_rsp_data;
    logic bridge_rsp_error;
    logic [7:0] bridge_rsp_bounds_flags;
    logic request_fire;
    logic response_fire;
    logic basic_request_inflight;
    logic inflight_write;
    logic [31:0] inflight_offset;
    logic [31:0] inflight_front_offset;
    logic [7:0] inflight_wdata;
    logic transport_error_pulse;
    logic transport_halted;

    logic selected_completion_valid;
    logic [31:0] selected_completion_fence;
    logic [31:0] selected_completion_pixels;
    logic [7:0] selected_completion_error;
    logic selected_completion_irq;
    logic completion_fire;
    logic command_is_doom;
    logic [31:0] assembled_opcode_word;
    logic dispatch_fire;

    logic cache_write_valid;
    logic [15:0] cache_write_address;
    logic [7:0] cache_write_data;
    logic cache_read_request_valid;
    logic [15:0] cache_read_request_address;
    logic cache_read_response_valid;
    logic [7:0] cache_read_response_data;
    logic [32:0] inflight_front_end;

    logic [31:0] palette_fifo_wr_data;
    logic palette_fifo_rd_valid;
    logic palette_fifo_rd_ready;
    logic [31:0] palette_fifo_rd_data;

    logic [9:0] scan_x;
    logic [9:0] scan_y;
    logic frame_start_pixel;
    logic vblank_pixel;
    logic scanout_underflow_pixel;
    logic underflow_seen_frame;
    logic vblank_toggle_pixel;
    logic underflow_toggle_pixel;
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    (* async_reg = "true" *) logic vblank_toggle_sync1;
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    (* async_reg = "true" *) logic vblank_toggle_sync2;
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    (* async_reg = "true" *) logic underflow_toggle_sync1;
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    (* async_reg = "true" *) logic underflow_toggle_sync2;
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    (* async_reg = "true" *) logic in_vblank_sync1;
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    (* async_reg = "true" *) logic in_vblank_sync2;
    logic vblank_toggle_seen;
    logic underflow_toggle_seen;
    logic [23:0] dma_wait_cycles;
    logic [31:0] dma_debug_word;

    doomgpu_csr #(
        .FEATURES(PRODUCTION_FEATURES),
        .BUILD_ID(BUILD_ID)
    ) csr (
        .clk(gpu_clk),
        .reset_n(gpu_reset_n),
        .avs_address(avs_csr_address),
        .avs_read(avs_csr_read),
        .avs_write(avs_csr_write),
        .avs_byteenable(avs_csr_byteenable),
        .avs_writedata(avs_csr_writedata),
        .avs_readdata(avs_csr_readdata),
        .avs_readdatavalid(avs_csr_readdatavalid),
        .avs_waitrequest(avs_csr_waitrequest),
        .engine_busy,
        .engine_halted,
        .engine_error,
        .flip_pending(1'b0),
        .in_vblank,
        /* Direct-command mode reuses the otherwise inactive ring head as a
         * live, read-only DMA handshake diagnostic register. */
        .ring_head(dma_debug_word),
        .vblank_count,
        .underflow_count,
        .completed_fence,
        .command_count,
        .pixel_count,
        .fence_event,
        .vblank_event,
        .error_event,
        .underflow_event,
        .run_enable,
        .soft_reset_pulse,
        .clear_error_pulse,
        .doorbell_pulse,
        .config_error_pulse,
        .config_error_latched,
        .irq_status,
        .irq_enable,
        .irq,
        .arena_base,
        .arena_size,
        .ring_offset,
        .ring_size,
        .ring_tail,
        .front_offset,
        .back_offset,
        .stride,
        .scan_format,
        .palette_write,
        .palette_write_ready,
        .palette_write_index,
        .palette_index,
        .palette_data,
        .direct_command_valid,
        .direct_command_ready,
        .direct_command_data
    );

    assign pipeline_clear = soft_reset_pulse | transport_error_pulse;

    doomgpu_fifo #(
        .WIDTH(32),
        .DEPTH(64)
    ) command_fifo (
        .clk(gpu_clk),
        .reset_n(gpu_reset_n),
        .clear(pipeline_clear),
        .in_valid(direct_command_valid),
        .in_ready(direct_command_ready),
        .in_data(direct_command_data),
        .out_valid(command_fifo_valid),
        .out_ready(command_fifo_ready),
        .out_data(command_fifo_data),
        .level(command_fifo_level)
    );

    doomgpu_cmd_assembler command_assembler (
        .clk(gpu_clk),
        .reset_n(gpu_reset_n),
        .clear(pipeline_clear),
        .word_valid(command_fifo_valid),
        .word_ready(command_fifo_ready),
        .word_data(command_fifo_data),
        .command_valid(assembled_command_valid),
        .command_ready(assembled_command_ready),
        .command_data(assembled_command),
        .partial_word_count
    );

    // Quartus Lite does not accept a part-select directly on a function call.
    assign assembled_opcode_word = cmd_word(assembled_command, 0);
    assign command_is_doom =
        (assembled_opcode_word[7:0] == OP_COPY_RECT) ||
        (assembled_opcode_word[7:0] == OP_DRAW_COLUMN) ||
        (assembled_opcode_word[7:0] == OP_DRAW_COLUMN_TRANSLATED) ||
        (assembled_opcode_word[7:0] == OP_DRAW_COLUMN_FUZZ) ||
        (assembled_opcode_word[7:0] == OP_DRAW_SPAN);
    assign raster_command_valid = assembled_command_valid && run_enable &&
                                  !engine_halted &&
                                  (active_engine == ENGINE_NONE) &&
                                  !command_is_doom;
    assign doom_command_valid = assembled_command_valid && run_enable &&
                                !engine_halted &&
                                (active_engine == ENGINE_NONE) &&
                                command_is_doom;
    assign assembled_command_ready =
        run_enable && !engine_halted && (active_engine == ENGINE_NONE) &&
        (command_is_doom ? doom_command_ready : raster_command_ready);
    assign dispatch_fire = assembled_command_valid && assembled_command_ready;

    doomgpu_raster_core basic_engine (
        .clk(gpu_clk),
        .reset_n(gpu_reset_n),
        .clear(pipeline_clear),
        .command_valid(raster_command_valid),
        .command_ready(raster_command_ready),
        .command_data(assembled_command),
        .pixel_valid(raster_pixel_valid),
        .pixel_ready(raster_pixel_ready),
        .pixel_address(raster_pixel_address),
        .pixel_data(raster_pixel_data),
        .pixel_buffer_select(raster_pixel_buffer_select),
        .completion_valid(raster_completion_valid),
        .completion_ready(raster_completion_ready),
        .completion_fence(raster_completion_fence),
        .completion_pixels(raster_completion_pixels),
        .completion_error(raster_completion_error),
        .completion_irq(raster_completion_irq),
        .busy(raster_busy),
        .halted(raster_halted)
    );

    doomgpu_doom_ops doom_engine (
        .clk(gpu_clk),
        .reset_n(gpu_reset_n),
        .clear(pipeline_clear),
        .command_valid(doom_command_valid),
        .command_ready(doom_command_ready),
        .command_data(assembled_command),
        .arena_size,
        .front_offset,
        .back_offset,
        .stride,
        .mem_req_valid(doom_mem_req_valid),
        .mem_req_ready(doom_mem_req_ready),
        .mem_req_write(doom_mem_req_write),
        .mem_req_offset(doom_mem_req_offset),
        .mem_req_wdata(doom_mem_req_wdata),
        .mem_rsp_valid(doom_mem_rsp_valid),
        .mem_rsp_data(doom_mem_rsp_data),
        .mem_rsp_error(doom_mem_rsp_error),
        .completion_valid(doom_completion_valid),
        .completion_ready(doom_completion_ready),
        .completion_fence(doom_completion_fence),
        .completion_pixels(doom_completion_pixels),
        .completion_error(doom_completion_error),
        .completion_irq(doom_completion_irq),
        .busy(doom_busy),
        .halted(doom_halted)
    );

    always_comb begin
        bridge_req_valid = 1'b0;
        bridge_req_write = 1'b0;
        bridge_req_offset = 32'h0;
        bridge_req_wdata = 8'h0;
        doom_mem_req_ready = 1'b0;
        raster_pixel_ready = 1'b0;

        if (active_engine == ENGINE_DOOM) begin
            bridge_req_valid = doom_mem_req_valid;
            bridge_req_write = doom_mem_req_write;
            bridge_req_offset = doom_mem_req_offset;
            bridge_req_wdata = doom_mem_req_wdata;
            doom_mem_req_ready = bridge_req_ready;
        end else if (active_engine == ENGINE_BASIC) begin
            bridge_req_valid = raster_pixel_valid &&
                               !basic_request_inflight;
            bridge_req_write = 1'b1;
            bridge_req_offset =
                (raster_pixel_buffer_select ? back_offset : front_offset) +
                {16'h0000, raster_pixel_address};
            bridge_req_wdata = raster_pixel_data;
            raster_pixel_ready = basic_request_inflight &&
                                 bridge_rsp_valid && !bridge_rsp_error;
        end
    end

    doomgpu_byte_avalon_bridge #(
        .REQUEST_ADDRESS_IS_OFFSET(1'b1),
        .ENFORCE_4K_BOUNDARY(1'b1),
        .CHECK_AVM_READ_RESPONSE(1'b0)
    ) ddr_byte_bridge (
        .clk(gpu_clk),
        .reset_n(gpu_reset_n),
        .arena_base,
        .arena_size,
        .byte_request_valid(bridge_req_valid),
        .byte_request_ready(bridge_req_ready),
        .byte_request_write(bridge_req_write),
        .byte_request_address(bridge_req_offset),
        .byte_request_wdata(bridge_req_wdata),
        .byte_response_valid(bridge_rsp_valid),
        .byte_response_ready(1'b1),
        .byte_response_rdata(bridge_rsp_data),
        .byte_response_error(bridge_rsp_error),
        .byte_response_bounds_flags(bridge_rsp_bounds_flags),
        .avm_address(avm_ddr_address),
        .avm_read(avm_ddr_read),
        .avm_write(avm_ddr_write),
        .avm_burstcount(avm_ddr_burstcount),
        .avm_byteenable(avm_ddr_byteenable),
        .avm_writedata(avm_ddr_writedata),
        .avm_waitrequest(avm_ddr_waitrequest),
        .avm_readdata(avm_ddr_readdata),
        .avm_readdatavalid(avm_ddr_readdatavalid),
        .avm_response(2'b00)
    );

    assign request_fire = bridge_req_valid && bridge_req_ready;
    assign response_fire = bridge_rsp_valid;
    assign doom_mem_rsp_valid = (active_engine == ENGINE_DOOM) &&
                                bridge_rsp_valid;
    assign doom_mem_rsp_data = bridge_rsp_data;
    assign doom_mem_rsp_error = bridge_rsp_error;
    assign transport_error_pulse =
        (active_engine == ENGINE_BASIC) && bridge_rsp_valid &&
        bridge_rsp_error;

    assign dma_debug_word = {
        dma_wait_cycles,
        (active_engine != ENGINE_NONE),
        bridge_rsp_valid,
        bridge_req_ready,
        bridge_req_valid,
        avm_ddr_readdatavalid,
        avm_ddr_write,
        avm_ddr_read,
        avm_ddr_waitrequest
    };

    always_ff @(posedge gpu_clk or negedge gpu_reset_n) begin
        if (!gpu_reset_n)
            dma_wait_cycles <= 24'd0;
        else if (pipeline_clear)
            dma_wait_cycles <= 24'd0;
        else if ((avm_ddr_read || avm_ddr_write) &&
                 avm_ddr_waitrequest && !(&dma_wait_cycles))
            dma_wait_cycles <= dma_wait_cycles + 24'd1;
    end

    always_ff @(posedge gpu_clk or negedge gpu_reset_n) begin
        if (!gpu_reset_n) begin
            basic_request_inflight <= 1'b0;
            inflight_write <= 1'b0;
            inflight_offset <= 32'h0;
            inflight_front_offset <= 32'h0;
            inflight_wdata <= 8'h0;
            transport_halted <= 1'b0;
        end else begin
            if (soft_reset_pulse)
                transport_halted <= 1'b0;
            else if (transport_error_pulse)
                transport_halted <= 1'b1;

            if (pipeline_clear)
                basic_request_inflight <= 1'b0;
            else begin
                if (request_fire && (active_engine == ENGINE_BASIC))
                    basic_request_inflight <= 1'b1;
                if (response_fire && (active_engine == ENGINE_BASIC))
                    basic_request_inflight <= 1'b0;
            end

            if (request_fire) begin
                inflight_write <= bridge_req_write;
                inflight_offset <= bridge_req_offset;
                inflight_front_offset <= front_offset;
                inflight_wdata <= bridge_req_wdata;
            end
        end
    end

    assign selected_completion_valid =
        (active_engine == ENGINE_BASIC) ? raster_completion_valid :
        (active_engine == ENGINE_DOOM) ? doom_completion_valid : 1'b0;
    assign selected_completion_fence =
        (active_engine == ENGINE_BASIC) ? raster_completion_fence :
        doom_completion_fence;
    assign selected_completion_pixels =
        (active_engine == ENGINE_BASIC) ? raster_completion_pixels :
        doom_completion_pixels;
    assign selected_completion_error =
        (active_engine == ENGINE_BASIC) ? raster_completion_error :
        doom_completion_error;
    assign selected_completion_irq =
        (active_engine == ENGINE_BASIC) ? raster_completion_irq :
        doom_completion_irq;
    assign raster_completion_ready = (active_engine == ENGINE_BASIC);
    assign doom_completion_ready = (active_engine == ENGINE_DOOM);
    assign completion_fire = selected_completion_valid;

    assign engine_halted = raster_halted || doom_halted || transport_halted;
    assign engine_error = transport_halted ? ERR_DMA_BOUNDS :
                          (raster_completion_error != ERR_NONE) ?
                              raster_completion_error :
                          (doom_completion_error != ERR_NONE) ?
                              doom_completion_error : ERR_NONE;
    assign engine_busy = (active_engine != ENGINE_NONE) ||
                         (command_fifo_level != 0) ||
                         assembled_command_valid ||
                         (partial_word_count != 0);
    assign fence_event = completion_fire &&
                         (selected_completion_error == ERR_NONE) &&
                         selected_completion_irq;
    assign error_event = transport_error_pulse ||
                         (completion_fire &&
                          (selected_completion_error != ERR_NONE));

    always_ff @(posedge gpu_clk or negedge gpu_reset_n) begin
        if (!gpu_reset_n) begin
            active_engine <= ENGINE_NONE;
            completed_fence <= 32'h0;
            command_count <= 32'h0;
            pixel_count <= 32'h0;
        end else if (soft_reset_pulse) begin
            active_engine <= ENGINE_NONE;
            completed_fence <= 32'h0;
            command_count <= 32'h0;
            pixel_count <= 32'h0;
        end else begin
            if (transport_error_pulse)
                active_engine <= ENGINE_NONE;
            else if (completion_fire)
                active_engine <= ENGINE_NONE;
            else if (dispatch_fire)
                active_engine <= command_is_doom ? ENGINE_DOOM : ENGINE_BASIC;

            if (completion_fire) begin
                completed_fence <= selected_completion_fence;
                command_count <= command_count + 1'b1;
                pixel_count <= pixel_count + selected_completion_pixels;
            end
        end
    end

    assign inflight_front_end = {1'b0, inflight_front_offset} +
                                {1'b0, FRAME_BYTES};
    assign cache_write_valid = bridge_rsp_valid && !bridge_rsp_error &&
                               inflight_write &&
                               (inflight_offset >= inflight_front_offset) &&
                               !inflight_front_end[32] &&
                               ({1'b0, inflight_offset} <
                                inflight_front_end);
    assign cache_write_address = inflight_offset[15:0] -
                                 inflight_front_offset[15:0];
    assign cache_write_data = inflight_wdata;

    doomgpu_framebuffer_cache framebuffer_cache (
        .write_clk(gpu_clk),
        .write_valid(cache_write_valid),
        .write_address(cache_write_address),
        .write_data(cache_write_data),
        .read_clk(pixel_clk),
        .read_reset_n(pixel_reset_n),
        .read_request_valid(cache_read_request_valid),
        .read_request_address(cache_read_request_address),
        .read_response_valid(cache_read_response_valid),
        .read_response_data(cache_read_response_data)
    );

    assign palette_fifo_wr_data = {palette_write_index, palette_data};
    doomgpu_async_fifo #(
        .WIDTH(32),
        .DEPTH(32)
    ) palette_cdc_fifo (
        .wr_clk(gpu_clk),
        .wr_reset_n(gpu_reset_n),
        .wr_valid(palette_write),
        .wr_ready(palette_write_ready),
        .wr_data(palette_fifo_wr_data),
        .rd_clk(pixel_clk),
        .rd_reset_n(pixel_reset_n),
        .rd_valid(palette_fifo_rd_valid),
        .rd_ready(palette_fifo_rd_ready),
        .rd_data(palette_fifo_rd_data)
    );
    assign palette_fifo_rd_ready = palette_fifo_rd_valid;

    doomgpu_vga_scanout #(
        .SOURCE_LATENCY(1)
    ) scanout (
        .pixel_clk,
        .reset_n(pixel_reset_n),
        .source_request_valid(cache_read_request_valid),
        .source_request_x(),
        .source_request_y(),
        .source_request_address(cache_read_request_address),
        .source_response_valid(cache_read_response_valid),
        .source_response_index(cache_read_response_data),
        .palette_write_valid(palette_fifo_rd_valid),
        .palette_write_index(palette_fifo_rd_data[31:24]),
        .palette_write_rgb(palette_fifo_rd_data[23:0]),
        .vga_r,
        .vga_g,
        .vga_b,
        .vga_hsync,
        .vga_vsync,
        .vga_blank_n,
        .vga_sync_n,
        .vga_active(),
        .scan_x,
        .scan_y,
        .frame_start_pulse(frame_start_pixel),
        .vblank_pulse(vblank_pixel),
        .scanout_underflow(scanout_underflow_pixel)
    );

    // Convert low-rate pixel-domain events to toggles before synchronizing
    // them into the CSR clock domain.  Underflow is reported once per frame,
    // not once per missing pixel, so an event cannot outrun the synchronizer.
    always_ff @(posedge pixel_clk or negedge pixel_reset_n) begin
        if (!pixel_reset_n) begin
            vblank_toggle_pixel <= 1'b0;
            underflow_toggle_pixel <= 1'b0;
            underflow_seen_frame <= 1'b0;
        end else begin
            if (frame_start_pixel)
                underflow_seen_frame <= 1'b0;
            if (vblank_pixel)
                vblank_toggle_pixel <= ~vblank_toggle_pixel;
            if (scanout_underflow_pixel && !underflow_seen_frame) begin
                underflow_seen_frame <= 1'b1;
                underflow_toggle_pixel <= ~underflow_toggle_pixel;
            end
        end
    end

    always_ff @(posedge gpu_clk or negedge gpu_reset_n) begin
        if (!gpu_reset_n) begin
            vblank_toggle_sync1 <= 1'b0;
            vblank_toggle_sync2 <= 1'b0;
            underflow_toggle_sync1 <= 1'b0;
            underflow_toggle_sync2 <= 1'b0;
            in_vblank_sync1 <= 1'b0;
            in_vblank_sync2 <= 1'b0;
            vblank_toggle_seen <= 1'b0;
            underflow_toggle_seen <= 1'b0;
            vblank_count <= 32'h0;
            underflow_count <= 32'h0;
        end else begin
            vblank_toggle_sync1 <= vblank_toggle_pixel;
            vblank_toggle_sync2 <= vblank_toggle_sync1;
            underflow_toggle_sync1 <= underflow_toggle_pixel;
            underflow_toggle_sync2 <= underflow_toggle_sync1;
            in_vblank_sync1 <= (scan_y >= 10'd480);
            in_vblank_sync2 <= in_vblank_sync1;
            vblank_toggle_seen <= vblank_toggle_sync2;
            underflow_toggle_seen <= underflow_toggle_sync2;

            if (soft_reset_pulse) begin
                vblank_count <= 32'h0;
                underflow_count <= 32'h0;
            end else begin
                if (vblank_event)
                    vblank_count <= vblank_count + 1'b1;
                if (underflow_event)
                    underflow_count <= underflow_count + 1'b1;
            end
        end
    end

    assign vblank_event = vblank_toggle_sync2 ^ vblank_toggle_seen;
    assign underflow_event = underflow_toggle_sync2 ^
                             underflow_toggle_seen;
    assign in_vblank = in_vblank_sync2;

    // Keep currently unused ring/doorbell outputs intentional.  The production
    // ABI advertises only DIRECT_COMMAND and never claims a DDR command ring.
    logic [31:0] unused_control_plane;
    assign unused_control_plane = ring_offset ^ ring_size ^ ring_tail ^
                                  scan_format ^ irq_status ^ irq_enable ^
                                  {29'h0, doorbell_pulse,
                                   clear_error_pulse,
                                   config_error_pulse} ^
                                  {24'h0, bridge_rsp_bounds_flags};

`ifndef SYNTHESIS
    always_ff @(posedge gpu_clk) begin
        if (gpu_reset_n) begin
            assert (!(raster_command_valid && doom_command_valid))
                else $fatal(1, "both command engines selected");
            assert (!(request_fire && inflight_write && bridge_req_write === 1'bx))
                else $fatal(1, "unknown byte request metadata");
        end
    end
`endif
endmodule
