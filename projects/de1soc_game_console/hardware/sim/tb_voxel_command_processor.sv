`timescale 1ns/1ps

module tb_voxel_command_processor;
    logic clk = 0;
    logic reset_n = 0;
    logic enable = 0;
    logic [31:0] ring_base = 32'h0200_0000;
    logic [31:0] ring_size = 32'h0000_0080;
    logic [31:0] ring_head = 0;
    logic [31:0] ring_tail = 0;
    logic head_write;
    logic [31:0] head_value;
    logic [31:0] ddr_address;
    logic ddr_read;
    logic [7:0] ddr_burstcount;
    logic ddr_waitrequest = 0;
    logic [127:0] ddr_readdata = 0;
    logic ddr_readdatavalid = 0;
    logic command_valid;
    logic command_ready = 1;
    logic [7:0] command_opcode;
    logic [15:0] command_length_bytes;
    logic [511:0] command_data;
    logic fault_valid;
    logic [31:0] fault_code;
    logic [31:0] fault_address;

    logic [127:0] memory [0:7];
    logic response_pending = 0;
    logic [2:0] response_index;
    logic [2:0] response_remaining;
    integer read_transactions = 0;
    integer commands_seen = 0;

    always #5 clk = ~clk;

    voxel_command_processor dut (.*);

    always_ff @(posedge clk) begin
        ddr_readdatavalid <= 0;
        if (ddr_read && !ddr_waitrequest) begin
            response_pending <= 1;
            response_index <= (ddr_address - ring_base) >> 4;
            response_remaining <= ddr_burstcount[2:0];
            read_transactions <= read_transactions + 1;
        end else if (response_pending) begin
            ddr_readdata <= memory[response_index];
            ddr_readdatavalid <= 1;
            response_index <= response_index + 1'b1;
            response_remaining <= response_remaining - 1'b1;
            if (response_remaining == 1)
                response_pending <= 0;
        end

        if (head_write)
            ring_head <= head_value;

        if (command_valid && command_ready) begin
            commands_seen <= commands_seen + 1;
            if (commands_seen == 0) begin
                if (command_opcode !== 8'h03 || command_length_bytes !== 16)
                    $fatal(1, "bad clear command");
                if (command_data[63:32] !== 32'h0000_1234)
                    $fatal(1, "bad clear payload");
            end else if (commands_seen == 1) begin
                if (command_opcode !== 8'h41 || command_length_bytes !== 64)
                    $fatal(1, "bad textured triangle command");
                if (command_data[511:384] !== memory[4])
                    $fatal(1, "bad fourth command beat");
            end
        end
    end

    initial begin
        memory[0] = {64'b0, 32'h0000_1234, 16'd1, 8'h00, 8'h03};
        memory[1] = {96'h3333_2222_1111_0000_aaaa_bbbb, 16'd4, 8'h00, 8'h41};
        memory[2] = 128'h1111_2222_3333_4444_5555_6666_7777_8888;
        memory[3] = 128'h9999_aaaa_bbbb_cccc_dddd_eeee_ffff_0000;
        memory[4] = 128'hdddd_cccc_bbbb_aaaa_9999_8888_7777_6666;

        repeat (4) @(posedge clk);
        reset_n <= 1;
        enable <= 1;
        ring_tail <= 32'h10;
        wait (commands_seen == 1);
        wait (ring_head == 32'h10);
        @(negedge clk);
        ring_tail = 32'h50;
        wait (commands_seen == 2);
        wait (ring_head == 32'h50);
        if (read_transactions != 2)
            $fatal(1, "expected two burst reads, got %0d",
                   read_transactions);

        @(negedge clk);
        enable = 0;
        ring_base = 32'h0200_0004;
        ring_head = 0;
        ring_tail = 16;
        @(negedge clk);
        enable = 1;
        wait (fault_valid);
        if (fault_code !== 32'h10)
            $fatal(1, "bad ring fault code");

        $display("VOXEL_COMMAND_PROCESSOR_SIM_PASS commands=%0d", commands_seen);
        $finish;
    end

    initial begin
        #10000;
        $display("timeout state=%0d head=%h tail=%h read=%b addr=%h pending=%b valid=%b commands=%0d fault=%h fault_addr=%h",
                 dut.state, ring_head, ring_tail, ddr_read, ddr_address,
                 response_pending, ddr_readdatavalid, commands_seen,
                 fault_code, fault_address);
        $fatal(1, "timeout");
    end
endmodule
