module tb_doomgpu_csr;
    timeunit 1ns;
    timeprecision 1ps;

    import doomgpu_pkg::*;

    localparam logic [31:0] TEST_FEATURES =
        FEATURE_COMMAND_RING | FEATURE_CLEAR | FEATURE_FILL_RECT |
        FEATURE_FENCE | FEATURE_IRQ | FEATURE_DDR_DMA |
        FEATURE_DIRECT_COMMAND;
    localparam logic [31:0] TEST_BUILD_ID = 32'h4453_3031;

    logic clk = 1'b0;
    logic reset_n = 1'b0;
    logic [9:0] avs_address;
    logic avs_read;
    logic avs_write;
    logic [3:0] avs_byteenable;
    logic [31:0] avs_writedata;
    logic [31:0] avs_readdata;
    logic avs_readdatavalid;
    logic avs_waitrequest;
    logic engine_busy;
    logic engine_halted;
    logic [7:0] engine_error;
    logic flip_pending;
    logic in_vblank;
    logic [31:0] ring_head;
    logic [31:0] vblank_count;
    logic [31:0] underflow_count;
    logic [31:0] completed_fence;
    logic [31:0] command_count;
    logic [31:0] pixel_count;
    logic fence_event;
    logic vblank_event;
    logic error_event;
    logic underflow_event;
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
    logic palette_write_ready;
    logic [7:0] palette_write_index;
    logic [7:0] palette_index;
    logic [23:0] palette_data;
    logic direct_command_valid;
    logic direct_command_ready;
    logic [31:0] direct_command_data;
    logic [23:0] palette_sink [0:255];
    integer direct_accept_count;

    always #5 clk = ~clk;

    doomgpu_csr #(
        .FEATURES(TEST_FEATURES),
        .BUILD_ID(TEST_BUILD_ID)
    ) dut (.*);

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            direct_accept_count <= 0;
            palette_sink[8'hfe] <= 24'hca_fe01;
            palette_sink[8'hff] <= 24'hca_fe02;
        end else begin
            if (direct_command_valid && direct_command_ready)
                direct_accept_count <= direct_accept_count + 1;
            if (palette_write)
                palette_sink[palette_write_index] <= palette_data;
        end
    end

    task automatic write_csr(
        input logic [9:0] address,
        input logic [31:0] data,
        input logic [3:0] byte_enable
    );
        begin
            @(negedge clk);
            avs_address = address;
            avs_writedata = data;
            avs_byteenable = byte_enable;
            avs_write = 1'b1;
            do @(negedge clk); while (avs_waitrequest);
            avs_write = 1'b0;
            avs_byteenable = 4'h0;
        end
    endtask

    task automatic read_csr(
        input logic [9:0] address,
        input logic [31:0] expected
    );
        int timeout;
        begin
            @(negedge clk);
            avs_address = address;
            avs_read = 1'b1;
            @(negedge clk);
            avs_read = 1'b0;
            timeout = 0;
            while (!avs_readdatavalid) begin
                @(negedge clk);
                timeout = timeout + 1;
                if (timeout > 10)
                    $fatal(1, "CSR read timeout address=%03x", address);
            end
            if (avs_readdata !== expected)
                $fatal(1, "CSR read mismatch address=%03x got=%08x expected=%08x",
                       address, avs_readdata, expected);
        end
    endtask

    task automatic pulse_events(input logic [3:0] events);
        begin
            @(negedge clk);
            fence_event = events[0];
            vblank_event = events[1];
            error_event = events[2];
            underflow_event = events[3];
            @(negedge clk);
            fence_event = 1'b0;
            vblank_event = 1'b0;
            error_event = 1'b0;
            underflow_event = 1'b0;
        end
    endtask

    initial begin
        avs_address = '0;
        avs_read = 1'b0;
        avs_write = 1'b0;
        avs_byteenable = 4'h0;
        avs_writedata = '0;
        engine_busy = 1'b0;
        engine_halted = 1'b0;
        engine_error = ERR_NONE;
        flip_pending = 1'b0;
        in_vblank = 1'b0;
        ring_head = 32'h0000_0080;
        vblank_count = 32'h11;
        underflow_count = 32'h22;
        completed_fence = 32'h33;
        command_count = 32'h44;
        pixel_count = 32'h55;
        fence_event = 1'b0;
        vblank_event = 1'b0;
        error_event = 1'b0;
        underflow_event = 1'b0;
        direct_command_ready = 1'b1;
        palette_write_ready = 1'b1;

        repeat (4) @(posedge clk);
        reset_n = 1'b1;
        repeat (2) @(posedge clk);

        read_csr(CSR_WORD_ID, DOOMGPU_DEVICE_ID);
        read_csr(CSR_WORD_VERSION, DOOMGPU_ABI_VERSION);
        read_csr(CSR_WORD_FEATURES, TEST_FEATURES);
        read_csr(CSR_WORD_BUILD_ID, TEST_BUILD_ID);
        read_csr(CSR_WORD_STRIDE, 32'd320);

        write_csr(CSR_WORD_ARENA_BASE, 32'h3f00_0000, 4'hf);
        write_csr(CSR_WORD_ARENA_BASE, 32'h0000_aa00, 4'b0010);
        read_csr(CSR_WORD_ARENA_BASE, 32'h3f00_aa00);
        write_csr(CSR_WORD_ARENA_SIZE, 32'h0200_0000, 4'hf);
        write_csr(CSR_WORD_RING_OFFSET, 32'h0000_0000, 4'hf);
        write_csr(CSR_WORD_RING_SIZE, 32'h0004_0000, 4'hf);
        write_csr(CSR_WORD_RING_TAIL, 32'h0000_0100, 4'hf);
        write_csr(CSR_WORD_FRONT_OFFSET, 32'h0004_0000, 4'hf);
        write_csr(CSR_WORD_BACK_OFFSET, 32'h0005_0000, 4'hf);
        read_csr(CSR_WORD_ARENA_SIZE, 32'h0200_0000);
        read_csr(CSR_WORD_RING_HEAD, 32'h0000_0080);
        read_csr(CSR_WORD_BACK_OFFSET, 32'h0005_0000);

        engine_busy = 1'b1;
        engine_halted = 1'b1;
        flip_pending = 1'b1;
        in_vblank = 1'b1;
        engine_error = ERR_DMA_BOUNDS;
        read_csr(CSR_WORD_STATUS,
                 STATUS_BUSY | STATUS_HALTED |
                 STATUS_FLIP_PENDING | STATUS_VBLANK);
        read_csr(CSR_WORD_ERROR, 32'h0000_0004);
        read_csr(CSR_WORD_VBLANK_COUNT, 32'h11);
        read_csr(CSR_WORD_UNDERFLOW_COUNT, 32'h22);
        read_csr(CSR_WORD_COMPLETED_FENCE, 32'h33);
        read_csr(CSR_WORD_COMMAND_COUNT, 32'h44);
        read_csr(CSR_WORD_PIXEL_COUNT, 32'h55);

        engine_halted = 1'b0;
        engine_error = ERR_NONE;
        flip_pending = 1'b0;
        in_vblank = 1'b0;

        write_csr(CSR_WORD_CONTROL,
                  CONTROL_RUN | CONTROL_CLEAR_ERROR | CONTROL_DOORBELL,
                  4'h1);
        if (!run_enable || !clear_error_pulse || !doorbell_pulse)
            $fatal(1, "CONTROL level/pulse write was not observed");
        @(negedge clk);
        if (!run_enable || clear_error_pulse || doorbell_pulse)
            $fatal(1, "CONTROL level/pulse self-clear was incorrect");

        write_csr(CSR_WORD_ARENA_SIZE, 32'hdead_beef, 4'hf);
        if (!config_error_pulse || !config_error_latched || run_enable)
            $fatal(1, "unsafe RUN/busy configuration write was not rejected");
        read_csr(CSR_WORD_ARENA_SIZE, 32'h0200_0000);
        read_csr(CSR_WORD_ERROR, 32'h0000_0005);
        read_csr(CSR_WORD_STATUS, STATUS_BUSY | STATUS_HALTED);

        write_csr(CSR_WORD_CONTROL,
                  CONTROL_SOFT_RESET, 4'h1);
        if (run_enable || !soft_reset_pulse)
            $fatal(1, "SOFT_RESET pulse did not disable RUN");
        @(negedge clk);
        if (run_enable || soft_reset_pulse || config_error_latched)
            $fatal(1, "SOFT_RESET did not disable RUN or self-clear");
        read_csr(CSR_WORD_ERROR, 32'h0);

        write_csr(CSR_WORD_IRQ_ENABLE, 32'hf, 4'hf);
        pulse_events(4'b0101);
        read_csr(CSR_WORD_IRQ_STATUS, IRQ_FENCE | IRQ_ERROR);
        if (!irq)
            $fatal(1, "enabled sticky IRQ did not assert");
        write_csr(CSR_WORD_IRQ_STATUS, IRQ_FENCE, 4'hf);
        read_csr(CSR_WORD_IRQ_STATUS, IRQ_ERROR);

        @(negedge clk);
        avs_address = CSR_WORD_IRQ_STATUS;
        avs_writedata = IRQ_ERROR;
        avs_byteenable = 4'hf;
        avs_write = 1'b1;
        error_event = 1'b1;
        @(negedge clk);
        avs_write = 1'b0;
        error_event = 1'b0;
        avs_byteenable = 4'h0;
        read_csr(CSR_WORD_IRQ_STATUS, IRQ_ERROR);

        write_csr(CSR_WORD_PALETTE_INDEX, 32'h0000_00fe, 4'h1);
        write_csr(CSR_WORD_PALETTE_DATA, 32'h0012_3456, 4'h7);
        if (palette_write_index !== 8'hfe || palette_index !== 8'hff ||
            palette_data !== 24'h12_3456 ||
            !palette_write)
            $fatal(1, "palette write/autoincrement was not observed");
        @(negedge clk);
        if (palette_write || palette_sink[8'hfe] !== 24'h12_3456 ||
            palette_sink[8'hff] !== 24'hca_fe02)
            $fatal(1, "palette write address/data or pulse was incorrect");

        write_csr(CSR_WORD_PALETTE_DATA, 32'h00ab_cdef, 4'h3);
        if (!config_error_pulse || palette_write || palette_index !== 8'hff)
            $fatal(1, "partial palette write was not rejected");
        @(negedge clk);
        if (palette_sink[8'hff] !== 24'hca_fe02)
            $fatal(1, "partial palette write modified the palette sink");

        write_csr(CSR_WORD_CONTROL,
                  CONTROL_RUN | CONTROL_CLEAR_ERROR, 4'h1);
        if (!config_error_pulse || !config_error_latched || run_enable)
            $fatal(1, "atomic RUN|CLEAR_ERROR bypassed the fail-stop latch");

        write_csr(CSR_WORD_DIRECT_CMD, 32'haaaa_5555, 4'hf);
        if (!config_error_pulse || direct_command_valid ||
            (direct_accept_count != 0))
            $fatal(1, "halted direct command was not rejected");

        write_csr(CSR_WORD_CONTROL, CONTROL_CLEAR_ERROR, 4'h1);
        @(negedge clk);
        if (config_error_latched)
            $fatal(1, "CLEAR_ERROR did not release the CSR halt");

        write_csr(CSR_WORD_CONTROL, CONTROL_RUN, 4'h1);
        if (!run_enable)
            $fatal(1, "RUN did not enable the direct-command transport");

        direct_command_ready = 1'b0;
        @(negedge clk);
        avs_address = CSR_WORD_DIRECT_CMD;
        avs_writedata = 32'hdead_beef;
        avs_byteenable = 4'hf;
        avs_write = 1'b1;
        repeat (3) begin
            @(posedge clk);
            if (!avs_waitrequest || !direct_command_valid)
                $fatal(1, "direct command valid was not held during backpressure");
        end
        @(negedge clk);
        direct_command_ready = 1'b1;
        @(posedge clk);
        if (!direct_command_valid || direct_command_data !== 32'hdead_beef)
            $fatal(1, "direct command handshake/data mismatch");
        @(negedge clk);
        avs_write = 1'b0;
        avs_byteenable = 4'h0;
        if (direct_accept_count != 1)
            $fatal(1, "direct command handshake count mismatch");

        write_csr(CSR_WORD_DIRECT_CMD, 32'h1122_3344, 4'h3);
        if (!config_error_pulse || direct_command_valid ||
            (direct_accept_count != 1))
            $fatal(1, "partial direct command was not rejected");

        @(negedge clk);
        reset_n = 1'b0;
        avs_address = CSR_WORD_DIRECT_CMD;
        avs_writedata = 32'h5566_7788;
        avs_byteenable = 4'hf;
        avs_write = 1'b1;
        #1;
        if (direct_command_valid || !avs_waitrequest)
            $fatal(1, "direct command interface was active during reset");
        @(negedge clk);
        avs_write = 1'b0;
        avs_byteenable = 4'h0;
        reset_n = 1'b1;

        $display("DOOMGPU_CSR_PASS");
        $finish;
    end
endmodule
