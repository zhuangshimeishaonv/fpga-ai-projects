module tb_doomgpu_dma_bounds;
    timeunit 1ns;
    timeprecision 1ps;

    import doomgpu_pkg::*;

    localparam logic [7:0] FLAG_ZERO_LENGTH =
        8'h01 << DMA_BOUNDS_ZERO_LENGTH_BIT;
    localparam logic [7:0] FLAG_OFFSET_LENGTH_OVERFLOW =
        8'h01 << DMA_BOUNDS_OFFSET_OVERFLOW_BIT;
    localparam logic [7:0] FLAG_OUTSIDE_ARENA =
        8'h01 << DMA_BOUNDS_OUTSIDE_ARENA_BIT;
    localparam logic [7:0] FLAG_BASE_OFFSET_OVERFLOW =
        8'h01 << DMA_BOUNDS_BASE_OVERFLOW_BIT;
    localparam logic [7:0] FLAG_LAST_ADDRESS_OVERFLOW =
        8'h01 << DMA_BOUNDS_LAST_OVERFLOW_BIT;
    localparam logic [7:0] FLAG_ADDRESS_MISALIGNED =
        8'h01 << DMA_BOUNDS_ADDRESS_MISALIGNED_BIT;
    localparam logic [7:0] FLAG_LENGTH_MISALIGNED =
        8'h01 << DMA_BOUNDS_LENGTH_MISALIGNED_BIT;
    localparam logic [7:0] FLAG_CROSSES_4K =
        8'h01 << DMA_BOUNDS_CROSSES_4K_BIT;

    logic [31:0] arena_base;
    logic [31:0] arena_size;
    logic [31:0] request_offset;
    logic [31:0] request_length;
    logic        request_valid;
    logic        enforce_4k_boundary;
    logic [31:0] physical_address;
    logic [31:0] last_address;
    logic        error;
    logic        request_allowed;
    logic [7:0]  error_flags;

    logic [7:0] observed_flags;
    integer vector_count;
    integer random_index;
    integer page_words;
    integer random_seed;
    logic [31:0] seed_discard;
    logic [31:0] random_offset;
    logic [31:0] random_length;

    doomgpu_dma_bounds #(
        .ADDRESS_ALIGNMENT(4),
        .LENGTH_ALIGNMENT(4)
    ) dut (
        .arena_base,
        .arena_size,
        .request_offset,
        .request_length,
        .request_valid,
        .enforce_4k_boundary,
        .physical_address,
        .last_address,
        .error,
        .request_allowed,
        .error_flags
    );

    task automatic check_vector(
        input logic [31:0] test_base,
        input logic [31:0] test_size,
        input logic [31:0] test_offset,
        input logic [31:0] test_length,
        input logic        test_enforce_4k
    );
        logic [63:0] reference_offset_end;
        logic [63:0] reference_start;
        logic [63:0] reference_last;
        logic [7:0]  reference_flags;
        logic [31:0] reference_physical_address;
        logic [31:0] reference_last_address;
        logic        reference_error;
        begin
            reference_offset_end = {32'd0, test_offset} +
                                   {32'd0, test_length};
            reference_start = {32'd0, test_base} +
                              {32'd0, test_offset};
            if (test_length == 32'd0)
                reference_last = reference_start;
            else
                reference_last = reference_start +
                                 {32'd0, test_length} - 64'd1;

            reference_flags = 8'h00;
            reference_flags[0] = (test_length == 32'd0);
            reference_flags[1] = (reference_offset_end > 64'hffff_ffff);
            reference_flags[2] =
                (reference_offset_end > {32'd0, test_size});
            reference_flags[3] = (reference_start > 64'hffff_ffff);
            reference_flags[4] = (reference_last > 64'hffff_ffff);
            reference_flags[5] = ((reference_start[31:0] & 32'h3) != 0);
            reference_flags[6] = ((test_length & 32'h3) != 0);
            reference_flags[7] = test_enforce_4k &&
                (reference_start[63:12] != reference_last[63:12]);
            reference_error = |reference_flags;

            if (reference_error) begin
                reference_physical_address = 32'd0;
                reference_last_address = 32'd0;
            end else begin
                reference_physical_address = reference_start[31:0];
                reference_last_address = reference_last[31:0];
            end

            arena_base = test_base;
            arena_size = test_size;
            request_offset = test_offset;
            request_length = test_length;
            request_valid = 1'b1;
            enforce_4k_boundary = test_enforce_4k;
            #1;

            vector_count = vector_count + 1;
            observed_flags = observed_flags | error_flags;

            if (error_flags !== reference_flags)
                $fatal(1,
                       "flags mismatch vector=%0d base=%08x size=%08x offset=%08x length=%08x 4k=%0d got=%02x expected=%02x",
                       vector_count, test_base, test_size, test_offset,
                       test_length, test_enforce_4k, error_flags,
                       reference_flags);
            if (error !== reference_error)
                $fatal(1, "error mismatch vector=%0d got=%0d expected=%0d",
                       vector_count, error, reference_error);
            if (request_allowed !== !reference_error)
                $fatal(1,
                       "request gate mismatch vector=%0d allowed=%0d expected=%0d",
                       vector_count, request_allowed, !reference_error);
            if (physical_address !== reference_physical_address)
                $fatal(1,
                       "physical address mismatch vector=%0d got=%08x expected=%08x",
                       vector_count, physical_address,
                       reference_physical_address);
            if (last_address !== reference_last_address)
                $fatal(1,
                       "last address mismatch vector=%0d got=%08x expected=%08x",
                       vector_count, last_address, reference_last_address);
        end
    endtask

    initial begin
        arena_base = '0;
        arena_size = '0;
        request_offset = '0;
        request_length = '0;
        request_valid = 1'b0;
        enforce_4k_boundary = 1'b0;
        observed_flags = 8'h00;
        vector_count = 0;
        random_seed = 32'h4d41_2026;
        seed_discard = $urandom(random_seed);

        // Directed valid endpoints and exact-end-exclusive behavior.
        check_vector(32'h1000_0000, 32'h0000_1000,
                     32'h0000_0000, 32'h0000_0004, 1'b0);
        check_vector(32'h2000_0000, 32'h0000_0100,
                     32'h0000_00fc, 32'h0000_0004, 1'b0);
        check_vector(32'hffff_f000, 32'h0000_1000,
                     32'h0000_0ffc, 32'h0000_0004, 1'b1);
        check_vector(32'h1000_0000, 32'h0000_2000,
                     32'h0000_0800, 32'h0000_0800, 1'b1);

        // Every error class receives at least one directed stimulus.
        check_vector(32'h1000_0000, 32'h0000_1000,
                     32'h0000_0000, 32'h0000_0000, 1'b0);
        check_vector(32'h0000_0000, 32'hffff_ffff,
                     32'hffff_fffc, 32'h0000_0008, 1'b0);
        check_vector(32'h1000_0000, 32'h0000_1000,
                     32'h0000_0ffc, 32'h0000_0008, 1'b0);
        check_vector(32'hf000_0000, 32'h3000_0000,
                     32'h2000_0000, 32'h0000_0004, 1'b0);
        check_vector(32'hffff_fffc, 32'h0000_0008,
                     32'h0000_0000, 32'h0000_0008, 1'b0);
        check_vector(32'h1000_0000, 32'h0000_1000,
                     32'h0000_0002, 32'h0000_0004, 1'b0);
        check_vector(32'h1000_0000, 32'h0000_1000,
                     32'h0000_0000, 32'h0000_0002, 1'b0);
        check_vector(32'h1000_0000, 32'h0000_2000,
                     32'h0000_0ffc, 32'h0000_0008, 1'b1);
        check_vector(32'h1000_0000, 32'h0000_0000,
                     32'h0000_0000, 32'h0000_0004, 1'b0);

        // Uniform random vectors stress wraparound and interacting errors.
        for (random_index = 0; random_index < 10000;
             random_index = random_index + 1) begin
            check_vector($urandom, $urandom, $urandom, $urandom,
                         $urandom_range(1, 0));
        end

        // Constrained random vectors guarantee substantial valid coverage,
        // including requests ending on the last byte of a 4 KiB page.
        for (random_index = 0; random_index < 2000;
             random_index = random_index + 1) begin
            random_offset = ($urandom % 32'h0080_0000) & 32'hffff_fffc;
            page_words = (4096 - (random_offset & 32'h0000_0fff)) / 4;
            random_length = (($urandom % page_words) + 1) * 4;
            check_vector(32'h1000_0000, 32'h0080_0000,
                         random_offset, random_length, 1'b1);
        end

        if (observed_flags !== 8'hff)
            $fatal(1, "not every error flag was covered: observed=%02x",
                   observed_flags);

        // Explicitly guard the requested overflow/boundary requirements.
        if ((observed_flags & FLAG_ZERO_LENGTH) == 0 ||
            (observed_flags & FLAG_OFFSET_LENGTH_OVERFLOW) == 0 ||
            (observed_flags & FLAG_OUTSIDE_ARENA) == 0 ||
            (observed_flags & FLAG_BASE_OFFSET_OVERFLOW) == 0 ||
            (observed_flags & FLAG_LAST_ADDRESS_OVERFLOW) == 0 ||
            (observed_flags & FLAG_ADDRESS_MISALIGNED) == 0 ||
            (observed_flags & FLAG_LENGTH_MISALIGNED) == 0 ||
            (observed_flags & FLAG_CROSSES_4K) == 0)
            $fatal(1, "required error coverage is incomplete");

        request_valid = 1'b0;
        arena_base = 32'h1000_0000;
        arena_size = 32'h0000_1000;
        request_offset = 32'h0;
        request_length = 32'h4;
        #1;
        if (error || request_allowed)
            $fatal(1, "an idle valid address escaped the DMA request gate");

        request_length = 32'h0;
        #1;
        if (!error || request_allowed)
            $fatal(1,
                   "idle malformed diagnostics incorrectly allowed a request");

        $display("DOOMGPU_DMA_BOUNDS_PASS vectors=%0d seed=%08x",
                 vector_count, random_seed);
        $finish;
    end
endmodule
