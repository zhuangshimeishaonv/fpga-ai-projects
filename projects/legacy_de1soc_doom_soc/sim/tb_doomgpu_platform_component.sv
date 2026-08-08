module tb_doomgpu_platform_component;
    timeunit 1ns;
    timeprecision 1ps;

    import doomgpu_pkg::*;

    localparam logic [31:0] TEST_BUILD_ID = 32'h4450_4731;
    localparam logic [31:0] ARENA_BASE = 32'h1000_0000;
    localparam logic [31:0] ARENA_SIZE = 32'h0010_0000;
    localparam logic [31:0] FRONT_OFFSET = 32'h0004_0000;
    localparam logic [31:0] BACK_OFFSET = 32'h0005_0000;
    localparam logic [31:0] STAGING_OFFSET = 32'h0006_0000;
    localparam logic [31:0] COLORMAP_OFFSET = 32'h0007_0000;
    localparam logic [31:0] SOURCE_OFFSET = 32'h0008_0000;
    localparam logic [31:0] EXPECTED_FEATURES =
        FEATURE_CLEAR | FEATURE_FILL_RECT | FEATURE_COPY_RECT | FEATURE_FENCE |
        FEATURE_DRAW_COLUMN | FEATURE_TRANSLATED_COLUMN |
        FEATURE_FUZZ_COLUMN | FEATURE_DRAW_SPAN | FEATURE_PALETTE |
        FEATURE_IRQ | FEATURE_DDR_DMA | FEATURE_DIRECT_COMMAND;

    logic gpu_clk = 1'b0;
    logic pixel_clk = 1'b0;
    logic gpu_reset_n = 1'b0;
    logic pixel_reset_n = 1'b0;
    logic [9:0] avs_csr_address;
    logic avs_csr_read;
    logic avs_csr_write;
    logic [3:0] avs_csr_byteenable;
    logic [31:0] avs_csr_writedata;
    logic [31:0] avs_csr_readdata;
    logic avs_csr_readdatavalid;
    logic avs_csr_waitrequest;
    logic [31:0] avm_ddr_address;
    logic avm_ddr_read;
    logic avm_ddr_write;
    logic [7:0] avm_ddr_burstcount;
    logic [15:0] avm_ddr_byteenable;
    logic [127:0] avm_ddr_writedata;
    logic avm_ddr_waitrequest;
    logic [127:0] avm_ddr_readdata;
    logic avm_ddr_readdatavalid;
    logic irq;
    logic [7:0] vga_r;
    logic [7:0] vga_g;
    logic [7:0] vga_b;
    logic vga_hsync;
    logic vga_vsync;
    logic vga_blank_n;
    logic vga_sync_n;

    logic [7:0] ddr_memory [0:1048575];
    logic [31:0] command_words [0:15];
    integer gpu_cycle;
    integer lane;
    integer initialize_index;
    integer timeout;
    logic [31:0] observed;
    logic [31:0] beat_offset;

    always #5 gpu_clk = ~gpu_clk;
    always #20 pixel_clk = ~pixel_clk;

    doomgpu_platform_component #(
        .BUILD_ID(TEST_BUILD_ID)
    ) dut (.*);

    assign avm_ddr_waitrequest = (gpu_cycle[3:0] == 4'h3) ||
                                 (gpu_cycle[3:0] == 4'hb);

    always @(posedge gpu_clk or negedge gpu_reset_n) begin
        if (!gpu_reset_n) begin
            gpu_cycle <= 0;
            avm_ddr_readdatavalid <= 1'b0;
            avm_ddr_readdata <= 128'h0;
        end else begin
            gpu_cycle <= gpu_cycle + 1;
            avm_ddr_readdatavalid <= 1'b0;

            if (avm_ddr_write && !avm_ddr_waitrequest) begin
                if (avm_ddr_burstcount !== 8'd1)
                    $fatal(1, "unexpected write burstcount %0d",
                           avm_ddr_burstcount);
                beat_offset = avm_ddr_address - ARENA_BASE;
                if (beat_offset >= ARENA_SIZE)
                    $fatal(1, "write escaped arena address=%08x",
                           avm_ddr_address);
                for (lane = 0; lane < 16; lane = lane + 1)
                    if (avm_ddr_byteenable[lane])
                        ddr_memory[beat_offset + lane] <=
                            avm_ddr_writedata[lane * 8 +: 8];
            end

            if (avm_ddr_read && !avm_ddr_waitrequest) begin
                if (avm_ddr_burstcount !== 8'd1)
                    $fatal(1, "unexpected read burstcount %0d",
                           avm_ddr_burstcount);
                beat_offset = avm_ddr_address - ARENA_BASE;
                if (beat_offset >= ARENA_SIZE)
                    $fatal(1, "read escaped arena address=%08x",
                           avm_ddr_address);
                for (lane = 0; lane < 16; lane = lane + 1)
                    avm_ddr_readdata[lane * 8 +: 8] <=
                        ddr_memory[beat_offset + lane];
                avm_ddr_readdatavalid <= 1'b1;
            end
        end
    end

    task automatic csr_write(
        input logic [9:0] address,
        input logic [31:0] data,
        input logic [3:0] byteenable
    );
        integer wait_cycles;
        begin
            @(negedge gpu_clk);
            avs_csr_address = address;
            avs_csr_writedata = data;
            avs_csr_byteenable = byteenable;
            avs_csr_write = 1'b1;
            wait_cycles = 0;
            do begin
                @(negedge gpu_clk);
                wait_cycles = wait_cycles + 1;
                if (wait_cycles > 5000)
                    $fatal(1, "CSR write timeout address=%03x", address);
            end while (avs_csr_waitrequest);
            avs_csr_write = 1'b0;
            avs_csr_byteenable = 4'h0;
        end
    endtask

    task automatic csr_read(
        input logic [9:0] address,
        output logic [31:0] data
    );
        integer wait_cycles;
        begin
            @(negedge gpu_clk);
            avs_csr_address = address;
            avs_csr_read = 1'b1;
            wait_cycles = 0;
            do begin
                @(negedge gpu_clk);
                wait_cycles = wait_cycles + 1;
                if (wait_cycles > 100)
                    $fatal(1, "CSR read acceptance timeout address=%03x",
                           address);
            end while (avs_csr_waitrequest);
            avs_csr_read = 1'b0;
            wait_cycles = 0;
            while (!avs_csr_readdatavalid) begin
                @(negedge gpu_clk);
                wait_cycles = wait_cycles + 1;
                if (wait_cycles > 100)
                    $fatal(1, "CSR read response timeout address=%03x",
                           address);
            end
            data = avs_csr_readdata;
        end
    endtask

    task automatic expect_csr(
        input logic [9:0] address,
        input logic [31:0] expected
    );
        logic [31:0] value;
        begin
            csr_read(address, value);
            if (value !== expected)
                $fatal(1,
                       "CSR mismatch address=%03x got=%08x expected=%08x",
                       address, value, expected);
        end
    endtask

    task automatic clear_command;
        integer index;
        begin
            for (index = 0; index < 16; index = index + 1)
                command_words[index] = 32'h0;
        end
    endtask

    task automatic submit_command;
        integer index;
        begin
            for (index = 0; index < 16; index = index + 1)
                csr_write(CSR_WORD_DIRECT_CMD, command_words[index], 4'hf);
        end
    endtask

    task automatic wait_command_count(input logic [31:0] target);
        integer poll_count;
        logic [31:0] value;
        begin
            poll_count = 0;
            value = 32'h0;
            while (value != target) begin
                csr_read(CSR_WORD_COMMAND_COUNT, value);
                poll_count = poll_count + 1;
                if (poll_count > 20000)
                    $fatal(1,
                           "command completion timeout target=%0d got=%0d",
                           target, value);
            end
        end
    endtask

    initial begin
        avs_csr_address = 10'h0;
        avs_csr_read = 1'b0;
        avs_csr_write = 1'b0;
        avs_csr_byteenable = 4'h0;
        avs_csr_writedata = 32'h0;
        gpu_cycle = 0;
        for (initialize_index = 0;
             initialize_index < 1048576;
             initialize_index = initialize_index + 1)
            ddr_memory[initialize_index] = 8'h00;
        for (initialize_index = 0;
             initialize_index < 256;
             initialize_index = initialize_index + 1)
            ddr_memory[COLORMAP_OFFSET + initialize_index] =
                initialize_index[7:0];
        ddr_memory[COLORMAP_OFFSET + 5] = 8'h2a;
        ddr_memory[SOURCE_OFFSET] = 8'h05;
        ddr_memory[STAGING_OFFSET + 5] = 8'h2a;
        ddr_memory[STAGING_OFFSET + 6] = 8'h2a;
        ddr_memory[STAGING_OFFSET + 9] = 8'h2a;
        ddr_memory[STAGING_OFFSET + 10] = 8'h2a;

        repeat (8) @(posedge gpu_clk);
        gpu_reset_n = 1'b1;
        repeat (4) @(posedge pixel_clk);
        pixel_reset_n = 1'b1;
        repeat (4) @(posedge gpu_clk);

        expect_csr(CSR_WORD_ID, DOOMGPU_DEVICE_ID);
        expect_csr(CSR_WORD_VERSION, DOOMGPU_ABI_VERSION);
        expect_csr(CSR_WORD_FEATURES, EXPECTED_FEATURES);
        expect_csr(CSR_WORD_BUILD_ID, TEST_BUILD_ID);

        csr_write(CSR_WORD_CONTROL, CONTROL_SOFT_RESET, 4'h1);
        csr_write(CSR_WORD_ARENA_BASE, ARENA_BASE, 4'hf);
        csr_write(CSR_WORD_ARENA_SIZE, ARENA_SIZE, 4'hf);
        csr_write(CSR_WORD_FRONT_OFFSET, FRONT_OFFSET, 4'hf);
        csr_write(CSR_WORD_BACK_OFFSET, BACK_OFFSET, 4'hf);
        csr_write(CSR_WORD_STRIDE, 32'd320, 4'hf);
        csr_write(CSR_WORD_SCAN_FORMAT, 32'd0, 4'hf);
        csr_write(CSR_WORD_IRQ_ENABLE, IRQ_FENCE | IRQ_ERROR, 4'hf);

        csr_write(CSR_WORD_PALETTE_INDEX, 32'h0000_002a, 4'h1);
        csr_write(CSR_WORD_PALETTE_DATA, 32'h00ff_0000, 4'h7);
        repeat (12) @(posedge pixel_clk);

        csr_write(CSR_WORD_CONTROL, CONTROL_RUN, 4'h1);

        clear_command();
        command_words[0] = 32'h0000_0402;
        command_words[1] = 32'h0000_1234;
        command_words[4] = 32'h0000_0000;
        command_words[5] = 32'h0001_0001;
        command_words[12] = 32'h0000_002a;
        submit_command();
        wait_command_count(32'd1);

        if (ddr_memory[FRONT_OFFSET] !== 8'h2a)
            $fatal(1, "basic engine did not commit DDR pixel got=%02x",
                   ddr_memory[FRONT_OFFSET]);
        if (dut.framebuffer_cache.memory[0] !== 8'h2a)
            $fatal(1, "basic engine write did not reach VGA cache");
        expect_csr(CSR_WORD_COMPLETED_FENCE, 32'h0000_1234);
        expect_csr(CSR_WORD_PIXEL_COUNT, 32'd1);
        expect_csr(CSR_WORD_IRQ_STATUS, IRQ_FENCE);
        if (!irq)
            $fatal(1, "fence IRQ did not assert");
        csr_write(CSR_WORD_IRQ_STATUS, IRQ_FENCE, 4'hf);

        clear_command();
        command_words[0] = 32'h0000_0404;
        command_words[1] = 32'h0000_5678;
        command_words[3] = SOURCE_OFFSET;
        command_words[4] = 32'h0000_0001;
        command_words[5] = 32'h0001_0001;
        command_words[7] = 32'h0000_0001;
        command_words[9] = 32'h0000_0000;
        command_words[11] = 32'h0000_0000;
        command_words[12] = COLORMAP_OFFSET;
        command_words[14] = 32'h0000_0001;
        submit_command();
        wait_command_count(32'd2);

        if (ddr_memory[FRONT_OFFSET + 1] !== 8'h2a)
            $fatal(1, "Doom column did not commit expected DDR pixel");
        if (dut.framebuffer_cache.memory[1] !== 8'h2a)
            $fatal(1, "Doom column write did not reach VGA cache");
        expect_csr(CSR_WORD_COMPLETED_FENCE, 32'h0000_5678);
        expect_csr(CSR_WORD_PIXEL_COUNT, 32'd2);
        expect_csr(CSR_WORD_ERROR, 32'h0);

        clear_command();
        command_words[0] = 32'h0000_0403;
        command_words[1] = 32'h0000_9abc;
        command_words[3] = STAGING_OFFSET;
        command_words[4] = 32'h0000_0002;
        command_words[5] = 32'h0002_0002;
        command_words[6] = 32'h0001_0001;
        command_words[7] = 32'h0000_0004;
        submit_command();
        wait_command_count(32'd3);

        if ((ddr_memory[FRONT_OFFSET + 2] !== 8'h2a) ||
            (ddr_memory[FRONT_OFFSET + 3] !== 8'h2a) ||
            (ddr_memory[FRONT_OFFSET + 322] !== 8'h2a) ||
            (ddr_memory[FRONT_OFFSET + 323] !== 8'h2a))
            $fatal(1, "COPY_RECT did not commit the expected DDR pixels");
        if ((dut.framebuffer_cache.memory[2] !== 8'h2a) ||
            (dut.framebuffer_cache.memory[3] !== 8'h2a) ||
            (dut.framebuffer_cache.memory[322] !== 8'h2a) ||
            (dut.framebuffer_cache.memory[323] !== 8'h2a))
            $fatal(1, "COPY_RECT writes did not reach VGA cache");
        expect_csr(CSR_WORD_COMPLETED_FENCE, 32'h0000_9abc);
        expect_csr(CSR_WORD_PIXEL_COUNT, 32'd6);
        expect_csr(CSR_WORD_ERROR, 32'h0);

        timeout = 0;
        while (!((dut.scan_y == 10'd40) &&
                 ((dut.scan_x == 10'd0) || (dut.scan_x == 10'd2)) &&
                 vga_blank_n && (vga_r == 8'hff) &&
                 (vga_g == 8'h00) && (vga_b == 8'h00))) begin
            @(posedge pixel_clk);
            #1;
            timeout = timeout + 1;
            if (timeout > 430000)
                $fatal(1,
                       "physical VGA datapath did not emit cached red pixel");
        end

        expect_csr(CSR_WORD_UNDERFLOW_COUNT, 32'h0);
        $display("DOOMGPU_PLATFORM_COMPONENT_PASS commands=3 pixels=6 vga_red=1 copy_rect=1");
        $finish;
    end

    initial begin
        #30ms;
        $fatal(1, "global platform-component timeout");
    end
endmodule
