module doomgpu_subsystems_smoke_top (
    input  logic       CLOCK_50,
    input  logic [2:0] KEY,
    input  logic [9:0] SW,
    output logic [9:0] LEDR
);
    timeunit 1ns;
    timeprecision 1ps;

    import doomgpu_pkg::*;

    logic [9:0] core_led;
    logic [9:0] subsystem_led;
    logic [1:0] reset_release;
    logic [1:0] key1_sync;
    logic [1:0] key2_sync;
    logic reset_n;

    logic [31:0] avs_readdata;
    logic avs_readdatavalid;
    logic avs_waitrequest;
    logic run_enable;
    logic soft_reset_pulse;
    logic clear_error_pulse;
    logic doorbell_pulse;
    logic config_error_pulse;
    logic config_error_latched;
    logic [31:0] irq_status;
    logic [31:0] irq_enable;
    logic irq;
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
    logic [7:0] palette_write_index;
    logic [7:0] palette_index;
    logic [23:0] palette_data;
    logic direct_command_valid;
    logic [31:0] direct_command_data;

    logic [511:0] doom_command_data;
    logic doom_command_ready;
    logic doom_mem_req_valid;
    logic doom_mem_req_ready;
    logic doom_mem_req_write;
    logic [31:0] doom_mem_req_offset;
    logic [7:0] doom_mem_req_wdata;
    logic doom_mem_rsp_valid;
    logic [7:0] doom_mem_rsp_data;
    logic doom_mem_rsp_error;
    logic [7:0] doom_mem_rsp_bounds_flags;
    logic [31:0] doom_avm_address;
    logic doom_avm_read;
    logic doom_avm_write;
    logic [7:0] doom_avm_burstcount;
    logic [15:0] doom_avm_byteenable;
    logic [127:0] doom_avm_writedata;
    logic doom_avm_waitrequest;
    logic [127:0] doom_avm_readdata;
    logic doom_avm_readdatavalid;
    logic doom_completion_valid;
    logic [31:0] doom_completion_fence;
    logic [31:0] doom_completion_pixels;
    logic [7:0] doom_completion_error;
    logic doom_completion_irq;
    logic doom_busy;
    logic doom_halted;

    logic [31:0] dma_physical_address;
    logic [31:0] dma_last_address;
    logic dma_error;
    logic dma_request_valid;
    logic dma_request_allowed;
    logic [7:0] dma_error_flags;

    logic source_request_valid;
    logic [8:0] source_request_x;
    logic [7:0] source_request_y;
    logic [15:0] source_request_address;
    logic source_response_valid;
    logic [7:0] source_response_index;
    logic [7:0] vga_r;
    logic [7:0] vga_g;
    logic [7:0] vga_b;
    logic vga_hsync;
    logic vga_vsync;
    logic vga_blank_n;
    logic vga_sync_n;
    logic vga_active;
    logic [9:0] scan_x;
    logic [9:0] scan_y;
    logic frame_start_pulse;
    logic vblank_pulse;
    logic scanout_underflow;
    logic [31:0] vblank_count;
    logic [31:0] underflow_count;
    logic [31:0] command_count;
    logic [31:0] pixel_count;
    logic [31:0] subsystem_signature;

    always_ff @(posedge CLOCK_50 or negedge KEY[0]) begin
        if (!KEY[0]) begin
            reset_release <= 2'b00;
            key1_sync <= 2'b11;
            key2_sync <= 2'b11;
        end else begin
            reset_release <= {reset_release[0], 1'b1};
            key1_sync <= {key1_sync[0], KEY[1]};
            key2_sync <= {key2_sync[0], KEY[2]};
        end
    end

    assign reset_n = reset_release[1];

    doomgpu_synth_smoke_top raster_smoke (
        .CLOCK_50,
        .KEY,
        .SW,
        .LEDR(core_led)
    );

    // This is deliberately a dynamic compile harness, not a software-visible
    // address map. Switches select a CSR word and the two pushbuttons exercise
    // read/write paths so Quartus must synthesize the complete slave logic.
    doomgpu_csr #(
        .FEATURES(FEATURE_COMMAND_RING | FEATURE_CLEAR |
                  FEATURE_FILL_RECT | FEATURE_FENCE | FEATURE_PALETTE |
                  FEATURE_VBLANK_SWAP | FEATURE_IRQ | FEATURE_DDR_DMA |
                  FEATURE_DIRECT_COMMAND | FEATURE_DRAW_COLUMN |
                  FEATURE_TRANSLATED_COLUMN | FEATURE_FUZZ_COLUMN |
                  FEATURE_DRAW_SPAN),
        .BUILD_ID(32'h534d_4b32)
    ) csr (
        .clk(CLOCK_50),
        .reset_n,
        .avs_address(SW),
        .avs_read(!key2_sync[1]),
        .avs_write(!key1_sync[1]),
        .avs_byteenable(4'hf),
        .avs_writedata({4{8'h00 | SW[7:0]}}),
        .avs_readdata,
        .avs_readdatavalid,
        .avs_waitrequest,
        .engine_busy(core_led[5]),
        .engine_halted(core_led[9]),
        .engine_error({7'h0, core_led[7]}),
        .flip_pending(1'b0),
        .in_vblank(!vga_active),
        .ring_head(ring_offset),
        .vblank_count,
        .underflow_count,
        .completed_fence(subsystem_signature),
        .command_count,
        .pixel_count,
        .fence_event(core_led[6]),
        .vblank_event(vblank_pulse),
        .error_event(core_led[7] |
                     (dma_request_valid && dma_error)),
        .underflow_event(scanout_underflow),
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
        .palette_write_ready(1'b1),
        .palette_write_index,
        .palette_index,
        .palette_data,
        .direct_command_valid,
        .direct_command_ready(doom_command_ready),
        .direct_command_data
    );

    assign dma_request_valid = run_enable | SW[8];

    doomgpu_dma_bounds dma_guard (
        .arena_base,
        .arena_size,
        .request_offset(front_offset ^ ring_tail),
        .request_length((stride & 32'hffff_fffc) | 32'h0000_0004),
        .request_valid(dma_request_valid),
        .enforce_4k_boundary(SW[9]),
        .physical_address(dma_physical_address),
        .last_address(dma_last_address),
        .error(dma_error),
        .request_allowed(dma_request_allowed),
        .error_flags(dma_error_flags)
    );

    // Exercise every Doom-specific datapath in synthesis with configuration
    // values that remain controllable through the dynamic CSR smoke harness.
    // This is not the production command-ring connection.
    always_comb begin
        doom_command_data = '0;
        doom_command_data[31:0] = direct_command_data;
        doom_command_data[63:32] = ring_offset;
        doom_command_data[95:64] = {SW[7:0], SW[7:0], SW[7:0], SW[7:0]};
        doom_command_data[127:96] = {ring_size[15:0], stride[15:0]};
        doom_command_data[159:128] = stride;
        doom_command_data[191:160] = front_offset;
        doom_command_data[223:192] = back_offset;
        doom_command_data[255:224] = ring_tail;
        doom_command_data[287:256] = arena_base;
        doom_command_data[319:288] = arena_size;
        doom_command_data[351:320] = irq_status;
        doom_command_data[383:352] = irq_enable;
        doom_command_data[415:384] = scan_format;
        doom_command_data[447:416] = subsystem_signature;
        doom_command_data[479:448] = dma_physical_address;
        doom_command_data[511:480] = dma_last_address;
    end

    doomgpu_doom_ops doom_ops (
        .clk(CLOCK_50),
        .reset_n,
        .clear(soft_reset_pulse | clear_error_pulse),
        .command_valid(direct_command_valid),
        .command_ready(doom_command_ready),
        .command_data(doom_command_data),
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
        .completion_ready(1'b1),
        .completion_fence(doom_completion_fence),
        .completion_pixels(doom_completion_pixels),
        .completion_error(doom_completion_error),
        .completion_irq(doom_completion_irq),
        .busy(doom_busy),
        .halted(doom_halted)
    );

    doomgpu_byte_avalon_bridge byte_bridge (
        .clk(CLOCK_50),
        .reset_n,
        .arena_base,
        .arena_size,
        .byte_request_valid(doom_mem_req_valid),
        .byte_request_ready(doom_mem_req_ready),
        .byte_request_write(doom_mem_req_write),
        .byte_request_address(doom_mem_req_offset),
        .byte_request_wdata(doom_mem_req_wdata),
        .byte_response_valid(doom_mem_rsp_valid),
        .byte_response_ready(1'b1),
        .byte_response_rdata(doom_mem_rsp_data),
        .byte_response_error(doom_mem_rsp_error),
        .byte_response_bounds_flags(doom_mem_rsp_bounds_flags),
        .avm_address(doom_avm_address),
        .avm_read(doom_avm_read),
        .avm_write(doom_avm_write),
        .avm_burstcount(doom_avm_burstcount),
        .avm_byteenable(doom_avm_byteenable),
        .avm_writedata(doom_avm_writedata),
        .avm_waitrequest(doom_avm_waitrequest),
        .avm_readdata(doom_avm_readdata),
        .avm_readdatavalid(doom_avm_readdatavalid),
        .avm_response(2'b00)
    );

    assign doom_avm_waitrequest = SW[9] && !key1_sync[1];

    doomgpu_vga_scanout #(
        .SOURCE_LATENCY(1)
    ) scanout (
        .pixel_clk(CLOCK_50),
        .reset_n,
        .source_request_valid,
        .source_request_x,
        .source_request_y,
        .source_request_address,
        .source_response_valid,
        .source_response_index,
        .palette_write_valid(palette_write),
        .palette_write_index,
        .palette_write_rgb(palette_data),
        .vga_r,
        .vga_g,
        .vga_b,
        .vga_hsync,
        .vga_vsync,
        .vga_blank_n,
        .vga_sync_n,
        .vga_active,
        .scan_x,
        .scan_y,
        .frame_start_pulse,
        .vblank_pulse,
        .scanout_underflow
    );

    always_ff @(posedge CLOCK_50 or negedge reset_n) begin
        if (!reset_n) begin
            source_response_valid <= 1'b0;
            source_response_index <= 8'h0;
            doom_avm_readdatavalid <= 1'b0;
            doom_avm_readdata <= 128'h0;
            vblank_count <= 32'h0;
            underflow_count <= 32'h0;
            command_count <= 32'h0;
            pixel_count <= 32'h0;
            subsystem_signature <= 32'h0;
        end else begin
            source_response_valid <= source_request_valid;
            source_response_index <= source_request_address[7:0] ^
                                     source_request_x[7:0] ^
                                     source_request_y;
            doom_avm_readdatavalid <= doom_avm_read &&
                                      !doom_avm_waitrequest;
            if (doom_avm_read && !doom_avm_waitrequest)
                doom_avm_readdata <= {16{doom_avm_address[7:0]}} ^
                                     doom_avm_writedata;
            if (vblank_pulse)
                vblank_count <= vblank_count + 1'b1;
            if (scanout_underflow)
                underflow_count <= underflow_count + 1'b1;
            if (direct_command_valid)
                command_count <= command_count + 1'b1;
            if (source_request_valid)
                pixel_count <= pixel_count + 1'b1;

            subsystem_signature <= subsystem_signature ^ avs_readdata ^
                dma_physical_address ^ dma_last_address ^
                direct_command_data ^ {12'h0, scan_x, scan_y} ^
                {8'h0, vga_r, vga_g, vga_b} ^
                {16'h0, dma_error_flags, irq_status[7:0]} ^
                {30'h0, dma_request_valid, dma_request_allowed} ^
                doom_mem_req_offset ^ doom_completion_fence ^
                doom_completion_pixels ^
                {16'h0, doom_mem_req_wdata, doom_completion_error} ^
                doom_avm_address ^ doom_avm_writedata[31:0] ^
                {8'h0, doom_avm_byteenable, doom_mem_rsp_bounds_flags};
        end
    end

    always_comb begin
        subsystem_led[0] = irq;
        subsystem_led[1] = dma_error;
        subsystem_led[2] = vga_hsync;
        subsystem_led[3] = vga_vsync;
        subsystem_led[4] = vga_active;
        subsystem_led[5] = scanout_underflow;
        subsystem_led[6] = avs_waitrequest;
        subsystem_led[7] = avs_readdatavalid;
        subsystem_led[8] = ^subsystem_signature;
        subsystem_led[9] = vga_blank_n ^ vga_sync_n ^
                           run_enable ^ soft_reset_pulse ^
                           clear_error_pulse ^ doorbell_pulse ^
                           config_error_pulse ^ config_error_latched ^
                           ring_size[0] ^ back_offset[0] ^
                           scan_format[0] ^ irq_enable[0] ^
                           doom_mem_req_valid ^ doom_mem_req_write ^
                           doom_avm_read ^ doom_avm_write ^
                           ^doom_avm_burstcount ^
                           doom_completion_valid ^ doom_completion_irq ^
                           doom_busy ^ doom_halted;
        LEDR = core_led ^ subsystem_led;
    end
endmodule
