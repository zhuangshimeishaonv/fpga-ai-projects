`timescale 1ns/1ps
module tb_npu_int8;
    logic clk = 0;
    logic reset_n = 0;
    logic [5:0] address;
    logic read;
    logic [31:0] readdata;
    logic write;
    logic [31:0] writedata;
    logic [3:0] byteenable;
    logic waitrequest;
    integer errors = 0;
    integer i;
    integer expected;
    logic [31:0] value;

    npu_int8 dut (
        .clk, .reset_n,
        .avs_address(address), .avs_read(read), .avs_readdata(readdata),
        .avs_write(write), .avs_writedata(writedata),
        .avs_byteenable(byteenable), .avs_waitrequest(waitrequest)
    );
    always #5 clk = ~clk;

    task automatic wr(input [5:0] a, input [31:0] d);
        begin
            @(negedge clk);
            address = a; writedata = d; byteenable = 4'hf; write = 1; read = 0;
            @(negedge clk);
            write = 0;
        end
    endtask

    task automatic rd(input [5:0] a, output [31:0] d);
        begin
            @(negedge clk);
            address = a; read = 1; write = 0;
            #1 d = readdata;
            @(negedge clk);
            read = 0;
        end
    endtask

    task automatic run_job(input [1:0] opcode, input integer want);
        integer timeout;
        begin
            wr(6'd2, {22'd0, opcode, 7'd0, 1'b1});
            timeout = 0;
            value = 0;
            while (!value[1] && timeout < 128) begin
                rd(6'd3, value);
                timeout = timeout + 1;
            end
            rd(6'd6, value);
            if ($signed(value) !== want) begin
                $display("RAW mismatch got=%0d want=%0d", $signed(value), want);
                errors = errors + 1;
            end
        end
    endtask

    initial begin
        address = 0; read = 0; write = 0; writedata = 0; byteenable = 4'hf;
        repeat (4) @(negedge clk);
        reset_n = 1;
        rd(6'd0, value);
        if (value !== 32'h4e50_5531) errors = errors + 1;

        // 64 values: a = [-32..31], w = alternating -3/+5.
        expected = 17;
        for (i = 0; i < 16; i = i + 1) begin
            wr(6'd16 + i, {
                8'((i*4+3)-32), 8'((i*4+2)-32),
                8'((i*4+1)-32), 8'((i*4+0)-32)
            });
            wr(6'd32 + i, {8'(5), 8'(-3), 8'(5), 8'(-3)});
            expected = expected + ((i*4+0)-32)*(-3) + ((i*4+1)-32)*5
                                + ((i*4+2)-32)*(-3) + ((i*4+3)-32)*5;
        end
        wr(6'd4, 64);
        wr(6'd5, 17);
        run_job(2'd1, expected);
        rd(6'd8, value);
        if (value !== 40) begin
            $display("Cycle count got=%0d want=40", value);
            errors = errors + 1;
        end

        // Non-multiple-of-eight length and ReLU of a negative result.
        wr(6'd4, 13);
        wr(6'd5, -10000);
        expected = -10000;
        for (i = 0; i < 13; i = i + 1)
            expected = expected + (i-32) * ((i % 2) ? 5 : -3);
        run_job(2'd2, expected);
        rd(6'd7, value);
        if ($signed(value) !== 0) begin
            $display("ReLU mismatch got=%0d want=0", $signed(value));
            errors = errors + 1;
        end
        rd(6'd8, value);
        if (value !== 10) errors = errors + 1;

        // Invalid length must set error without launching.
        wr(6'd4, 0);
        wr(6'd2, 32'h0000_0101);
        rd(6'd3, value);
        if (value[2:0] !== 3'b100) errors = errors + 1;

        rd(6'd9, value);
        if (value !== 2) errors = errors + 1;
        if (errors == 0) $display("NPU_RTL_SELFTEST_PASS");
        else $fatal(1, "NPU_RTL_SELFTEST_FAIL errors=%0d", errors);
        $finish;
    end
endmodule
