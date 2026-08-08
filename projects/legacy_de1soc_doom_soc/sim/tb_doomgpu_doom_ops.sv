module tb_doomgpu_doom_ops;
    timeunit 1ns;
    timeprecision 1ps;

    import doomgpu_pkg::*;

    localparam int unsigned ARENA_BYTES = 32'h0009_0000;
    localparam logic [31:0] FRONT_OFFSET = 32'h0004_0000;
    localparam logic [31:0] BACK_OFFSET  = 32'h0005_0000;
    localparam logic [31:0] FRAME_STRIDE = 32'h0000_0140;
    localparam logic [31:0] COLORMAP_OFFSET = 32'h0007_0000;
    localparam logic [31:0] TRANSLATION_OFFSET = 32'h0007_0100;
    localparam logic [31:0] FUZZ_MAP_OFFSET = 32'h0007_0200;
    localparam logic [31:0] FLAT_OFFSET = 32'h0008_1000;

    logic clk;
    logic reset_n;
    logic clear;
    logic command_valid;
    logic command_ready;
    logic [511:0] command_data;
    logic mem_req_valid;
    logic mem_req_ready;
    logic mem_req_write;
    logic [31:0] mem_req_offset;
    logic [7:0] mem_req_wdata;
    logic mem_rsp_valid;
    logic [7:0] mem_rsp_data;
    logic mem_rsp_error;
    logic completion_valid;
    logic completion_ready;
    logic [31:0] completion_fence;
    logic [31:0] completion_pixels;
    logic [7:0] completion_error;
    logic completion_irq;
    logic busy;
    logic halted;

    reg [7:0] arena [0:ARENA_BYTES-1];
    logic [31:0] lfsr;
    logic read_pending;
    logic [31:0] pending_read_offset;
    integer read_delay;
    integer request_handshakes;
    integer write_handshakes;
    integer request_stall_cycles;
    integer delayed_read_count;
    integer timeout_count;
    integer i;
    integer probe_q;
    integer probe_height;
    integer probe_remainder;
    logic [7:0] probe_value;
    logic forbid_memory_requests;
    logic force_next_read_delay;
    logic stalled_request_active;
    logic stalled_request_write;
    logic [31:0] stalled_request_offset;
    logic [7:0] stalled_request_wdata;

    always #5 clk = ~clk;

    doomgpu_doom_ops dut (
        .clk,
        .reset_n,
        .clear,
        .command_valid,
        .command_ready,
        .command_data,
        .arena_size(32'(ARENA_BYTES)),
        .front_offset(FRONT_OFFSET),
        .back_offset(BACK_OFFSET),
        .stride(FRAME_STRIDE),
        .mem_req_valid,
        .mem_req_ready,
        .mem_req_write,
        .mem_req_offset,
        .mem_req_wdata,
        .mem_rsp_valid,
        .mem_rsp_data,
        .mem_rsp_error,
        .completion_valid,
        .completion_ready,
        .completion_fence,
        .completion_pixels,
        .completion_error,
        .completion_irq,
        .busy,
        .halted
    );

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            lfsr <= 32'h1ace_b00c;
            mem_req_ready <= 1'b0;
            mem_rsp_valid <= 1'b0;
            mem_rsp_data <= 8'd0;
            mem_rsp_error <= 1'b0;
            read_pending <= 1'b0;
            pending_read_offset <= 32'd0;
            read_delay <= 0;
            request_handshakes <= 0;
            write_handshakes <= 0;
            request_stall_cycles <= 0;
            delayed_read_count <= 0;
            force_next_read_delay <= 1'b0;
            stalled_request_active <= 1'b0;
            stalled_request_write <= 1'b0;
            stalled_request_offset <= 32'd0;
            stalled_request_wdata <= 8'd0;
        end else begin
            lfsr <= {lfsr[30:0],
                     lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0]};
            mem_req_ready <= lfsr[0] | lfsr[4];
            mem_rsp_valid <= 1'b0;
            mem_rsp_error <= 1'b0;

            if (stalled_request_active && !clear) begin
                if (!mem_req_valid ||
                    (mem_req_write !== stalled_request_write) ||
                    (mem_req_offset !== stalled_request_offset) ||
                    (mem_req_wdata !== stalled_request_wdata))
                    $fatal(1, "memory request changed while backpressured");
            end
            stalled_request_active <= mem_req_valid && !mem_req_ready;
            stalled_request_write <= mem_req_write;
            stalled_request_offset <= mem_req_offset;
            stalled_request_wdata <= mem_req_wdata;

            if (mem_req_valid && !mem_req_ready)
                request_stall_cycles <= request_stall_cycles + 1;

            if (mem_req_valid) begin
                if (mem_req_offset >= ARENA_BYTES)
                    $fatal(1, "out-of-arena request offset=%08x",
                           mem_req_offset);
                if (forbid_memory_requests)
                    $fatal(1, "invalid command exposed a memory request");
            end

            if (mem_req_valid && mem_req_ready) begin
                request_handshakes <= request_handshakes + 1;
                if (mem_req_write) begin
                    arena[mem_req_offset] <= mem_req_wdata;
                    write_handshakes <= write_handshakes + 1;
                end else begin
                    if (read_pending)
                        $fatal(1, "DUT issued more than one outstanding read");
                    read_pending <= 1'b1;
                    pending_read_offset <= mem_req_offset;
                    if (force_next_read_delay) begin
                        read_delay <= 7;
                        force_next_read_delay <= 1'b0;
                    end else begin
                        read_delay <= lfsr[7:5];
                    end
                    if (force_next_read_delay || (lfsr[7:5] != 3'd0))
                        delayed_read_count <= delayed_read_count + 1;
                end
            end

            if (read_pending) begin
                if (read_delay == 0) begin
                    mem_rsp_valid <= 1'b1;
                    mem_rsp_data <= arena[pending_read_offset];
                    mem_rsp_error <= 1'b0;
                    read_pending <= 1'b0;
                end else begin
                    read_delay <= read_delay - 1;
                end
            end
        end
    end

    task automatic clear_command;
        begin
            command_data = 512'd0;
        end
    endtask

    task automatic put_word(
        input integer word_index,
        input logic [31:0] value
    );
        begin
            command_data[word_index * 32 +: 32] = value;
        end
    endtask

    task automatic submit_command;
        begin
            do @(negedge clk); while (!command_ready);
            command_valid = 1'b1;
            @(negedge clk);
            command_valid = 1'b0;
        end
    endtask

    task automatic expect_completion(
        input logic [31:0] expected_fence,
        input logic [31:0] expected_pixels,
        input logic [7:0] expected_error,
        input logic expected_irq
    );
        begin
            timeout_count = 0;
            while (!completion_valid) begin
                @(negedge clk);
                timeout_count = timeout_count + 1;
                if (timeout_count > 200000)
                    $fatal(1, "timeout waiting for completion fence=%08x",
                           expected_fence);
            end
            if (completion_fence !== expected_fence)
                $fatal(1, "fence mismatch got=%08x expected=%08x",
                       completion_fence, expected_fence);
            if (completion_pixels !== expected_pixels)
                $fatal(1, "pixel count mismatch got=%0d expected=%0d",
                       completion_pixels, expected_pixels);
            if (completion_error !== expected_error)
                $fatal(1, "error mismatch got=%0d expected=%0d",
                       completion_error, expected_error);
            if (completion_irq !== expected_irq)
                $fatal(1, "IRQ mismatch got=%0d expected=%0d",
                       completion_irq, expected_irq);
            @(negedge clk);
        end
    endtask

    task automatic recover_from_error;
        begin
            if (!halted || busy || command_ready || completion_valid)
                $fatal(1, "error completion did not enter fail-stop state");
            clear = 1'b1;
            @(posedge clk);
            @(negedge clk);
            clear = 1'b0;
            repeat (2) @(negedge clk);
            if (halted || busy || !command_ready || completion_valid ||
                (completion_error !== ERR_NONE))
                $fatal(1, "clear did not recover fail-stop state");
        end
    endtask

    task automatic build_column_c1;
        begin
            clear_command();
            put_word(0,  32'h0000_0004);
            put_word(1,  32'h0000_0011);
            put_word(2,  32'h0000_0000);
            put_word(3,  32'h0008_0000);
            put_word(4,  32'h0014_000a);
            put_word(5,  32'h0003_0001);
            put_word(6,  32'h0000_0000);
            put_word(7,  32'h0000_0001);
            put_word(8,  32'h0000_0000);
            put_word(9,  32'h007f_8000);
            put_word(10, 32'h0000_0000);
            put_word(11, 32'h0001_0000);
            put_word(12, 32'h0007_0000);
            put_word(13, 32'h0000_0000);
            put_word(14, 32'h0000_0080);
            put_word(15, 32'h0000_0000);
        end
    endtask

    task automatic build_column_c2;
        begin
            clear_command();
            put_word(0,  32'h0000_0104);
            put_word(1,  32'h0000_0012);
            put_word(3,  32'h0008_0000);
            put_word(4,  32'h00c6_013f);
            put_word(5,  32'h0004_0001);
            put_word(7,  32'h0000_0001);
            put_word(9,  32'hffff_8000);
            put_word(11, 32'h0001_0000);
            put_word(12, 32'h0007_0000);
            put_word(14, 32'h0000_0003);
        end
    endtask

    task automatic build_translated_t1;
        begin
            clear_command();
            put_word(0,  32'h0000_0305);
            put_word(1,  32'h0000_0021);
            put_word(3,  32'h0008_0080);
            put_word(4,  32'h0005_0004);
            put_word(5,  32'h0003_0001);
            put_word(7,  32'h0000_0001);
            put_word(9,  32'h0000_0000);
            put_word(11, 32'h0001_0000);
            put_word(12, 32'h0007_0000);
            put_word(13, 32'h0007_0100);
            put_word(14, 32'h0000_0000);
        end
    endtask

    task automatic build_translated_t2;
        begin
            clear_command();
            put_word(0,  32'h0000_0005);
            put_word(1,  32'h0000_0022);
            put_word(3,  32'h0008_0002);
            put_word(4,  32'h0008_0007);
            put_word(5,  32'h0002_0001);
            put_word(7,  32'h0000_0001);
            put_word(9,  32'hffff_0000);
            put_word(11, 32'h0001_0000);
            put_word(12, 32'h0007_0000);
            put_word(13, 32'h0007_0100);
            put_word(14, 32'h0000_0000);
        end
    endtask

    task automatic build_fuzz_f1;
        begin
            clear_command();
            put_word(0,  32'h0000_0006);
            put_word(1,  32'h0000_0031);
            put_word(3,  32'h0007_0200);
            put_word(4,  32'h0000_0064);
            put_word(5,  32'h0004_0001);
            put_word(12, 32'h0000_0000);
        end
    endtask

    task automatic build_fuzz_f2;
        begin
            clear_command();
            put_word(0,  32'h0000_0106);
            put_word(1,  32'h0000_0032);
            put_word(3,  32'h0007_0200);
            put_word(4,  32'h00c5_0032);
            put_word(5,  32'h0003_0001);
            put_word(12, 32'h0000_0030);
        end
    endtask

    task automatic build_span_s1;
        begin
            clear_command();
            put_word(0,  32'h0000_0007);
            put_word(1,  32'h0000_0041);
            put_word(3,  32'h0008_1000);
            put_word(4,  32'h0003_0002);
            put_word(5,  32'h0001_0003);
            put_word(7,  32'h0000_0040);
            put_word(8,  32'h003f_8000);
            put_word(9,  32'h003e_0000);
            put_word(10, 32'h0001_0000);
            put_word(11, 32'h0001_0000);
            put_word(12, 32'h0007_0000);
            put_word(14, 32'h0000_0000);
        end
    endtask

    task automatic build_span_s2;
        begin
            clear_command();
            put_word(0,  32'h0000_0007);
            put_word(1,  32'h0000_0042);
            put_word(3,  32'h0008_1000);
            put_word(4,  32'h0000_0000);
            put_word(5,  32'h0001_0002);
            put_word(7,  32'h0000_0040);
            put_word(8,  32'h0000_ffc0);
            put_word(9,  32'h003f_ffc0);
            put_word(10, 32'h0000_0000);
            put_word(11, 32'h0000_0040);
            put_word(12, 32'h0007_0000);
            put_word(14, 32'h0000_0001);
        end
    endtask

    task automatic build_modulo_probe(
        input integer signed_q,
        input integer texture_height,
        input logic [31:0] fence
    );
        begin
            clear_command();
            put_word(0,  32'h0000_0004);
            put_word(1,  fence);
            put_word(3,  32'h0008_0000);
            put_word(4,  32'h001e_0014);
            put_word(5,  32'h0001_0001);
            put_word(7,  32'h0000_0001);
            put_word(9,  signed_q * 32'sh0001_0000);
            put_word(11, 32'h0000_0000);
            put_word(12, 32'h0007_0000);
            put_word(14, texture_height);
        end
    endtask

    initial begin
        clk = 1'b0;
        reset_n = 1'b0;
        clear = 1'b0;
        command_valid = 1'b0;
        command_data = 512'd0;
        completion_ready = 1'b1;
        forbid_memory_requests = 1'b0;

        for (i = 0; i < ARENA_BYTES; i = i + 1)
            arena[i] = 8'd0;
        for (i = 0; i < 256; i = i + 1) begin
            arena[COLORMAP_OFFSET + i] = i[7:0];
            arena[TRANSLATION_OFFSET + i] = i[7:0];
            arena[FUZZ_MAP_OFFSET + i] = i[7:0];
        end

        repeat (5) @(posedge clk);
        reset_n = 1'b1;
        repeat (3) @(negedge clk);

        // C1: 128-high wrap at 127.5.
        arena[32'h0008_007f] = 8'h11;
        arena[32'h0008_0000] = 8'h22;
        arena[32'h0008_0001] = 8'h33;
        build_column_c1();
        submit_command();
        expect_completion(32'h11, 32'd3, ERR_NONE, 1'b0);
        if ((arena[32'h0004_190a] !== 8'h11) ||
            (arena[32'h0004_1a4a] !== 8'h22) ||
            (arena[32'h0004_1b8a] !== 8'h33))
            $fatal(1, "C1 wrap vector mismatch");

        // C2: arithmetic shift, floor-mod, bottom clipping, back buffer.
        arena[32'h0008_0002] = 8'ha2;
        arena[32'h0008_0000] = 8'ha0;
        build_column_c2();
        submit_command();
        expect_completion(32'h12, 32'd2, ERR_NONE, 1'b0);
        if ((arena[32'h0005_f8bf] !== 8'ha2) ||
            (arena[32'h0005_f9ff] !== 8'ha0))
            $fatal(1, "C2 negative-frac/clipping vector mismatch");

        // T1: transparent zero is tested before translation.
        arena[32'h0008_0080] = 8'h00;
        arena[32'h0008_0081] = 8'h70;
        arena[32'h0008_0082] = 8'h71;
        arena[TRANSLATION_OFFSET + 8'h00] = 8'h55;
        arena[COLORMAP_OFFSET + 8'h55] = 8'ha5;
        arena[TRANSLATION_OFFSET + 8'h70] = 8'h20;
        arena[COLORMAP_OFFSET + 8'h20] = 8'hd0;
        arena[TRANSLATION_OFFSET + 8'h71] = 8'h21;
        arena[COLORMAP_OFFSET + 8'h21] = 8'hd1;
        arena[32'h0005_0644] = 8'hee;
        build_translated_t1();
        submit_command();
        expect_completion(32'h21, 32'd2, ERR_NONE, 1'b0);
        if ((arena[32'h0005_0644] !== 8'hee) ||
            (arena[32'h0005_0784] !== 8'hd0) ||
            (arena[32'h0005_08c4] !== 8'hd1))
            $fatal(1, "T1 translation/transparency vector mismatch");

        // T2: no-wrap source origin permits a valid negative index.
        arena[32'h0008_0001] = 8'h10;
        arena[32'h0008_0002] = 8'h11;
        arena[TRANSLATION_OFFSET + 8'h10] = 8'h90;
        arena[COLORMAP_OFFSET + 8'h90] = 8'he0;
        arena[TRANSLATION_OFFSET + 8'h11] = 8'h91;
        arena[COLORMAP_OFFSET + 8'h91] = 8'he1;
        build_translated_t2();
        submit_command();
        expect_completion(32'h22, 32'd2, ERR_NONE, 1'b0);
        if ((arena[32'h0004_0a07] !== 8'he0) ||
            (arena[32'h0004_0b47] !== 8'he1))
            $fatal(1, "T2 signed source-address vector mismatch");

        // F1: top clip and read-after-write dependency at phase 1.
        for (i = 0; i < 256; i = i + 1)
            arena[FUZZ_MAP_OFFSET + i] = (i + 16) & 8'hff;
        arena[32'h0004_01a4] = 8'h01;
        arena[32'h0004_02e4] = 8'h02;
        arena[32'h0004_0424] = 8'h03;
        arena[32'h0004_0564] = 8'h04;
        build_fuzz_f1();
        submit_command();
        expect_completion(32'h31, 32'd3, ERR_NONE, 1'b0);
        if ((arena[32'h0004_01a4] !== 8'h12) ||
            (arena[32'h0004_02e4] !== 8'h22) ||
            (arena[32'h0004_0424] !== 8'h14))
            $fatal(1, "F1 clipping/RAW vector mismatch");

        // F2: bottom clip and phase 49-to-0 wrap.
        for (i = 0; i < 256; i = i + 1)
            arena[FUZZ_MAP_OFFSET + i] = i[7:0] ^ 8'hff;
        arena[32'h0005_f532] = 8'h20;
        arena[32'h0005_f8f2] = 8'h30;
        build_fuzz_f2();
        submit_command();
        expect_completion(32'h32, 32'd2, ERR_NONE, 1'b0);
        if ((arena[32'h0005_f672] !== 8'hdf) ||
            (arena[32'h0005_f7b2] !== 8'hcf))
            $fatal(1, "F2 phase-wrap vector mismatch");

        // S1: independent full 16.16 accumulators.
        arena[32'h0008_1fbf] = 8'h41;
        arena[32'h0008_1fc0] = 8'h42;
        arena[32'h0008_1001] = 8'h43;
        build_span_s1();
        submit_command();
        expect_completion(32'h41, 32'd3, ERR_NONE, 1'b0);
        if ((arena[32'h0004_03c2] !== 8'h41) ||
            (arena[32'h0004_03c3] !== 8'h42) ||
            (arena[32'h0004_03c4] !== 8'h43))
            $fatal(1, "S1 full-16.16 vector mismatch");

        // S2: Chocolate packed 6.10, including low-to-high carry.
        arena[32'h0008_1fc0] = 8'haa;
        arena[32'h0008_1001] = 8'hbb;
        arena[32'h0008_1000] = 8'hcc;
        build_span_s2();
        submit_command();
        expect_completion(32'h42, 32'd2, ERR_NONE, 1'b0);
        if ((arena[32'h0004_0000] !== 8'haa) ||
            (arena[32'h0004_0001] !== 8'hbb))
            $fatal(1, "S2 packed-carry vector mismatch");

        // Cross-check the sequential floor-mod engine over signed endpoints,
        // exact divisions, non-powers-of-two and arbitrary 16-bit heights.
        for (i = 0; i < 256; i = i + 1)
            arena[COLORMAP_OFFSET + i] = i[7:0];
        for (i = 0; i < 96; i = i + 1) begin
            case (i)
                0:  begin probe_q = -32768; probe_height = 1; end
                1:  begin probe_q = -32768; probe_height = 65535; end
                2:  begin probe_q = -32767; probe_height = 65535; end
                3:  begin probe_q = -129;   probe_height = 128; end
                4:  begin probe_q = -128;   probe_height = 128; end
                5:  begin probe_q = -127;   probe_height = 128; end
                6:  begin probe_q = -1;     probe_height = 3; end
                7:  begin probe_q = 0;      probe_height = 65535; end
                8:  begin probe_q = 1;      probe_height = 65535; end
                9:  begin probe_q = 32767;  probe_height = 65535; end
                10: begin probe_q = 32767;  probe_height = 1; end
                11: begin probe_q = -32768; probe_height = 32768; end
                12: begin probe_q = -32767; probe_height = 32768; end
                13: begin probe_q = 32767;  probe_height = 32768; end
                14: begin probe_q = -12345; probe_height = 257; end
                15: begin probe_q = 12345;  probe_height = 129; end
                default: begin
                    probe_q = ((i * 7919 + 12345) & 16'hffff);
                    if (probe_q >= 32768)
                        probe_q = probe_q - 65536;
                    probe_height = ((i * 40503 + 17) & 16'hffff);
                    if (probe_height == 0)
                        probe_height = 65535;
                end
            endcase

            probe_remainder = probe_q % probe_height;
            if (probe_remainder < 0)
                probe_remainder = probe_remainder + probe_height;
            probe_value = ((i * 37 + 1) & 8'hff);
            if (probe_value == 8'd0)
                probe_value = 8'h5a;
            arena[32'h0008_0000 + probe_remainder] = probe_value;
            build_modulo_probe(probe_q, probe_height, 32'h0000_0100 + i);
            submit_command();
            expect_completion(32'h0000_0100 + i, 32'd1,
                              ERR_NONE, 1'b0);
            if (arena[32'h0004_2594] !== probe_value)
                $fatal(1,
                       "floor-mod mismatch q=%0d h=%0d expected_index=%0d",
                       probe_q, probe_height, probe_remainder);
        end

        // Clear may abort a command with one read already in flight.  The
        // unit must drain that stale response before advertising ready.
        build_column_c1();
        put_word(1, 32'h0000_0080);
        force_next_read_delay = 1'b1;
        submit_command();
        timeout_count = 0;
        while (!read_pending) begin
            @(negedge clk);
            timeout_count = timeout_count + 1;
            if (timeout_count > 1000)
                $fatal(1, "clear test never launched its source read");
        end
        clear = 1'b1;
        @(posedge clk);
        @(negedge clk);
        clear = 1'b0;
        timeout_count = 0;
        while (!command_ready) begin
            @(negedge clk);
            timeout_count = timeout_count + 1;
            if (timeout_count > 1000)
                $fatal(1, "clear did not drain the outstanding read");
        end
        if (completion_valid || halted || busy)
            $fatal(1, "clear produced a completion or fail-stop state");

        // A late no-wrap source overflow must be caught by dry-run before
        // any read or write request becomes visible.
        clear_command();
        put_word(0,  32'h0000_0004);
        put_word(1,  32'h0000_0090);
        put_word(3,  ARENA_BYTES - 1);
        put_word(4,  32'h0000_0000);
        put_word(5,  32'h0002_0001);
        put_word(7,  32'h0000_0001);
        put_word(9,  32'h0000_0000);
        put_word(11, 32'h0001_0000);
        put_word(12, COLORMAP_OFFSET);
        put_word(14, 32'h0000_0000);
        forbid_memory_requests = 1'b1;
        submit_command();
        expect_completion(32'h90, 32'd0, ERR_DMA_BOUNDS, 1'b0);
        forbid_memory_requests = 1'b0;
        recover_from_error();

        // Error precedence: bad flags precede reserved words and dimensions.
        clear_command();
        put_word(0, 32'h0000_0206);
        put_word(1, 32'h0000_0091);
        put_word(3, FUZZ_MAP_OFFSET);
        put_word(4, 32'h0000_0000);
        put_word(5, 32'h0000_0000);
        put_word(15, 32'h0000_0001);
        forbid_memory_requests = 1'b1;
        submit_command();
        expect_completion(32'h91, 32'd0, ERR_BAD_FLAGS, 1'b0);
        forbid_memory_requests = 1'b0;
        recover_from_error();

        // A misaligned fixed table is a DMA_BOUNDS error with zero traffic.
        build_column_c1();
        put_word(1, 32'h0000_0092);
        put_word(12, COLORMAP_OFFSET + 1);
        forbid_memory_requests = 1'b1;
        submit_command();
        expect_completion(32'h92, 32'd0, ERR_DMA_BOUNDS, 1'b0);
        forbid_memory_requests = 1'b0;
        recover_from_error();

        if (request_stall_cycles == 0)
            $fatal(1, "random request backpressure was not exercised");
        if (delayed_read_count == 0)
            $fatal(1, "random read latency was not exercised");
        if (read_pending || mem_rsp_valid || busy || halted ||
            !command_ready)
            $fatal(1, "DUT or memory model did not return to idle");

        $display("DOOMGPU_DOOM_OPS_PASS requests=%0d writes=%0d stalls=%0d delayed_reads=%0d",
                 request_handshakes, write_handshakes,
                 request_stall_cycles, delayed_read_count);
        $finish;
    end
endmodule
