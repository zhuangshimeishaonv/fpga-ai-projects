`timescale 1ns/1ps

module tb_channel_throughput;
    localparam integer TARGET_SAMPLES = 1_000_000;
    logic clk = 0;
    logic reset_n = 0;
    logic soft_clear = 0;
    always #2.5 clk = ~clk;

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
    integer accepted;
    integer produced;
    integer path;

    channel_parallel_convolver dut (
        .clk, .reset_n, .soft_clear, .cfg_write, .cfg_bank, .cfg_path, .cfg_delay,
        .cfg_coeff_re, .cfg_coeff_im, .cfg_commit, .active_bank,
        .sample_valid, .sample_ready, .sample_in, .out_valid, .out_re,
        .out_im, .sample_count, .stall_count
    );

    always_ff @(posedge clk) begin
        if (!reset_n)
            produced <= 0;
        else if (out_valid)
            produced <= produced + 1;
    end

    initial begin
        cfg_write = 0;
        cfg_bank = 1;
        cfg_path = 0;
        cfg_delay = 0;
        cfg_coeff_re = 0;
        cfg_coeff_im = 0;
        cfg_commit = 0;
        sample_valid = 0;
        sample_in = 0;
        accepted = 0;
        repeat (5) @(negedge clk);
        reset_n = 1;

        for (path = 0; path < 80; path = path + 1) begin
            @(negedge clk);
            cfg_path = path[6:0];
            cfg_coeff_re = path == 0 ? 21'sd1048575 : 21'sd0;
            cfg_write = 1;
            @(negedge clk);
            cfg_write = 0;
        end
        @(negedge clk);
        cfg_commit = 1;
        @(negedge clk);
        cfg_commit = 0;
        wait (active_bank == 1);

        while (accepted < TARGET_SAMPLES) begin
            @(negedge clk);
            if (sample_ready) begin
                sample_valid = 1;
                sample_in = accepted[20:0];
                accepted = accepted + 1;
            end else begin
                sample_valid = 0;
            end
        end
        @(negedge clk);
        sample_valid = 0;
        wait (produced == TARGET_SAMPLES);
        repeat (3) @(negedge clk);

        if (sample_count != TARGET_SAMPLES)
            $fatal(1, "accepted counter %0d expected %0d",
                   sample_count, TARGET_SAMPLES);
        if (produced != TARGET_SAMPLES)
            $fatal(1, "output counter %0d expected %0d",
                   produced, TARGET_SAMPLES);
        if (stall_count != 0)
            $fatal(1, "ready/valid source caused %0d stalls", stall_count);
        $display("PASS: %0d samples at one sample per two 200-MHz cycles",
                 TARGET_SAMPLES);
        $finish;
    end

    initial begin
        #20_000_000;
        $fatal(1, "million-sample throughput timeout");
    end
endmodule
