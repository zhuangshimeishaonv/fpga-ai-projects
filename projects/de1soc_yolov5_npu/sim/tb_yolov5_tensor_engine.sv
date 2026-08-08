`timescale 1ns/1ps
module tb_yolov5_tensor_engine;
    localparam int OUTPUT_CHANNELS = 29;
    localparam int GROUPS = 17;
    logic clk = 0;
    logic reset_n = 0;
    logic [15:0] address;
    logic read;
    logic [31:0] readdata;
    logic write;
    logic [31:0] writedata;
    logic [3:0] byteenable;
    logic waitrequest;
    logic [31:0] value;
    integer expected [0:OUTPUT_CHANNELS-1];
    integer errors = 0;
    integer group_index;
    integer channel;
    integer dot_unit;
    integer lane;
    integer timeout;
    integer activation_value;
    integer weight_value;

    yolov5_tensor_engine dut (
        .clk, .reset_n,
        .avs_address(address), .avs_read(read), .avs_readdata(readdata),
        .avs_write(write), .avs_writedata(writedata),
        .avs_byteenable(byteenable), .avs_waitrequest(waitrequest)
    );
    always #5 clk = ~clk;

    function automatic [31:0] pack4(
        input integer a, input integer b, input integer c, input integer d
    );
        pack4 = {d[7:0], c[7:0], b[7:0], a[7:0]};
    endfunction

    function automatic [31:0] pack3(
        input integer a, input integer b, input integer c
    );
        pack3 = {8'h00, c[7:0], b[7:0], a[7:0]};
    endfunction

    function automatic integer act_value(input integer g, input integer l);
        act_value = ((g * 9 + l) % 17) - 8;
    endfunction

    function automatic integer wgt_value(
        input integer oc, input integer g, input integer l
    );
        wgt_value = ((oc * 7 + g * 3 + l) % 15) - 7;
    endfunction

    task automatic wr(input [15:0] a, input [31:0] d);
        begin
            @(negedge clk);
            address = a;
            writedata = d;
            byteenable = 4'hf;
            write = 1;
            read = 0;
            @(negedge clk);
            write = 0;
        end
    endtask

    task automatic rd(input [15:0] a, output [31:0] d);
        begin
            @(negedge clk);
            address = a;
            read = 1;
            write = 0;
            #1 d = readdata;
            @(negedge clk);
            read = 0;
        end
    endtask

    task automatic wait_done;
        begin
            timeout = 0;
            value = 0;
            while (!value[1] && timeout < 128) begin
                rd(16'h0005, value);
                timeout = timeout + 1;
            end
            if (!value[1]) begin
                $display("Timeout waiting for done");
                errors = errors + 1;
            end
        end
    endtask

    initial begin
        address = 0;
        read = 0;
        write = 0;
        writedata = 0;
        byteenable = 4'hf;
        repeat (4) @(negedge clk);
        reset_n = 1;

        rd(16'h0000, value);
        if (value !== 32'h4e50_5532) errors = errors + 1;
        rd(16'h0002, value);
        if (value !== 261) errors = errors + 1;

        for (channel = 0; channel < OUTPUT_CHANNELS; channel = channel + 1) begin
            expected[channel] = channel - 20;
            wr(16'h0100 + channel, expected[channel]);
        end

        for (group_index = 0; group_index < GROUPS; group_index = group_index + 1) begin
            wr(16'h0400 + group_index,
                pack4(act_value(group_index, 0), act_value(group_index, 1),
                      act_value(group_index, 2), act_value(group_index, 3)));
            wr(16'h0500 + group_index,
                pack4(act_value(group_index, 4), act_value(group_index, 5),
                      act_value(group_index, 6), act_value(group_index, 7)));
            wr(16'h0600 + group_index,
                pack4(act_value(group_index, 8), 0, 0, 0));

            for (channel = 0; channel < OUTPUT_CHANNELS; channel = channel + 1) begin
                for (dot_unit = 0; dot_unit < 3; dot_unit = dot_unit + 1) begin
                    wr(16'h1000 + ((channel * 3 + dot_unit) * 256) + group_index,
                        pack3(wgt_value(channel, group_index, dot_unit * 3),
                              wgt_value(channel, group_index, dot_unit * 3 + 1),
                              wgt_value(channel, group_index, dot_unit * 3 + 2)));
                end
                for (lane = 0; lane < 9; lane = lane + 1)
                    expected[channel] = expected[channel]
                        + act_value(group_index, lane)
                        * wgt_value(channel, group_index, lane);
            end
        end

        wr(16'h0006, GROUPS);
        wr(16'h0004, 32'h0000_0101);
        wait_done();

        for (channel = 0; channel < OUTPUT_CHANNELS; channel = channel + 1) begin
            rd(16'h0140 + channel, value);
            if ($signed(value) !== expected[channel]) begin
                $display("OC%0d mismatch got=%0d want=%0d",
                    channel, $signed(value), expected[channel]);
                errors = errors + 1;
            end
        end
        rd(16'h0007, value);
        if (value !== GROUPS + 4) begin
            $display("Cycle mismatch got=%0d want=%0d", value, GROUPS + 4);
            errors = errors + 1;
        end
        rd(16'h0009, value);
        if (value !== GROUPS * 261) errors = errors + 1;

        // ReLU command with one group and a bias that dominates every product.
        for (channel = 0; channel < OUTPUT_CHANNELS; channel = channel + 1)
            wr(16'h0100 + channel, -1000000);
        wr(16'h0006, 1);
        wr(16'h0004, 32'h0000_0201);
        wait_done();
        for (channel = 0; channel < OUTPUT_CHANNELS; channel = channel + 1) begin
            rd(16'h0140 + channel, value);
            if ($signed(value) !== 0) errors = errors + 1;
        end
        rd(16'h0007, value);
        if (value !== 5) errors = errors + 1;
        rd(16'h0008, value);
        if (value !== 2) errors = errors + 1;

        wr(16'h0006, 0);
        wr(16'h0004, 32'h0000_0101);
        rd(16'h0005, value);
        if (value[2:0] !== 3'b100) errors = errors + 1;

        if (errors == 0)
            $display("YOLOV5_TENSOR_ENGINE_RTL_PASS macs_per_cycle=261");
        else
            $fatal(1, "YOLOV5_TENSOR_ENGINE_RTL_FAIL errors=%0d", errors);
        $finish;
    end
endmodule
