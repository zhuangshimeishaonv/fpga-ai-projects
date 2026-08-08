`timescale 1ns/1ps

module tb_yolov5_dma_engine;
    logic clk = 1'b0;
    logic reset_n = 1'b0;
    logic [15:0] avs_address;
    logic avs_read;
    logic [31:0] avs_readdata;
    logic avs_write;
    logic [31:0] avs_writedata;
    logic [3:0] avs_byteenable;
    logic avs_waitrequest;
    logic [31:0] avm_address;
    logic avm_read;
    logic avm_write;
    logic [127:0] avm_writedata;
    logic [15:0] avm_byteenable;
    logic [7:0] avm_burstcount;
    logic avm_waitrequest = 1'b0;
    logic [127:0] avm_readdata;
    logic avm_readdatavalid;

    logic [127:0] ddr [0:63];
    logic pending_read;
    logic [31:0] pending_address;
    integer i;
    integer timeout;

    always #5 clk = ~clk;

    yolov5_dma_engine dut (
        .clk,
        .reset_n,
        .avs_address,
        .avs_read,
        .avs_readdata,
        .avs_write,
        .avs_writedata,
        .avs_byteenable,
        .avs_waitrequest,
        .avm_address,
        .avm_read,
        .avm_write,
        .avm_writedata,
        .avm_byteenable,
        .avm_burstcount,
        .avm_waitrequest,
        .avm_readdata,
        .avm_readdatavalid
    );

    always_ff @(posedge clk) begin
        avm_readdatavalid <= pending_read;
        if (pending_read)
            avm_readdata <= ddr[pending_address[9:4]];
        pending_read <= avm_read && !avm_waitrequest;
        if (avm_read && !avm_waitrequest)
            pending_address <= avm_address;
        if (avm_write && !avm_waitrequest) begin
            for (i = 0; i < 16; i = i + 1)
                if (avm_byteenable[i])
                    ddr[avm_address[9:4]][i * 8 +: 8]
                        <= avm_writedata[i * 8 +: 8];
        end
    end

    task automatic csr_write(input logic [15:0] address, input logic [31:0] data);
        @(negedge clk);
        avs_address = address;
        avs_writedata = data;
        avs_write = 1'b1;
        @(negedge clk);
        avs_write = 1'b0;
    endtask

    initial begin
        avs_address = '0;
        avs_read = 1'b0;
        avs_write = 1'b0;
        avs_writedata = '0;
        avs_byteenable = 4'hf;
        avm_readdata = '0;
        avm_readdatavalid = 1'b0;
        pending_read = 1'b0;
        pending_address = '0;
        for (i = 0; i < 64; i = i + 1)
            ddr[i] = '0;

        // Two pixels, two packed dot-3 groups per 16-byte input beat.
        ddr[0][23:0] = {8'd3, 8'd2, 8'd1};
        ddr[0][55:32] = {8'd6, 8'd5, 8'd4};
        ddr[1][23:0] = {8'hfd, 8'hfe, 8'hff}; // -3, -2, -1
        ddr[1][55:32] = {8'd3, 8'd2, 8'd1};

        repeat (5) @(posedge clk);
        reset_n = 1'b1;

        // Three active channels. Remaining channels are masked on write.
        csr_write(16'h0006, 32'd2);
        csr_write(16'h0007, 32'd2);
        csr_write(16'h0008, 32'h0000_0000);
        csr_write(16'h0009, 32'd16);
        csr_write(16'h000a, 32'h0000_0100);
        csr_write(16'h000b, 32'd3);

        // Biases.
        csr_write(16'h0100, 32'd1);
        csr_write(16'h0101, -32'sd2);
        csr_write(16'h0102, 32'd0);

        // Identity quantization: multiplier 1, shift 0, zero point 0.
        csr_write(16'h0140, 32'd1);
        csr_write(16'h0141, 32'd1);
        csr_write(16'h0142, 32'd1);
        csr_write(16'h0180, 32'd0);
        csr_write(16'h0181, 32'd0);
        csr_write(16'h0182, 32'd0);

        // ch0 weights +1, ch1 weights +2, ch2 weights -1.
        csr_write(16'h1000, 32'h0001_0101);
        csr_write(16'h1001, 32'h0001_0101);
        csr_write(16'h1400, 32'h0002_0202);
        csr_write(16'h1401, 32'h0002_0202);
        csr_write(16'h1800, 32'h00ff_ffff);
        csr_write(16'h1801, 32'h00ff_ffff);

        // Start linear job.
        csr_write(16'h0004, 32'h0000_0101);

        timeout = 0;
        while (!dut.done && timeout < 1000) begin
            @(posedge clk);
            timeout = timeout + 1;
        end
        if (timeout >= 1000)
            $fatal(1, "timeout");
        if (dut.error)
            $fatal(1, "engine error");

        // Pixel 0 sums: 22, 40, -21. Pixel 1 sums: 1, -2, 0.
        if ($signed(ddr[16][7:0]) !== 8'sd22 ||
                $signed(ddr[16][15:8]) !== 8'sd40 ||
                $signed(ddr[16][23:16]) !== -8'sd21)
            $fatal(1, "pixel0 mismatch %0d %0d %0d",
                $signed(ddr[16][7:0]),
                $signed(ddr[16][15:8]),
                $signed(ddr[16][23:16]));
        if ($signed(ddr[17][7:0]) !== 8'sd1 ||
                $signed(ddr[17][15:8]) !== -8'sd2 ||
                $signed(ddr[17][23:16]) !== 8'sd0)
            $fatal(1, "pixel1 mismatch %0d %0d %0d",
                $signed(ddr[17][7:0]),
                $signed(ddr[17][15:8]),
                $signed(ddr[17][23:16]));
        if (ddr[16][127:24] !== '0 || ddr[17][127:24] !== '0)
            $fatal(1, "byteenable overwrite");

        $display("YOLOV5_DMA_ENGINE_RTL_PASS macs_per_cycle=30 pixels=2");
        $finish;
    end
endmodule
