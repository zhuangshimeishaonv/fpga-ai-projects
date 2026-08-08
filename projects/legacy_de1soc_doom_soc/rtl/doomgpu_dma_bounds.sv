module doomgpu_dma_bounds #(
    parameter integer ADDRESS_ALIGNMENT = 4,
    parameter integer LENGTH_ALIGNMENT  = 4
) (
    input  logic [31:0] arena_base,
    input  logic [31:0] arena_size,
    input  logic [31:0] request_offset,
    input  logic [31:0] request_length,
    input  logic        request_valid,
    input  logic        enforce_4k_boundary,

    output logic [31:0] physical_address,
    output logic [31:0] last_address,
    output logic        error,
    output logic        request_allowed,
    output logic [7:0]  error_flags
);
    timeunit 1ns;
    timeprecision 1ps;

    // error_flags is deliberately a bit mask so one malformed request cannot
    // hide another fault discovered during the same combinational check.
    import doomgpu_pkg::*;

    localparam logic [31:0] ADDRESS_ALIGNMENT_MASK =
        ADDRESS_ALIGNMENT - 1;
    localparam logic [31:0] LENGTH_ALIGNMENT_MASK =
        LENGTH_ALIGNMENT - 1;

    logic [32:0] offset_end_exclusive_wide;
    logic [33:0] physical_start_wide;
    logic [33:0] physical_last_wide;
    logic [31:0] physical_address_candidate;
    logic [31:0] last_address_candidate;

    assign offset_end_exclusive_wide =
        {1'b0, request_offset} + {1'b0, request_length};
    assign physical_start_wide =
        {2'b00, arena_base} + {2'b00, request_offset};

    // Avoid subtracting one from zero.  A zero-length request is rejected
    // independently, and this keeps all candidate outputs deterministic.
    assign physical_last_wide = (request_length == 32'd0) ?
        physical_start_wide :
        physical_start_wide + {2'b00, request_length} - 34'd1;

    assign physical_address_candidate = physical_start_wide[31:0];
    assign last_address_candidate = physical_last_wide[31:0];

    always_comb begin
        error_flags = 8'h00;

        error_flags[DMA_BOUNDS_ZERO_LENGTH_BIT] =
            (request_length == 32'd0);
        error_flags[DMA_BOUNDS_OFFSET_OVERFLOW_BIT] =
            offset_end_exclusive_wide[32];
        error_flags[DMA_BOUNDS_OUTSIDE_ARENA_BIT] =
            (offset_end_exclusive_wide > {1'b0, arena_size});
        error_flags[DMA_BOUNDS_BASE_OVERFLOW_BIT] =
            (physical_start_wide[33:32] != 2'b00);
        error_flags[DMA_BOUNDS_LAST_OVERFLOW_BIT] =
            (physical_last_wide[33:32] != 2'b00);
        error_flags[DMA_BOUNDS_ADDRESS_MISALIGNED_BIT] =
            ((physical_address_candidate & ADDRESS_ALIGNMENT_MASK) != 32'd0);
        error_flags[DMA_BOUNDS_LENGTH_MISALIGNED_BIT] =
            ((request_length & LENGTH_ALIGNMENT_MASK) != 32'd0);
        error_flags[DMA_BOUNDS_CROSSES_4K_BIT] = enforce_4k_boundary &&
            (physical_start_wide[33:12] != physical_last_wide[33:12]);

        error = |error_flags;
        request_allowed = request_valid && !error;

        // Invalid candidates are never allowed to escape toward a DMA master.
        if (error) begin
            physical_address = 32'd0;
            last_address = 32'd0;
        end else begin
            physical_address = physical_address_candidate;
            last_address = last_address_candidate;
        end
    end

    generate
        if ((ADDRESS_ALIGNMENT < 1) ||
            ((ADDRESS_ALIGNMENT & (ADDRESS_ALIGNMENT - 1)) != 0)) begin : g_bad_address_alignment
            initial $fatal(1,
                "ADDRESS_ALIGNMENT must be a positive power of two");
        end
        if ((LENGTH_ALIGNMENT < 1) ||
            ((LENGTH_ALIGNMENT & (LENGTH_ALIGNMENT - 1)) != 0)) begin : g_bad_length_alignment
            initial $fatal(1,
                "LENGTH_ALIGNMENT must be a positive power of two");
        end
    endgenerate
endmodule
