`timescale 1ns/1ps

module tb_channel_adc_ad7928;
    logic clk = 0;
    logic reset_n = 0;
    logic [3:0] address;
    logic read, write;
    logic [31:0] writedata;
    logic [3:0] byteenable = 4'hf;
    logic [31:0] readdata;
    logic waitrequest;
    logic cs_n, din, dout, sclk;
    logic [15:0] sample_data;
    logic sample_valid;
    logic sample_ready = 1;

    logic [15:0] model_shift;
    logic [11:0] din_shift;
    logic [2:0] selected_channel = 0;
    logic [2:0] sampled_channel;
    logic [11:0] sampled_value;
    integer falling_count;
    integer transfers;
    integer stream_ch0;
    integer stream_ch1;

    always #2.5 clk = ~clk;

    channel_adc_ad7928 #(
        .CLOCK_HZ(200000000),
        .FIFO_DEPTH(256)
    ) dut (
        .clk, .reset_n,
        .avs_address(address), .avs_read(read), .avs_write(write),
        .avs_writedata(writedata), .avs_byteenable(byteenable),
        .avs_readdata(readdata), .avs_waitrequest(waitrequest),
        .adc_cs_n(cs_n), .adc_din(din), .adc_dout(dout),
        .adc_sclk(sclk), .sample_data, .sample_valid, .sample_ready
    );

    assign dout = cs_n ? 1'b1 : model_shift[15];

    always @(negedge cs_n) begin
        sampled_channel = selected_channel;
        sampled_value = 12'h120 + sampled_channel;
        model_shift = {1'b0, sampled_channel, sampled_value};
        din_shift = 0;
        falling_count = 0;
    end

    always @(negedge sclk) begin
        if (!cs_n) begin
            if (falling_count < 12)
                din_shift = {din_shift[10:0], din};
            model_shift = {model_shift[14:0], 1'b0};
            falling_count = falling_count + 1;
        end
    end

    always @(posedge cs_n) begin
        if (falling_count == 16) begin
            transfers = transfers + 1;
            if (transfers < 12)
                $display("ADC TRACE transfer=%0d cmd=%h next=%0d selected=%0d",
                         transfers, din_shift, dut.next_select,
                         selected_channel);
            if (transfers > 2 && din_shift[11])
                selected_channel = din_shift[8:6];
        end
    end

    always @(posedge clk) begin
        if (sample_valid) begin
            if (stream_ch0 + stream_ch1 < 12)
                $display("ADC STREAM tag=%0d last=%0d value=%h",
                         sample_data[14:12], dut.last_channel,
                         sample_data[11:0]);
            if (sample_data[14:12] == 0)
                stream_ch0 = stream_ch0 + 1;
            else if (sample_data[14:12] == 1)
                stream_ch1 = stream_ch1 + 1;
            else
                $fatal(1, "unexpected stream channel %0d",
                       sample_data[14:12]);
        end
    end

    task automatic mm_write(input [3:0] a, input [31:0] d);
        @(negedge clk);
        address = a;
        writedata = d;
        write = 1;
        @(negedge clk);
        write = 0;
    endtask

    initial begin
        address = 0;
        read = 0;
        write = 0;
        writedata = 0;
        falling_count = 0;
        transfers = 0;
        stream_ch0 = 0;
        stream_ch1 = 0;
        repeat (5) @(posedge clk);
        reset_n = 1;

        mm_write(4'd2, 32'd800);
        /* /1, channel1=1, channel0=0, alternate, enable. */
        mm_write(4'd1, 32'h0000_1009);

        wait (stream_ch0 >= 2 && stream_ch1 >= 2);
        repeat (2) @(posedge clk);
        if (transfers < 7)
            $fatal(1, "power-up/discard pipeline too short");
        if (dut.fifo_used < 4)
            $fatal(1, "FIFO missing tagged samples: %0d", dut.fifo_used);
        address = 0;
        @(posedge clk);
        @(posedge clk);
        #1;
        if (readdata !== 32'h4144_7932)
            $fatal(1, "dual ADC ID mismatch");
        if (dut.stream_drop_counter != 0)
            $fatal(1, "unexpected stream drops");
        if (falling_count != 16)
            $fatal(1, "transfer used %0d falling edges", falling_count);

        $display("PASS: AD7928 ADC0/ADC1 alternating tags and FIFO");
        $finish;
    end

    initial begin
        #4000000;
        $fatal(1, "timeout transfers=%0d ch0=%0d ch1=%0d",
               transfers, stream_ch0, stream_ch1);
    end
endmodule
