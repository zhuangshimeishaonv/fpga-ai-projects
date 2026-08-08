`timescale 1ns/1ps

module tb_voxel_geometry_frontend;
    logic clk = 0;
    logic reset_n = 0;
    logic in_valid;
    logic in_ready;
    logic [7:0] in_opcode;
    logic [15:0] in_length_bytes;
    logic [511:0] in_data;
    logic out_valid;
    logic out_ready = 0;
    logic [7:0] out_opcode;
    logic [15:0] out_length_bytes;
    logic [511:0] out_data;
    logic busy;
    integer timeout;

    always #5 clk = ~clk;

    voxel_geometry_frontend dut (
        .clk(clk), .reset_n(reset_n),
        .in_valid(in_valid), .in_ready(in_ready),
        .in_opcode(in_opcode), .in_length_bytes(in_length_bytes),
        .in_data(in_data),
        .out_valid(out_valid), .out_ready(out_ready),
        .out_opcode(out_opcode), .out_length_bytes(out_length_bytes),
        .out_data(out_data), .busy(busy)
    );

    task automatic send_command(
        input logic [7:0] opcode,
        input logic [15:0] length_bytes,
        input logic [511:0] data
    );
        begin
            while (!in_ready) @(posedge clk);
            in_opcode = opcode;
            in_length_bytes = length_bytes;
            in_data = data;
            in_valid = 1;
            @(posedge clk);
            in_valid = 0;
        end
    endtask

    initial begin
        logic [511:0] command;

        in_valid = 0;
        in_opcode = 0;
        in_length_bytes = 0;
        in_data = 0;
        repeat (4) @(posedge clk);
        reset_n = 1;

        /* Non-geometry traffic must remain bit exact. */
        command = 512'h1234_5678;
        send_command(8'h21, 16, command);
        @(posedge clk);
        if (!out_valid || out_opcode != 8'h21 ||
            out_length_bytes != 16 || out_data != command)
            $fatal(1, "legacy pass-through failed");
        out_ready = 1;
        @(posedge clk);
        out_ready = 0;

        /* Default identity matrix, focal=1.0, centre=(160,120). */
        command = 0;
        command[47:32] = -16'sd8192;  /* -32.0 */
        command[63:48] = -16'sd4096;  /* -16.0 */
        command[79:64] = 16'sd1024;   /* z=4.0 */
        command[95:80] = 16'sd8192;
        command[111:96] = -16'sd4096;
        command[127:112] = 16'sd1024;
        command[143:128] = 16'sd0;
        command[159:144] = 16'sd8192;
        command[175:160] = 16'sd1024;
        command[191:176] = 16'hf81f;
        send_command(8'h43, 32, command);

        timeout = 0;
        while (!out_valid && timeout < 100) begin
            timeout = timeout + 1;
            @(posedge clk);
        end
        if (!out_valid)
            $fatal(1, "3D triangle timed out");
        if (out_opcode != 8'h20 || out_length_bytes != 32)
            $fatal(1, "wrong emitted command header");
        if ($signed(out_data[47:32]) != 152 ||
            $signed(out_data[63:48]) != 124 ||
            $signed(out_data[79:64]) != 167 ||
            $signed(out_data[95:80]) != 124 ||
            $signed(out_data[111:96]) != 160 ||
            $signed(out_data[127:112]) != 113)
            $fatal(1, "projection mismatch %0d,%0d %0d,%0d %0d,%0d",
                   $signed(out_data[47:32]), $signed(out_data[63:48]),
                   $signed(out_data[79:64]), $signed(out_data[95:80]),
                   $signed(out_data[111:96]), $signed(out_data[127:112]));
        if (out_data[239:224] != 16'hf81f)
            $fatal(1, "triangle color mismatch");

        out_ready = 1;
        $display("VOXEL_GEOMETRY_FRONTEND_SIM_PASS cycles=%0d", timeout);
        $finish;
    end
endmodule
