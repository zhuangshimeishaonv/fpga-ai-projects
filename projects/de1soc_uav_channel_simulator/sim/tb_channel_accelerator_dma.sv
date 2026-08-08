`timescale 1ns/1ps

module tb_channel_accelerator_dma;
    logic clk = 0;
    logic reset_n = 0;
    always #2.5 clk = ~clk;

    logic [5:0] avs_address;
    logic avs_read;
    logic avs_write;
    logic [31:0] avs_writedata;
    logic [3:0] avs_byteenable;
    logic [31:0] avs_readdata;
    logic avs_waitrequest;
    logic [31:0] dma_address;
    logic dma_read;
    logic dma_write;
    logic [127:0] dma_writedata;
    logic [15:0] dma_byteenable;
    logic [7:0] dma_burstcount;
    wire dma_waitrequest;
    logic [127:0] dma_readdata;
    logic dma_readdatavalid;
    logic [15:0] adc_data;
    logic adc_valid;
    logic adc_ready;

    integer write_count;
    logic [127:0] writes [0:255];
    logic [15:0] write_be [0:255];
    logic response_pending;
    integer i;
    integer cycle_count;
    integer last_accept_cycle;
    logic [31:0] read_value;
    logic force_wait;
    logic stress_mode;

    /* The stress phase supplies only 16 free bus cycles in every 96-cycle
     * window.  This is deliberately below the kernel's instantaneous output
     * rate and reproduces the long F2SDRAM waitrequest bursts seen in situ. */
    assign dma_waitrequest = force_wait ||
        (stress_mode && (cycle_count % 96) < 80);

    channel_accelerator dut (
        .clk, .reset_n,
        .avs_address, .avs_read, .avs_write, .avs_writedata,
        .avs_byteenable, .avs_readdata, .avs_waitrequest,
        .dma_address, .dma_read, .dma_write, .dma_writedata,
        .dma_byteenable, .dma_burstcount, .dma_waitrequest,
        .dma_readdata, .dma_readdatavalid,
        .adc_data, .adc_valid, .adc_ready
    );

    task automatic csr_write(input integer address, input logic [31:0] data);
        begin
            @(negedge clk);
            avs_address = address[5:0];
            avs_writedata = data;
            avs_write = 1;
            @(negedge clk);
            avs_write = 0;
        end
    endtask

    task automatic csr_read(
        input integer address,
        output logic [31:0] data
    );
        begin
            @(negedge clk);
            avs_address = address[5:0];
            avs_read = 1;
            repeat (3) @(negedge clk);
            data = avs_readdata;
            avs_read = 0;
        end
    endtask

    task automatic configure_path(
        input integer snapshot,
        input integer path,
        input integer coeff_re
    );
        begin
            csr_write(3, (snapshot << 9) | path);
            csr_write(4, 0);
            csr_write(5, coeff_re & 21'h1fffff);
            csr_write(26, 0);
        end
    endtask

    always_ff @(posedge clk) begin
        cycle_count <= cycle_count + 1;
        if (dut.core_sample_accept) begin
            if (!stress_mode && last_accept_cycle >= 0 &&
                cycle_count - last_accept_cycle != 2)
                $fatal(1, "input bubble: accepts separated by %0d cycles",
                    cycle_count - last_accept_cycle);
            last_accept_cycle <= cycle_count;
        end
        dma_readdatavalid <= response_pending;
        response_pending <= dma_read && !dma_waitrequest;
        if (dma_read && !dma_waitrequest) begin
            dma_readdata[127:126] <= 0;
            for (i = 0; i < 6; i = i + 1)
                dma_readdata[i*21 +: 21] <=
                    ((((dma_address - (stress_mode ? 32'h00003000 :
                                                     32'h00001000)) >> 4) * 6) +
                     i + 1) * 32000;
            if ((!stress_mode && (dma_address < 32'h00001000 ||
                                  dma_address >= 32'h00001020)) ||
                (stress_mode && (dma_address < 32'h00003000 ||
                 dma_address >= 32'h00003560)))
                $fatal(1, "unexpected DMA read address %08x", dma_address);
        end
        if (dma_write && !dma_waitrequest) begin
            if (write_count > 255)
                $fatal(1, "too many DMA writes");
            writes[write_count] <= dma_writedata;
            write_be[write_count] <= dma_byteenable;
            if (dma_address != (stress_mode ? 32'h00004000 : 32'h00002000) +
                               write_count * 16)
                $fatal(1, "unexpected DMA write address %08x", dma_address);
            write_count <= write_count + 1;
        end
    end

    initial begin
        avs_address = 0;
        avs_read = 0;
        avs_write = 0;
        avs_writedata = 0;
        avs_byteenable = 4'hf;
        force_wait = 0;
        stress_mode = 0;
        dma_readdata = 0;
        dma_readdatavalid = 0;
        adc_data = 0;
        adc_valid = 0;
        response_pending = 0;
        write_count = 0;
        cycle_count = 0;
        last_accept_cycle = -1;
        repeat (5) @(negedge clk);
        reset_n = 1;

        for (i = 0; i < 80; i = i + 1) begin
            configure_path(0, i, i == 0 ? 1048575 : 0);
            configure_path(1, i, i == 0 ? 524288 : 0);
        end
        /* Prove that the display/control plane reads the record actually
         * stored in PL rather than a software-side golden copy. */
        csr_write(3, (1 << 9) | 3);
        csr_write(4, 77);
        csr_write(5, 21'h1ffb2e); /* re=-1234 */
        csr_write(26, 2345);
        repeat (3) @(negedge clk);
        csr_read(23, read_value);
        if (read_value[9:0] != 77)
            $fatal(1, "snapshot readback delay=%0d expected 77",
                   read_value[9:0]);
        csr_read(24, read_value);
        if ($signed(read_value) != -1234)
            $fatal(1, "snapshot readback real=%08x", read_value);
        csr_read(26, read_value);
        if ($signed(read_value) != 2345)
            $fatal(1, "snapshot readback imag=%08x", read_value);
        csr_read(25, read_value);
        if (read_value != 32'h5244_4231)
            $fatal(1, "snapshot readback capability ID=%08x", read_value);
        csr_write(13, 4);
        csr_write(14, 2);
        csr_write(1, 32'h00000004);
        csr_write(1, 32'h00000001);
        csr_write(16, 32'h00001000);
        csr_write(17, 32'h00002000);
        csr_write(18, 8);
        csr_write(28, 2);
        csr_write(29, 3);
        csr_write(19, 32'hc35a0001);

        wait (dut.dma_done);
        repeat (4) @(negedge clk);
        if (write_count != 3)
            $fatal(1, "write_count=%0d expected 3", write_count);
        if (write_be[0] != 16'hffff || write_be[1] != 16'hffff ||
            write_be[2] != 16'h07ff)
            $fatal(1, "unexpected write byte enables");
        for (i = 0; i < 8; i = i + 1) begin
            if ($signed(writes[i/3][(i%3)*42 +: 21]) !=
                (i < 4 ? ((i + 1) * 32000) :
                 ((i + 1) * 16000)))
                $fatal(1, "sample %0d got %0d expected %0d", i,
                    $signed(writes[i/3][(i%3)*42 +: 21]),
                    (i < 4 ? ((i + 1) * 32000) :
                     ((i + 1) * 16000)));
            if ($signed(writes[i/3][(i%3)*42 + 21 +: 21]) != 0)
                $fatal(1, "sample %0d imaginary output is nonzero", i);
        end
        if (dut.snapshot_prefetch_error)
            $fatal(1, "snapshot prefetch reported an error");

        /* Hold a second DMA command at the bus, abort it through CSR 19, and
         * prove that the refactored priority override clears every scheduler
         * valid without depending on the 128-bit issue-data register. */
        force_wait = 1;
        csr_write(19, 32'hc35a0001);
        wait (dut.dma_command_valid);
        csr_write(19, 32'h00000002);
        repeat (4) @(negedge clk);
        if (dut.dma_command_valid || dut.dma_issue_pending ||
            dut.dma_select_valid)
            $fatal(1, "DMA abort left scheduler state valid");
        force_wait = 0;

        /* Full-size real-runtime transaction under severe DDR stalls.  It
         * must throttle losslessly, drain all 171 output beats, and report
         * done without ever raising dma_error. */
        write_count = 0;
        last_accept_cycle = -1;
        stress_mode = 1;
        csr_write(16, 32'h00003000);
        csr_write(17, 32'h00004000);
        csr_write(18, 512);
        csr_write(28, 86);
        csr_write(29, 171);
        csr_write(19, 32'hc35a0001);
        wait (dut.dma_done || dut.dma_error);
        repeat (8) @(negedge clk);
        if (dut.dma_error)
            $fatal(1, "stress DMA overflow/error count=%0d writes=%0d",
                   dut.output_fifo_count, write_count);
        if (write_count != 171 || dut.dma_output_samples != 512)
            $fatal(1, "stress DMA writes=%0d outputs=%0d expected 171/512",
                   write_count, dut.dma_output_samples);
        stress_mode = 0;

        $display("PASS: DDR DMA, snapshot switching, abort priority, and lossless F2SDRAM backpressure");
        $finish;
    end

    initial begin
        #500000;
        $fatal(1, "timeout");
    end
endmodule
