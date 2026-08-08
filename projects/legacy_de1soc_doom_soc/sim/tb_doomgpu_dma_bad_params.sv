module tb_doomgpu_dma_bad_params;
    timeunit 1ns;
    timeprecision 1ps;

    logic [31:0] physical_address;
    logic [31:0] last_address;
    logic error;
    logic request_allowed;
    logic [7:0] error_flags;

    doomgpu_dma_bounds #(
        .ADDRESS_ALIGNMENT(3),
        .LENGTH_ALIGNMENT(4)
    ) dut (
        .arena_base(32'h1000_0000),
        .arena_size(32'h0000_1000),
        .request_offset(32'h0),
        .request_length(32'h4),
        .request_valid(1'b1),
        .enforce_4k_boundary(1'b0),
        .physical_address,
        .last_address,
        .error,
        .request_allowed,
        .error_flags
    );

    initial begin
        #1;
        $display("DOOMGPU_DMA_BAD_PARAMS_GUARD_MISSING");
        $finish;
    end
endmodule
