`timescale 1ns/1ps

module tb_channel_parallel_convolver;
    logic clk = 0;
    logic reset_n = 0;
    logic soft_clear = 0;
    always #2.5 clk = ~clk;  // 200 MHz

    logic cfg_write;
    logic cfg_bank;
    logic [6:0] cfg_path;
    logic [9:0] cfg_delay;
    logic signed [20:0] cfg_coeff_re;
    logic signed [20:0] cfg_coeff_im;
    logic cfg_commit;
    logic active_bank;
    logic sample_valid;
    logic sample_ready;
    logic signed [20:0] sample_in;
    logic out_valid;
    logic signed [20:0] out_re;
    logic signed [20:0] out_im;
    logic [31:0] sample_count;
    logic [31:0] stall_count;

    integer output_index;
    logic monitor_enable;
    integer expected_re [0:2];
    integer expected_im [0:2];

    channel_parallel_convolver dut (
        .clk, .reset_n, .soft_clear,
        .cfg_write, .cfg_bank, .cfg_path, .cfg_delay,
        .cfg_coeff_re, .cfg_coeff_im, .cfg_commit, .active_bank,
        .sample_valid, .sample_ready, .sample_in,
        .out_valid, .out_re, .out_im, .sample_count, .stall_count
    );

    task automatic write_path(
        input integer path,
        input integer delay,
        input integer coeff_re,
        input integer coeff_im
    );
        begin
            @(negedge clk);
            cfg_bank = 1'b1;
            cfg_path = path[6:0];
            cfg_delay = delay[9:0];
            cfg_coeff_re = coeff_re;
            cfg_coeff_im = coeff_im;
            cfg_write = 1'b1;
            @(negedge clk);
            cfg_write = 1'b0;
        end
    endtask

    task automatic push_sample(input integer value);
        begin
            @(negedge clk);
            while (!sample_ready)
                @(negedge clk);
            sample_in = value;
            sample_valid = 1'b1;
            @(negedge clk);
            sample_valid = 1'b0;
        end
    endtask

    always @(posedge clk) begin
        if (out_valid)
            $display("TRACE t=%0t monitor=%0d out=(%0d,%0d)",
                     $time, monitor_enable, $signed(out_re), $signed(out_im));
        if (out_valid && monitor_enable) begin
            if (output_index > 2) begin
                $error("unexpected extra output re=%0d im=%0d",
                       $signed(out_re), $signed(out_im));
                $fatal(1);
            end
            if ($signed(out_re) !== expected_re[output_index] ||
                $signed(out_im) !== expected_im[output_index]) begin
                $error("output %0d mismatch got (%0d,%0d) expected (%0d,%0d)",
                       output_index, $signed(out_re), $signed(out_im),
                       expected_re[output_index], expected_im[output_index]);
                $fatal(1);
            end
            output_index = output_index + 1;
        end
    end

    initial begin
        cfg_write = 0;
        cfg_bank = 0;
        cfg_path = 0;
        cfg_delay = 0;
        cfg_coeff_re = 0;
        cfg_coeff_im = 0;
        cfg_commit = 0;
        sample_valid = 0;
        sample_in = 0;
        output_index = 0;
        monitor_enable = 0;
        expected_re[0] = 160000;
        expected_im[0] = 0;
        expected_re[1] = -128000;
        expected_im[1] = 80000;
        expected_re[2] = 320000;
        expected_im[2] = -64000;

        repeat (5) @(negedge clk);
        reset_n = 1;

        /* Initialize every path so no uninitialized delay-line read can
         * contaminate the adder tree, then install the two active taps. */
        for (integer p = 0; p < 80; p = p + 1)
            write_path(p, 0, 0, 0);
        write_path(0, 0, 524288, 0);   // 0.5 * x[n]
        write_path(40, 1, 0, 262144);  // j0.25 * x[n-1]

        @(negedge clk);
        cfg_commit = 1;
        @(negedge clk);
        cfg_commit = 0;
        wait (active_bank == 1);

        /* Prime the one-sample history with a known zero. */
        push_sample(0);
        wait (out_valid);
        wait (!out_valid);
        output_index = 0;
        monitor_enable = 1;

        push_sample(320000);
        push_sample(-256000);
        push_sample(640000);

        wait (output_index == 3);
        if (sample_count != 4)
            $fatal(1, "sample_count=%0d expected 4", sample_count);
        if (stall_count != 0)
            $fatal(1, "stall_count=%0d expected 0", stall_count);

        /* A new DMA job must not observe history from the preceding job. */
        monitor_enable = 0;
        @(negedge clk);
        soft_clear = 1;
        @(negedge clk);
        soft_clear = 0;
        @(negedge clk);  // boundary root captures the clear pulse
        @(negedge clk);  // registered local clear tree reaches the pipeline
        if (active_bank != 1)
            $fatal(1, "soft_clear changed active coefficient bank");
        if (sample_count != 0 || stall_count != 0)
            $fatal(1, "soft_clear did not reset counters");

        expected_re[0] = 192000;
        expected_im[0] = 0;
        output_index = 0;
        monitor_enable = 1;
        push_sample(384000);
        wait (output_index == 1);
        if (sample_count != 1)
            $fatal(1, "post-clear sample_count=%0d expected 1", sample_count);

        /* Exercise all five residual bits and signed high/low reconstruction;
         * these values are deliberately not multiples of 32. */
        monitor_enable = 0;
        write_path(0, 0, 123457, -234567);
        write_path(40, 1, 0, 0);
        repeat (8) @(negedge clk);
        soft_clear = 1;
        @(negedge clk);
        soft_clear = 0;
        @(negedge clk);
        expected_re[0] = -40699;
        expected_im[0] = 77329;
        output_index = 0;
        monitor_enable = 1;
        push_sample(-345679);
        wait (output_index == 1);

        $display("PASS: exact Q1.20 split product, convolution, and clean restart");
        $finish;
    end

    initial begin
        #200000;
        $fatal(1, "timeout");
    end
endmodule
