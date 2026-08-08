`timescale 1ns/1ps

module tb_channel_model_engine;
    logic clk = 0;
    logic reset_n = 0;
    logic [5:0] avs_address;
    logic avs_read;
    logic avs_write;
    logic [31:0] avs_writedata;
    logic [3:0] avs_byteenable = 4'hf;
    logic [31:0] avs_readdata;
    logic avs_waitrequest;
    integer lane;
    integer timeout;
    logic [31:0] value;
    logic signed [63:0] dot_value;
    logic signed [31:0] direct_cos;
    logic signed [31:0] direct_sin;
    logic signed [31:0] batch_cos;
    logic signed [31:0] batch_sin;

    always #2.5 clk = ~clk;

    channel_model_engine dut (
        .clk, .reset_n, .avs_address, .avs_read, .avs_write,
        .avs_writedata, .avs_byteenable, .avs_readdata,
        .avs_waitrequest
    );

    task automatic csr_write(input [5:0] address, input [31:0] data);
        begin
            @(negedge clk);
            avs_address = address;
            avs_writedata = data;
            avs_write = 1;
            @(negedge clk);
            avs_write = 0;
        end
    endtask

    task automatic batch_sincos_pop(
        output logic signed [31:0] cos_q30,
        output logic signed [31:0] sin_q30
    );
        begin
            avs_address = 6'd22;
            #1 cos_q30 = avs_readdata;
            @(negedge clk);
            avs_address = 6'd23;
            avs_read = 1;
            #1 sin_q30 = avs_readdata;
            @(negedge clk);
            avs_read = 0;
        end
    endtask

    task automatic select_register(input [3:0] index);
        csr_write(6'd7, index);
    endtask

    task automatic set_register(input [3:0] index, input [31:0] data);
        begin
            select_register(index);
            csr_write(6'd8, data);
        end
    endtask

    task automatic read_register(input [3:0] index,
                                 output [31:0] data);
        begin
            select_register(index);
            avs_address = 6'd8;
            #1 data = avs_readdata;
        end
    endtask

    task automatic put_instruction(input [7:0] address,
                                   input [31:0] data);
        begin
            csr_write(6'd4, address);
            csr_write(6'd5, data);
        end
    endtask

    task automatic direct_sincos(
        input logic signed [31:0] phase_q29,
        output logic signed [31:0] cos_q30,
        output logic signed [31:0] sin_q30
    );
        integer direct_timeout;
        begin
            csr_write(6'd15, phase_q29);
            direct_timeout = 0;
            avs_address = 6'd16;
            while (!avs_readdata[1] && direct_timeout < 40) begin
                @(posedge clk);
                direct_timeout = direct_timeout + 1;
            end
            if (!avs_readdata[1] || avs_readdata[0])
                $fatal(1, "direct CORDIC timeout phase=%0d",
                       phase_q29);
            avs_address = 6'd17;
            #1 cos_q30 = avs_readdata;
            avs_address = 6'd18;
            #1 sin_q30 = avs_readdata;
        end
    endtask

    initial begin
        avs_address = 0;
        avs_read = 0;
        avs_write = 0;
        avs_writedata = 0;
        repeat (5) @(posedge clk);
        reset_n = 1;
        wait (dut.core_reset_n);
        repeat (2) @(posedge clk);

        set_register(1, 32'sd131072); // 2.0 Q16.16
        set_register(2, 32'sd196608); // 3.0 Q16.16
        set_register(0, 32'sd0);      // angle 0 Q3.28

        for (lane = 0; lane < 4; lane = lane + 1) begin
            csr_write(6'd9, lane);
            csr_write(6'd10, 18'sd65536); // 0.5 Q1.17
            csr_write(6'd9, 32'h40 | lane);
            csr_write(6'd10, 18'sd32768); // 0.25 Q1.17
        end

        put_instruction(0, 32'h3312_0000); // MUL r3=r1*r2
        put_instruction(1, 32'h6430_0000); // SQRT r4=sqrt(r3)
        put_instruction(2, 32'h7500_0000); // cos r5, sin r6
        put_instruction(3, 32'h4700_0000); // uniform r7
        put_instruction(4, 32'h5800_0000); // gaussian r8
        put_instruction(5, 32'h8900_0000); // dot48 -> r9
        put_instruction(6, 32'hf000_0000); // halt
        csr_write(6'd6, 32'h0000_0600);    // end=6, start=0
        csr_write(6'd3, 32'h1234_5678);
        csr_write(6'd1, 32'h1);

        timeout = 0;
        while (!dut.done && timeout < 300) begin
            @(posedge clk);
            timeout = timeout + 1;
        end
        if (!dut.done || dut.error)
            $fatal(1, "model engine did not halt cleanly");

        read_register(3, value);
        if ($signed(value) !== 32'sd393216)
            $fatal(1, "Q16 multiply mismatch: %0d", $signed(value));

        read_register(4, value);
        if ($signed(value) < 32'sd160400 ||
            $signed(value) > 32'sd160700)
            $fatal(1, "sqrt(6) mismatch: %0d", $signed(value));

        read_register(5, value);
        if ($signed(value) < 32'sd1073000000 ||
            $signed(value) > 32'sd1074500000)
            $fatal(1, "CORDIC cos(0) mismatch: %0d", $signed(value));
        read_register(6, value);
        if ($signed(value) < -32'sd100000 ||
            $signed(value) > 32'sd100000)
            $fatal(1, "CORDIC sin(0) mismatch: %0d", $signed(value));

        dot_value = dut.dot_result;
        if (dot_value !== 64'sd8589934592)
            $fatal(1, "dot mismatch: %0d", dot_value);
        if (dut.registers[7] == 0)
            $fatal(1, "uniform generator returned zero unexpectedly");

        direct_sincos(32'sd0, direct_cos, direct_sin);
        if (direct_cos < 32'sd1073000000 ||
            direct_cos > 32'sd1074500000 ||
            direct_sin < -32'sd100000 ||
            direct_sin > 32'sd100000)
            $fatal(1, "direct CORDIC angle 0 mismatch cos=%0d sin=%0d",
                   direct_cos, direct_sin);

        direct_sincos(32'sd843314857, direct_cos, direct_sin);
        if (direct_cos < -32'sd100000 ||
            direct_cos > 32'sd100000 ||
            direct_sin < 32'sd1073000000 ||
            direct_sin > 32'sd1074500000)
            $fatal(1, "direct CORDIC +pi/2 mismatch cos=%0d sin=%0d",
                   direct_cos, direct_sin);

        direct_sincos(32'sd1686629713, direct_cos, direct_sin);
        if (direct_cos > -32'sd1073000000 ||
            direct_cos < -32'sd1074500000 ||
            direct_sin < -32'sd100000 ||
            direct_sin > 32'sd100000)
            $fatal(1, "direct CORDIC +pi mismatch cos=%0d sin=%0d",
                   direct_cos, direct_sin);

        direct_sincos(-32'sd843314857, direct_cos, direct_sin);
        if (direct_cos < -32'sd100000 ||
            direct_cos > 32'sd100000 ||
            direct_sin > -32'sd1073000000 ||
            direct_sin < -32'sd1074500000)
            $fatal(1, "direct CORDIC -pi/2 mismatch cos=%0d sin=%0d",
                   direct_cos, direct_sin);

        avs_address = 6'd19;
        #1 value = avs_readdata;
        if (value != 4)
            $fatal(1, "direct CORDIC sample count mismatch: %0d", value);

        csr_write(6'd20, 32'sd0);
        csr_write(6'd20, 32'sd843314857);
        csr_write(6'd20, 32'sd1686629713);
        csr_write(6'd20, -32'sd843314857);
        timeout = 0;
        avs_address = 6'd21;
        while (((avs_readdata >> 8) & 5'h1f) != 4 &&
               timeout < 160) begin
            @(posedge clk);
            timeout = timeout + 1;
        end
        if (((avs_readdata >> 8) & 5'h1f) != 4)
            $fatal(1, "batch CORDIC timeout status=%08x",
                   avs_readdata);

        batch_sincos_pop(batch_cos, batch_sin);
        if (batch_cos < 32'sd1073000000 ||
            batch_sin < -32'sd100000 || batch_sin > 32'sd100000)
            $fatal(1, "batch angle 0 mismatch cos=%0d sin=%0d",
                   batch_cos, batch_sin);
        batch_sincos_pop(batch_cos, batch_sin);
        if (batch_cos < -32'sd100000 || batch_cos > 32'sd100000 ||
            batch_sin < 32'sd1073000000)
            $fatal(1, "batch +pi/2 mismatch cos=%0d sin=%0d",
                   batch_cos, batch_sin);
        batch_sincos_pop(batch_cos, batch_sin);
        if (batch_cos > -32'sd1073000000 ||
            batch_sin < -32'sd100000 || batch_sin > 32'sd100000)
            $fatal(1, "batch +pi mismatch cos=%0d sin=%0d",
                   batch_cos, batch_sin);
        batch_sincos_pop(batch_cos, batch_sin);
        if (batch_cos < -32'sd100000 || batch_cos > 32'sd100000 ||
            batch_sin > -32'sd1073000000)
            $fatal(1, "batch -pi/2 mismatch cos=%0d sin=%0d",
                   batch_cos, batch_sin);

        avs_address = 6'd21;
        #1 value = avs_readdata;
        if ((value & 32'h1f1f) != 0)
            $fatal(1, "batch queues not empty status=%08x", value);
        avs_address = 6'd19;
        #1 value = avs_readdata;
        if (value != 8)
            $fatal(1, "combined CORDIC sample count mismatch: %0d",
                   value);

        $display("PASS: microcode, RNG, Gaussian, sqrt, scalar/batched CORDIC and SIMD dot");
        $finish;
    end
endmodule
