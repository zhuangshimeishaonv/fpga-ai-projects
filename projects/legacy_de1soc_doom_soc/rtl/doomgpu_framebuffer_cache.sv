// 64 KiB indexed-framebuffer mirror.  The GPU commits bytes in its clock
// domain, while the VGA pipeline performs deterministic one-cycle reads in
// the pixel-clock domain.  The two ports never depend on a raw multi-bit CDC.
module doomgpu_framebuffer_cache (
    input  logic        write_clk,
    input  logic        write_valid,
    input  logic [15:0] write_address,
    input  logic [7:0]  write_data,

    input  logic        read_clk,
    input  logic        read_reset_n,
    input  logic        read_request_valid,
    input  logic [15:0] read_request_address,
    output logic        read_response_valid,
    output logic [7:0]  read_response_data
);
    timeunit 1ns;
    timeprecision 1ps;

`ifdef DOOMGPU_QUARTUS_SYNTHESIS
    // Explicit primitive avoids version-dependent inference differences for
    // a 64 KiB mixed-clock framebuffer. Port B has one-cycle address latency.
    wire [7:0] ram_read_data;
    assign read_response_data = ram_read_data;

    altsyncram framebuffer_m10k (
        .address_a       (write_address),
        .address_b       (read_request_address),
        .clock0          (write_clk),
        .clock1          (read_clk),
        .data_a          (write_data),
        .wren_a          (write_valid),
        .rden_b          (read_request_valid),
        .q_b             (ram_read_data),
        .aclr0           (1'b0),
        .aclr1           (1'b0),
        .addressstall_a  (1'b0),
        .addressstall_b  (1'b0),
        .byteena_a       (1'b1),
        .byteena_b       (1'b1),
        .clocken0        (1'b1),
        .clocken1        (1'b1),
        .clocken2        (1'b1),
        .clocken3        (1'b1),
        .data_b          (8'b0),
        .eccstatus       (),
        .q_a             (),
        .rden_a          (1'b1),
        .wren_b          (1'b0)
    );
    defparam framebuffer_m10k.address_reg_b = "CLOCK1";
    defparam framebuffer_m10k.clock_enable_input_a = "BYPASS";
    defparam framebuffer_m10k.clock_enable_input_b = "BYPASS";
    defparam framebuffer_m10k.clock_enable_output_b = "BYPASS";
    defparam framebuffer_m10k.intended_device_family = "Cyclone V";
    defparam framebuffer_m10k.lpm_type = "altsyncram";
    defparam framebuffer_m10k.numwords_a = 65536;
    defparam framebuffer_m10k.numwords_b = 65536;
    defparam framebuffer_m10k.operation_mode = "DUAL_PORT";
    defparam framebuffer_m10k.outdata_reg_b = "UNREGISTERED";
    defparam framebuffer_m10k.power_up_uninitialized = "TRUE";
    defparam framebuffer_m10k.read_during_write_mode_mixed_ports = "DONT_CARE";
    defparam framebuffer_m10k.width_a = 8;
    defparam framebuffer_m10k.width_b = 8;
    defparam framebuffer_m10k.widthad_a = 16;
    defparam framebuffer_m10k.widthad_b = 16;
    defparam framebuffer_m10k.width_byteena_a = 1;
    defparam framebuffer_m10k.width_byteena_b = 1;
`else
    logic [7:0] memory [0:65535];

    always @(posedge write_clk) begin
        if (write_valid)
            memory[write_address] <= write_data;
    end

    always @(posedge read_clk)
        read_response_data <= memory[read_request_address];
`endif

    always @(posedge read_clk or negedge read_reset_n) begin
        if (!read_reset_n)
            read_response_valid <= 1'b0;
        else
            read_response_valid <= read_request_valid;
    end
endmodule
