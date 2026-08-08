`timescale 1ns/1ps

module voxel_gpu_shell #(
    parameter integer RASTER_WIDTH = 320,
    parameter integer RASTER_HEIGHT = 240,
    parameter integer INPUT_DEBOUNCE_BITS = 18
) (
    input  logic         clk,
    input  logic         reset_n,

    input  logic [7:0]   csr_address,
    input  logic         csr_read,
    input  logic         csr_write,
    input  logic [31:0]  csr_writedata,
    input  logic [3:0]   csr_byteenable,
    output logic [31:0]  csr_readdata,
    output logic         csr_waitrequest,

    output logic [31:0]  ddr_address,
    output logic         ddr_read,
    output logic         ddr_write,
    output logic [127:0] ddr_writedata,
    output logic [15:0]  ddr_byteenable,
    output logic [7:0]   ddr_burstcount,
    input  logic         ddr_waitrequest,
    input  logic [127:0] ddr_readdata,
    input  logic         ddr_readdatavalid,

    output logic [7:0]   vga_red,
    output logic [7:0]   vga_green,
    output logic [7:0]   vga_blue,
    output logic         vga_hsync,
    output logic         vga_vsync,
    output logic         vga_blank_n,
    output logic         vga_sync_n,
    output logic         vga_clock,

    input  logic [3:0]   buttons_n
);

    localparam logic [31:0] HW_ID       = 32'h5647_5833; // VGX3
    localparam logic [31:0] ABI_VERSION = 32'h0003_0000;
    /* Backward-compatible VGX3 ABI plus VGX5 hardware matrix transform and
     * perspective-projected 3D triangle commands in capability bit 11. */
    localparam logic [31:0] CAPS        = 32'h0000_0fff;
    localparam logic [31:0] DDR_BYTES   = 32'h4000_0000;

    localparam logic [7:0] REG_HW_ID          = 8'h00;
    localparam logic [7:0] REG_ABI_VERSION    = 8'h01;
    localparam logic [7:0] REG_CAPS           = 8'h02;
    localparam logic [7:0] REG_STATUS         = 8'h03;
    localparam logic [7:0] REG_CONTROL        = 8'h04;
    localparam logic [7:0] REG_FAULT_CODE     = 8'h05;
    localparam logic [7:0] REG_FAULT_ADDRESS  = 8'h06;
    localparam logic [7:0] REG_RING_BASE      = 8'h08;
    localparam logic [7:0] REG_RING_SIZE      = 8'h09;
    localparam logic [7:0] REG_RING_HEAD      = 8'h0a;
    localparam logic [7:0] REG_RING_TAIL      = 8'h0b;
    localparam logic [7:0] REG_DOORBELL       = 8'h0c;
    localparam logic [7:0] REG_FRONT_BUFFER   = 8'h10;
    localparam logic [7:0] REG_BACK_BUFFER    = 8'h11;
    localparam logic [7:0] REG_DEPTH_BUFFER   = 8'h12;
    localparam logic [7:0] REG_FRAME_COUNTER  = 8'h13;
    localparam logic [7:0] REG_DMA_ADDRESS    = 8'h20;
    localparam logic [7:0] REG_DMA_BEATS      = 8'h21;
    localparam logic [7:0] REG_DMA_PATTERN0   = 8'h22;
    localparam logic [7:0] REG_DMA_PATTERN1   = 8'h23;
    localparam logic [7:0] REG_DMA_PATTERN2   = 8'h24;
    localparam logic [7:0] REG_DMA_PATTERN3   = 8'h25;
    localparam logic [7:0] REG_DMA_CONTROL    = 8'h26;
    localparam logic [7:0] REG_DMA_COMPLETED  = 8'h27;
    localparam logic [7:0] REG_DEBUG_ADDRESS  = 8'h30;
    localparam logic [7:0] REG_DEBUG_COLOR    = 8'h31;
    localparam logic [7:0] REG_DEBUG_DEPTH    = 8'h32;
    localparam logic [7:0] REG_RASTER_PIXELS  = 8'h33;
    localparam logic [7:0] REG_INPUT_STATE    = 8'h34;
    localparam logic [7:0] REG_INPUT_SCAN     = 8'h35;
    localparam logic [7:0] REG_INPUT_EVENTS   = 8'h36;
    localparam logic [7:0] REG_INPUT_ERRORS   = 8'h37;
    localparam logic [7:0] REG_SCAN_UNDERRUN  = 8'h38;
    localparam logic [7:0] REG_FLUSH_BEATS    = 8'h39;
    localparam logic [7:0] REG_TILE_GEOMETRY  = 8'h3a;

    localparam logic [31:0] FAULT_NONE        = 32'h0000_0000;
    localparam logic [31:0] FAULT_BAD_DMA     = 32'h0000_0001;
    localparam logic [31:0] FAULT_BUSY_START  = 32'h0000_0002;

    localparam logic [7:0] OP_FLUSH = 8'h30;

    logic [31:0] ring_base;
    logic [31:0] ring_size;
    logic [31:0] ring_head;
    logic [31:0] ring_tail;
    logic [31:0] front_buffer;
    logic [31:0] back_buffer;
    logic [31:0] depth_buffer;
    logic [31:0] fault_code;
    logic [31:0] fault_address;

    logic [31:0] dma_test_address;
    logic [31:0] dma_test_beats;
    logic [127:0] dma_test_pattern;
    logic [31:0] dma_completed;
    logic [31:0] dma_current_address;
    logic [31:0] dma_remaining;
    logic dma_busy;
    logic command_enable;

    logic command_head_write;
    logic [31:0] command_head_value;
    logic [31:0] command_ddr_address;
    logic command_ddr_read;
    logic [7:0] command_ddr_burstcount;
    logic command_ddr_waitrequest;
    logic command_ddr_readdatavalid;
    logic command_valid;
    logic command_ready;
    logic [7:0] command_opcode;
    logic [15:0] command_length_bytes;
    logic [511:0] command_data;
    logic geometry_valid;
    logic geometry_ready;
    logic [7:0] geometry_opcode;
    logic [15:0] geometry_length_bytes;
    logic [511:0] geometry_data;
    logic geometry_busy;
    logic dispatch_ready;
    logic fetched_command_valid;
    logic fetched_command_ready;
    logic [7:0] fetched_command_opcode;
    logic [15:0] fetched_command_length_bytes;
    logic [511:0] fetched_command_data;
    logic command_fault_valid;
    logic [31:0] command_fault_code;
    logic [31:0] command_fault_address;
    logic raster_busy;
    logic raster_ready;
    logic [31:0] raster_pixels_written;
    logic [15:0] unused_debug_color;
    logic [15:0] unused_debug_depth;
    logic [16:0] debug_address;
    logic debug_read_strobe;
    logic [14:0] scanout_group_address;
    logic [63:0] scanout_group_colors;
    logic [31:0] input_state;
    logic [7:0] input_last_scan;
    logic [15:0] input_event_count;
    logic [15:0] input_error_count;

    logic command_is_flush;
    logic raster_command_valid;
    logic flusher_command_valid;
    logic flusher_ready;
    logic flusher_busy;
    logic flusher_fault_valid;
    logic [31:0] flusher_fault_code;
    logic [31:0] flusher_fault_address;
    logic [31:0] flush_beats_written;
    logic [31:0] flush_wr_address;
    logic flush_wr_write;
    logic [127:0] flush_wr_writedata;
    logic flush_wr_waitrequest;

    logic [31:0] scan_rd_address;
    logic scan_rd_read;
    logic scan_rd_waitrequest;
    logic scan_rd_readdatavalid;
    logic [31:0] scan_frame_count;
    logic [15:0] scan_underrun_count;
    logic scanout_enable;

    logic dma_wr_waitrequest;

    voxel_input_controller #(
        .DEBOUNCE_BITS(INPUT_DEBOUNCE_BITS)
    ) input_controller (
        .clk(clk), .reset_n(reset_n),
        .buttons_n(buttons_n),
        .input_state(input_state), .last_scan_code(input_last_scan),
        .event_count(input_event_count), .error_count(input_error_count)
    );

    voxel_command_processor command_processor (
        .clk(clk),
        .reset_n(reset_n),
        .enable(command_enable && !dma_busy),
        .ring_base(ring_base),
        .ring_size(ring_size),
        .ring_head(ring_head),
        .ring_tail(ring_tail),
        .head_write(command_head_write),
        .head_value(command_head_value),
        .ddr_address(command_ddr_address),
        .ddr_read(command_ddr_read),
        .ddr_burstcount(command_ddr_burstcount),
        .ddr_waitrequest(command_ddr_waitrequest),
        .ddr_readdata(ddr_readdata),
        .ddr_readdatavalid(command_ddr_readdatavalid),
        .command_valid(fetched_command_valid),
        .command_ready(fetched_command_ready),
        .command_opcode(fetched_command_opcode),
        .command_length_bytes(fetched_command_length_bytes),
        .command_data(fetched_command_data),
        .fault_valid(command_fault_valid),
        .fault_code(command_fault_code),
        .fault_address(command_fault_address)
    );

    /*
     * One-entry dispatch register. Besides decoupling fetch from raster
     * backpressure, this removes the 512-bit command bus from the raster
     * clipping/edge critical path. It can consume and replace an entry in
     * the same clock, so sustained command throughput remains one per cycle.
     */
    assign fetched_command_ready = !command_valid || command_ready;
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            command_valid <= 1'b0;
            command_opcode <= 0;
            command_length_bytes <= 0;
            command_data <= 0;
        end else if (fetched_command_ready) begin
            command_valid <= fetched_command_valid;
            if (fetched_command_valid) begin
                command_opcode <= fetched_command_opcode;
                command_length_bytes <= fetched_command_length_bytes;
                command_data <= fetched_command_data;
            end
        end
    end

    voxel_geometry_frontend geometry_frontend (
        .clk(clk),
        .reset_n(reset_n),
        .in_valid(command_valid),
        .in_ready(command_ready),
        .in_opcode(command_opcode),
        .in_length_bytes(command_length_bytes),
        .in_data(command_data),
        .out_valid(geometry_valid),
        .out_ready(dispatch_ready),
        .out_opcode(geometry_opcode),
        .out_length_bytes(geometry_length_bytes),
        .out_data(geometry_data),
        .busy(geometry_busy)
    );

    /* Command dispatch: FLUSH runs on the flusher, everything else on the
     * raster core.  Each unit only sees a command while the other is idle,
     * so a flush never overlaps tile rendering (they share the tile RAM
     * read port through the raster core). */
    always @* begin
        command_is_flush = (geometry_opcode == OP_FLUSH);
        raster_command_valid = geometry_valid && !command_is_flush &&
                               !flusher_busy;
        flusher_command_valid = geometry_valid && command_is_flush &&
                                !raster_busy;
        dispatch_ready = command_is_flush ? (flusher_ready && !raster_busy)
                                          : (raster_ready && !flusher_busy);
    end

    voxel_raster_core #(
        .WIDTH(RASTER_WIDTH),
        .HEIGHT(RASTER_HEIGHT)
    ) raster_core (
        .clk(clk),
        .reset_n(reset_n),
        .command_valid(raster_command_valid),
        .command_ready(raster_ready),
        .command_opcode(geometry_opcode),
        .command_length_bytes(geometry_length_bytes),
        .command_data(geometry_data),
        .busy(raster_busy),
        .pixels_written(raster_pixels_written),
        .debug_address(debug_address),
        .debug_read_enable(debug_read_strobe),
        .debug_color(unused_debug_color),
        .debug_depth(unused_debug_depth),
        .scanout_group_address(scanout_group_address),
        .scanout_group_colors(scanout_group_colors)
    );

    voxel_tile_flusher #(
        .WIDTH(RASTER_WIDTH),
        .HEIGHT(RASTER_HEIGHT)
    ) tile_flusher (
        .clk(clk),
        .reset_n(reset_n),
        .command_valid(flusher_command_valid),
        .command_ready(flusher_ready),
        .command_opcode(geometry_opcode),
        .command_length_bytes(geometry_length_bytes),
        .command_data(geometry_data),
        .fault_valid(flusher_fault_valid),
        .fault_code(flusher_fault_code),
        .fault_address(flusher_fault_address),
        .busy(flusher_busy),
        .beats_written(flush_beats_written),
        .tile_group_address(scanout_group_address),
        .tile_group_colors(scanout_group_colors),
        .wr_address(flush_wr_address),
        .wr_write(flush_wr_write),
        .wr_writedata(flush_wr_writedata),
        .wr_waitrequest(flush_wr_waitrequest)
    );

    voxel_vga_scanout vga_scanout (
        .clk(clk),
        .reset_n(reset_n),
        .enable(scanout_enable),
        .fb_base(front_buffer),
        .frame_count(scan_frame_count),
        .underrun_count(scan_underrun_count),
        .rd_address(scan_rd_address),
        .rd_read(scan_rd_read),
        .rd_waitrequest(scan_rd_waitrequest),
        .rd_readdata(ddr_readdata),
        .rd_readdatavalid(scan_rd_readdatavalid),
        .vga_red(vga_red),
        .vga_green(vga_green),
        .vga_blue(vga_blue),
        .vga_hsync(vga_hsync),
        .vga_vsync(vga_vsync),
        .vga_blank_n(vga_blank_n),
        .vga_sync_n(vga_sync_n),
        .vga_clock(vga_clock)
    );

    voxel_ddr_arbiter ddr_arbiter (
        .clk(clk),
        .reset_n(reset_n),
        .scan_address(scan_rd_address),
        .scan_read(scan_rd_read),
        .scan_waitrequest(scan_rd_waitrequest),
        .scan_readdatavalid(scan_rd_readdatavalid),
        .flush_address(flush_wr_address),
        .flush_write(flush_wr_write),
        .flush_writedata(flush_wr_writedata),
        .flush_waitrequest(flush_wr_waitrequest),
        .cmd_address(command_ddr_address),
        .cmd_read(command_ddr_read),
        .cmd_burstcount(command_ddr_burstcount),
        .cmd_waitrequest(command_ddr_waitrequest),
        .cmd_readdatavalid(command_ddr_readdatavalid),
        .dma_address(dma_current_address),
        .dma_write(dma_busy),
        .dma_writedata(dma_test_pattern),
        .dma_waitrequest(dma_wr_waitrequest),
        .ddr_address(ddr_address),
        .ddr_read(ddr_read),
        .ddr_write(ddr_write),
        .ddr_writedata(ddr_writedata),
        .ddr_byteenable(ddr_byteenable),
        .ddr_burstcount(ddr_burstcount),
        .ddr_waitrequest(ddr_waitrequest),
        .ddr_readdatavalid(ddr_readdatavalid)
    );

    function automatic logic [31:0] merge_bytes(
        input logic [31:0] old_value,
        input logic [31:0] new_value,
        input logic [3:0] enables
    );
        logic [31:0] merged;
        integer i;
        begin
            merged = old_value;
            for (i = 0; i < 4; i = i + 1)
                if (enables[i])
                    merged[i*8 +: 8] = new_value[i*8 +: 8];
            return merged;
        end
    endfunction

    always @* begin
        csr_waitrequest = 1'b0;
        csr_readdata = 32'h0000_0000;
        if (csr_read) begin
            case (csr_address)
                REG_HW_ID:         csr_readdata = HW_ID;
                REG_ABI_VERSION:   csr_readdata = ABI_VERSION;
                REG_CAPS:          csr_readdata = CAPS;
                REG_STATUS:        csr_readdata = {27'b0, scanout_enable,
                                                   flusher_busy | raster_busy |
                                                   geometry_busy,
                                                   fault_code != 0,
                                                   dma_busy, !dma_busy};
                REG_FAULT_CODE:    csr_readdata = fault_code;
                REG_FAULT_ADDRESS: csr_readdata = fault_address;
                REG_RING_BASE:     csr_readdata = ring_base;
                REG_RING_SIZE:     csr_readdata = ring_size;
                REG_RING_HEAD:     csr_readdata = ring_head;
                REG_RING_TAIL:     csr_readdata = ring_tail;
                REG_FRONT_BUFFER:  csr_readdata = front_buffer;
                REG_BACK_BUFFER:   csr_readdata = back_buffer;
                REG_DEPTH_BUFFER:  csr_readdata = depth_buffer;
                REG_FRAME_COUNTER: csr_readdata = scan_frame_count;
                REG_DMA_ADDRESS:   csr_readdata = dma_test_address;
                REG_DMA_BEATS:     csr_readdata = dma_test_beats;
                REG_DMA_PATTERN0:  csr_readdata = dma_test_pattern[31:0];
                REG_DMA_PATTERN1:  csr_readdata = dma_test_pattern[63:32];
                REG_DMA_PATTERN2:  csr_readdata = dma_test_pattern[95:64];
                REG_DMA_PATTERN3:  csr_readdata = dma_test_pattern[127:96];
                REG_DMA_COMPLETED: csr_readdata = dma_completed;
                REG_DEBUG_ADDRESS: csr_readdata = {15'b0, debug_address};
                REG_DEBUG_COLOR:   csr_readdata = {16'b0, unused_debug_color};
                REG_DEBUG_DEPTH:   csr_readdata = {16'b0, unused_debug_depth};
                REG_RASTER_PIXELS: csr_readdata = raster_pixels_written;
                REG_INPUT_STATE:   csr_readdata = input_state;
                REG_INPUT_SCAN:    csr_readdata = {24'b0, input_last_scan};
                REG_INPUT_EVENTS:  csr_readdata = {16'b0, input_event_count};
                REG_INPUT_ERRORS:  csr_readdata = {16'b0, input_error_count};
                REG_SCAN_UNDERRUN: csr_readdata = {16'b0, scan_underrun_count};
                REG_FLUSH_BEATS:   csr_readdata = flush_beats_written;
                REG_TILE_GEOMETRY: csr_readdata = {
                    RASTER_HEIGHT[15:0], RASTER_WIDTH[15:0]
                };
                default:           csr_readdata = 32'h0000_0000;
            endcase
        end
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            ring_base <= 32'h0200_0000;
            ring_size <= 32'h0040_0000;
            ring_head <= 32'h0000_0000;
            ring_tail <= 32'h0000_0000;
            front_buffer <= 32'h2000_0000;
            back_buffer <= 32'h2010_0000;
            depth_buffer <= 32'h2020_0000;
            fault_code <= FAULT_NONE;
            fault_address <= 32'h0000_0000;
            dma_test_address <= 32'h0000_0000;
            dma_test_beats <= 32'h0000_0000;
            dma_test_pattern <= 128'h0;
            dma_completed <= 32'h0000_0000;
            dma_current_address <= 32'h0000_0000;
            dma_remaining <= 32'h0000_0000;
            dma_busy <= 1'b0;
            command_enable <= 1'b0;
            scanout_enable <= 1'b0;
            debug_address <= 17'b0;
            debug_read_strobe <= 1'b0;
        end else begin
            debug_read_strobe <= 1'b0;
            if (command_head_write)
                ring_head <= command_head_value;
            if (command_fault_valid) begin
                fault_code <= command_fault_code;
                fault_address <= command_fault_address;
                command_enable <= 1'b0;
            end else if (flusher_fault_valid) begin
                fault_code <= flusher_fault_code;
                fault_address <= flusher_fault_address;
                command_enable <= 1'b0;
            end
            if (dma_busy && !dma_wr_waitrequest) begin
                dma_completed <= dma_completed + 1'b1;
                if (dma_remaining == 1) begin
                    dma_remaining <= 0;
                    dma_busy <= 1'b0;
                end else begin
                    dma_remaining <= dma_remaining - 1'b1;
                    dma_current_address <= dma_current_address + 16;
                end
            end

            if (csr_write) begin
                case (csr_address)
                    REG_CONTROL: begin
                        if (csr_writedata[0]) begin
                            fault_code <= FAULT_NONE;
                            fault_address <= 0;
                            command_enable <= 1'b0;
                        end
                        /* bit1 arms, bit2 disarms the DDR scanout fetch.
                         * Must only be armed after DDR initialization. */
                        if (csr_writedata[1])
                            scanout_enable <= 1'b1;
                        if (csr_writedata[2])
                            scanout_enable <= 1'b0;
                    end
                    REG_RING_BASE:
                        ring_base <= merge_bytes(ring_base, csr_writedata,
                                                 csr_byteenable);
                    REG_RING_SIZE:
                        ring_size <= merge_bytes(ring_size, csr_writedata,
                                                 csr_byteenable);
                    REG_RING_TAIL:
                        ring_tail <= merge_bytes(ring_tail, csr_writedata,
                                                 csr_byteenable);
                    REG_DOORBELL:
                        command_enable <= 1'b1;
                    REG_DEBUG_ADDRESS:
                        begin
                            debug_address <= csr_writedata[16:0];
                            debug_read_strobe <= 1'b1;
                        end
                    REG_FRONT_BUFFER:
                        front_buffer <= merge_bytes(front_buffer, csr_writedata,
                                                    csr_byteenable);
                    REG_BACK_BUFFER:
                        back_buffer <= merge_bytes(back_buffer, csr_writedata,
                                                   csr_byteenable);
                    REG_DEPTH_BUFFER:
                        depth_buffer <= merge_bytes(depth_buffer, csr_writedata,
                                                    csr_byteenable);
                    REG_DMA_ADDRESS:
                        dma_test_address <= merge_bytes(dma_test_address,
                                                        csr_writedata,
                                                        csr_byteenable);
                    REG_DMA_BEATS:
                        dma_test_beats <= merge_bytes(dma_test_beats,
                                                      csr_writedata,
                                                      csr_byteenable);
                    REG_DMA_PATTERN0:
                        dma_test_pattern[31:0] <= merge_bytes(
                            dma_test_pattern[31:0], csr_writedata, csr_byteenable);
                    REG_DMA_PATTERN1:
                        dma_test_pattern[63:32] <= merge_bytes(
                            dma_test_pattern[63:32], csr_writedata, csr_byteenable);
                    REG_DMA_PATTERN2:
                        dma_test_pattern[95:64] <= merge_bytes(
                            dma_test_pattern[95:64], csr_writedata, csr_byteenable);
                    REG_DMA_PATTERN3:
                        dma_test_pattern[127:96] <= merge_bytes(
                            dma_test_pattern[127:96], csr_writedata, csr_byteenable);
                    REG_DMA_CONTROL: begin
                        if (csr_writedata[0]) begin
                            if (dma_busy || command_enable) begin
                                fault_code <= FAULT_BUSY_START;
                                fault_address <= dma_current_address;
                            end else if ((dma_test_address[3:0] != 0) ||
                                         (dma_test_beats == 0) ||
                                         (dma_test_address >= DDR_BYTES) ||
                                         (dma_test_beats >
                                          ((DDR_BYTES - dma_test_address) >> 4))) begin
                                fault_code <= FAULT_BAD_DMA;
                                fault_address <= dma_test_address;
                            end else begin
                                fault_code <= FAULT_NONE;
                                fault_address <= 0;
                                dma_completed <= 0;
                                dma_current_address <= dma_test_address;
                                dma_remaining <= dma_test_beats;
                                dma_busy <= 1'b1;
                            end
                        end
                    end
                    default: begin end
                endcase
            end
        end
    end

endmodule
