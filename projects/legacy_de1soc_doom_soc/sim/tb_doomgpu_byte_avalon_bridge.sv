module tb_doomgpu_byte_avalon_bridge;
    timeunit 1ns;
    timeprecision 1ps;

    localparam logic [31:0] TEST_ARENA_BASE = 32'h1000_0000;
    localparam integer TEST_ARENA_BYTES = 16 * 1024;
    localparam logic [31:0] TEST_ARENA_SIZE = TEST_ARENA_BYTES;
    localparam integer RANDOM_OPERATIONS = 500;

    logic clk;
    logic reset_n;

    logic [31:0] arena_base;
    logic [31:0] arena_size;
    logic byte_request_valid;
    logic byte_request_ready;
    logic byte_request_write;
    logic [31:0] byte_request_address;
    logic [7:0] byte_request_wdata;
    logic byte_response_valid;
    logic byte_response_ready;
    logic [7:0] byte_response_rdata;
    logic byte_response_error;
    logic [7:0] byte_response_bounds_flags;

    logic [31:0] avm_address;
    logic avm_read;
    logic avm_write;
    logic [7:0] avm_burstcount;
    logic [15:0] avm_byteenable;
    logic [127:0] avm_writedata;
    logic avm_waitrequest;
    logic [127:0] avm_readdata;
    logic avm_readdatavalid;
    logic [1:0] avm_response;

    logic [7:0] slave_memory [0:TEST_ARENA_BYTES-1];
    logic [7:0] expected_memory [0:TEST_ARENA_BYTES-1];

    logic slave_read_pending;
    logic [31:0] slave_read_address;
    logic [1:0] slave_read_response;
    integer slave_read_delay;
    logic inject_next_read_error;
    logic [31:0] slave_random_state;

    integer accepted_transfers;
    integer accepted_reads;
    integer accepted_writes;
    integer rejected_requests;
    integer request_count;

    logic stall_tracking;
    logic stable_read;
    logic stable_write;
    logic [31:0] stable_address;
    logic [7:0] stable_burstcount;
    logic [15:0] stable_byteenable;
    logic [127:0] stable_writedata;

    logic response_stall_tracking;
    logic [7:0] stable_response_rdata;
    logic stable_response_error;
    logic [7:0] stable_response_flags;

    integer initialization_index;
    integer lane_index;
    integer random_index;
    integer random_seed;
    integer random_offset;
    logic [31:0] seed_discard;
    logic random_write;
    logic [7:0] random_data;

    doomgpu_byte_avalon_bridge #(
        .REQUEST_ADDRESS_IS_OFFSET(1'b1),
        .ENFORCE_4K_BOUNDARY(1'b1),
        .CHECK_AVM_READ_RESPONSE(1'b1)
    ) dut (
        .clk,
        .reset_n,
        .arena_base,
        .arena_size,
        .byte_request_valid,
        .byte_request_ready,
        .byte_request_write,
        .byte_request_address,
        .byte_request_wdata,
        .byte_response_valid,
        .byte_response_ready,
        .byte_response_rdata,
        .byte_response_error,
        .byte_response_bounds_flags,
        .avm_address,
        .avm_read,
        .avm_write,
        .avm_burstcount,
        .avm_byteenable,
        .avm_writedata,
        .avm_waitrequest,
        .avm_readdata,
        .avm_readdatavalid,
        .avm_response
    );

    always #5 clk = ~clk;

    function automatic [127:0] make_read_beat(
        input logic [31:0] beat_address
    );
        integer byte_index;
        integer memory_index;
        begin
            make_read_beat = 128'd0;
            for (byte_index = 0; byte_index < 16;
                 byte_index = byte_index + 1) begin
                memory_index = beat_address - TEST_ARENA_BASE + byte_index;
                if ((memory_index >= 0) &&
                    (memory_index < TEST_ARENA_BYTES))
                    make_read_beat[(byte_index * 8) +: 8] =
                        slave_memory[memory_index];
            end
        end
    endfunction

    function automatic integer count_byte_enables(
        input logic [15:0] byte_enables
    );
        integer bit_index;
        begin
            count_byte_enables = 0;
            for (bit_index = 0; bit_index < 16;
                 bit_index = bit_index + 1)
                count_byte_enables = count_byte_enables +
                                     byte_enables[bit_index];
        end
    endfunction

    // Random-backpressure, variable-latency model of the HPS F2SDRAM port.
    // A deterministic LFSR keeps this behavior reproducible independently of
    // the test stimulus process's $urandom stream.
    always @(posedge clk or negedge reset_n) begin
        integer write_lane;
        integer write_memory_index;
        if (!reset_n) begin
            avm_waitrequest <= 1'b1;
            avm_readdata <= 128'd0;
            avm_readdatavalid <= 1'b0;
            avm_response <= 2'b00;
            slave_read_pending <= 1'b0;
            slave_read_address <= 32'd0;
            slave_read_response <= 2'b00;
            slave_read_delay <= 0;
            inject_next_read_error <= 1'b0;
            slave_random_state <= 32'h6d5a_56a9;
            accepted_transfers <= 0;
            accepted_reads <= 0;
            accepted_writes <= 0;
        end else begin
            slave_random_state <= {
                slave_random_state[30:0],
                slave_random_state[31] ^ slave_random_state[21] ^
                slave_random_state[1] ^ slave_random_state[0]
            };
            avm_waitrequest <= slave_random_state[0] &&
                               slave_random_state[3];
            avm_readdatavalid <= 1'b0;
            avm_response <= 2'b00;

            if (avm_read && !avm_waitrequest) begin
                if (slave_read_pending)
                    $fatal(1, "bridge issued a second read while one was pending");
                slave_read_pending <= 1'b1;
                slave_read_address <= avm_address;
                slave_read_delay <= slave_random_state[6:4];
                slave_read_response <= inject_next_read_error ?
                                       2'b10 : 2'b00;
                inject_next_read_error <= 1'b0;
                accepted_transfers <= accepted_transfers + 1;
                accepted_reads <= accepted_reads + 1;
            end

            if (avm_write && !avm_waitrequest) begin
                if (count_byte_enables(avm_byteenable) != 1)
                    $fatal(1, "write did not select exactly one byte lane: %04x",
                           avm_byteenable);
                write_lane = 0;
                for (integer selected_lane = 0; selected_lane < 16;
                     selected_lane = selected_lane + 1)
                    if (avm_byteenable[selected_lane])
                        write_lane = selected_lane;
                write_memory_index = avm_address - TEST_ARENA_BASE +
                                     write_lane;
                if ((write_memory_index < 0) ||
                    (write_memory_index >= TEST_ARENA_BYTES))
                    $fatal(1, "accepted write escaped test arena: %08x lane=%0d",
                           avm_address, write_lane);
                slave_memory[write_memory_index] <=
                    avm_writedata[(write_lane * 8) +: 8];
                accepted_transfers <= accepted_transfers + 1;
                accepted_writes <= accepted_writes + 1;
            end

            if (slave_read_pending) begin
                if (slave_read_delay == 0) begin
                    avm_readdata <= make_read_beat(slave_read_address);
                    avm_response <= slave_read_response;
                    avm_readdatavalid <= 1'b1;
                    slave_read_pending <= 1'b0;
                end else begin
                    slave_read_delay <= slave_read_delay - 1;
                end
            end
        end
    end

    // Protocol assertions: command fields may not change or disappear while
    // waitrequest is asserted, and accepted beat formatting is exact.
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            stall_tracking <= 1'b0;
            stable_read <= 1'b0;
            stable_write <= 1'b0;
            stable_address <= 32'd0;
            stable_burstcount <= 8'd0;
            stable_byteenable <= 16'd0;
            stable_writedata <= 128'd0;
        end else begin
            if (avm_read && avm_write)
                $fatal(1, "read and write asserted together");
            if ((avm_read || avm_write) &&
                ((avm_address[3:0] != 4'd0) ||
                 (avm_burstcount != 8'd1) ||
                 (count_byte_enables(avm_byteenable) != 1)))
                $fatal(1, "malformed Avalon byte transfer");

            if (stall_tracking) begin
                if (!(avm_read || avm_write))
                    $fatal(1, "Avalon command disappeared while stalled");
                if ((avm_read !== stable_read) ||
                    (avm_write !== stable_write) ||
                    (avm_address !== stable_address) ||
                    (avm_burstcount !== stable_burstcount) ||
                    (avm_byteenable !== stable_byteenable) ||
                    (avm_writedata !== stable_writedata))
                    $fatal(1, "Avalon command fields changed while stalled");
                if (!avm_waitrequest)
                    stall_tracking <= 1'b0;
            end else if ((avm_read || avm_write) && avm_waitrequest) begin
                stall_tracking <= 1'b1;
                stable_read <= avm_read;
                stable_write <= avm_write;
                stable_address <= avm_address;
                stable_burstcount <= avm_burstcount;
                stable_byteenable <= avm_byteenable;
                stable_writedata <= avm_writedata;
            end
        end
    end

    // The byte response is a ready/valid channel as well.  Verify that data
    // and diagnostics remain stable under upstream backpressure.
    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            response_stall_tracking <= 1'b0;
            stable_response_rdata <= 8'd0;
            stable_response_error <= 1'b0;
            stable_response_flags <= 8'd0;
        end else begin
            if (response_stall_tracking) begin
                if (!byte_response_valid)
                    $fatal(1, "byte response disappeared while stalled");
                if ((byte_response_rdata !== stable_response_rdata) ||
                    (byte_response_error !== stable_response_error) ||
                    (byte_response_bounds_flags !== stable_response_flags))
                    $fatal(1, "byte response fields changed while stalled");
                if (byte_response_ready)
                    response_stall_tracking <= 1'b0;
            end else if (byte_response_valid && !byte_response_ready) begin
                response_stall_tracking <= 1'b1;
                stable_response_rdata <= byte_response_rdata;
                stable_response_error <= byte_response_error;
                stable_response_flags <= byte_response_bounds_flags;
            end
        end
    end

    task automatic issue_request(
        input logic request_write,
        input logic [31:0] request_address,
        input logic [7:0] request_wdata,
        input logic expected_error,
        input logic [7:0] expected_rdata,
        input logic expected_accept,
        input logic expected_bounds_error
    );
        integer transfers_before;
        integer timeout_cycles;
        integer response_hold_cycles;
        begin
            transfers_before = accepted_transfers;
            request_count = request_count + 1;

            @(negedge clk);
            byte_request_write = request_write;
            byte_request_address = request_address;
            byte_request_wdata = request_wdata;
            byte_request_valid = 1'b1;

            timeout_cycles = 0;
            while (!byte_request_ready) begin
                @(posedge clk);
                timeout_cycles = timeout_cycles + 1;
                if (timeout_cycles > 1000)
                    $fatal(1, "request handshake timeout request=%0d",
                           request_count);
            end
            @(posedge clk);
            @(negedge clk);
            byte_request_valid = 1'b0;

            timeout_cycles = 0;
            while (!byte_response_valid) begin
                @(posedge clk);
                timeout_cycles = timeout_cycles + 1;
                if (timeout_cycles > 1000)
                    $fatal(1, "response timeout request=%0d",
                           request_count);
            end

            if (byte_response_error !== expected_error)
                $fatal(1,
                       "response error mismatch request=%0d address=%08x got=%0d expected=%0d flags=%02x",
                       request_count, request_address, byte_response_error,
                       expected_error, byte_response_bounds_flags);
            if (!expected_error && !request_write &&
                (byte_response_rdata !== expected_rdata))
                $fatal(1,
                       "read data mismatch request=%0d address=%08x got=%02x expected=%02x",
                       request_count, request_address, byte_response_rdata,
                       expected_rdata);
            if (expected_bounds_error &&
                (byte_response_bounds_flags == 8'd0))
                $fatal(1, "missing bounds diagnostics request=%0d",
                       request_count);
            if (!expected_bounds_error &&
                (byte_response_bounds_flags != 8'd0))
                $fatal(1, "unexpected bounds diagnostics request=%0d flags=%02x",
                       request_count, byte_response_bounds_flags);

            // Exercise response backpressure for zero through three cycles.
            response_hold_cycles = (request_address ^ request_wdata) & 3;
            repeat (response_hold_cycles) @(posedge clk);
            @(negedge clk);
            byte_response_ready = 1'b1;
            @(posedge clk);
            @(negedge clk);
            byte_response_ready = 1'b0;

            if ((accepted_transfers - transfers_before) != expected_accept)
                $fatal(1,
                       "Avalon issue count mismatch request=%0d got=%0d expected=%0d",
                       request_count, accepted_transfers - transfers_before,
                       expected_accept);
            if (!expected_accept)
                rejected_requests = rejected_requests + 1;
        end
    endtask

    initial begin
        clk = 1'b0;
        reset_n = 1'b0;
        arena_base = TEST_ARENA_BASE;
        arena_size = TEST_ARENA_SIZE;
        byte_request_valid = 1'b0;
        byte_request_write = 1'b0;
        byte_request_address = 32'd0;
        byte_request_wdata = 8'd0;
        byte_response_ready = 1'b0;
        rejected_requests = 0;
        request_count = 0;
        random_seed = 32'h4252_2026;
        seed_discard = $urandom(random_seed);

        for (initialization_index = 0;
             initialization_index < TEST_ARENA_BYTES;
             initialization_index = initialization_index + 1) begin
            slave_memory[initialization_index] =
                (initialization_index * 8'h3d) ^ 8'ha7;
            expected_memory[initialization_index] =
                (initialization_index * 8'h3d) ^ 8'ha7;
        end

        // Reset must suppress both sides even if a requester is active.
        byte_request_valid = 1'b1;
        repeat (4) begin
            @(posedge clk);
            if (avm_read || avm_write || byte_response_valid)
                $fatal(1, "transfer escaped while reset was asserted");
        end
        @(negedge clk);
        byte_request_valid = 1'b0;
        reset_n = 1'b1;
        repeat (2) @(posedge clk);

        // Exercise every byte lane with a write followed by a read.
        for (lane_index = 0; lane_index < 16;
             lane_index = lane_index + 1) begin
            issue_request(1'b1, 32'h0000_0200 + lane_index,
                          8'h80 + lane_index, 1'b0, 8'd0, 1'b1, 1'b0);
            expected_memory[16'h0200 + lane_index] = 8'h80 + lane_index;
        end
        for (lane_index = 0; lane_index < 16;
             lane_index = lane_index + 1)
            issue_request(1'b0, 32'h0000_0200 + lane_index, 8'd0,
                          1'b0, expected_memory[16'h0200 + lane_index],
                          1'b1, 1'b0);

        // Arena endpoints and the two bytes on opposite sides of a 4 KiB
        // boundary are independently legal one-byte requests.
        issue_request(1'b0, 32'h0000_0000, 8'd0, 1'b0,
                      expected_memory[0], 1'b1, 1'b0);
        issue_request(1'b0, TEST_ARENA_SIZE - 1, 8'd0, 1'b0,
                      expected_memory[TEST_ARENA_BYTES - 1], 1'b1, 1'b0);
        issue_request(1'b0, 32'h0000_0fff, 8'd0, 1'b0,
                      expected_memory[16'h0fff], 1'b1, 1'b0);
        issue_request(1'b0, 32'h0000_1000, 8'd0, 1'b0,
                      expected_memory[16'h1000], 1'b1, 1'b0);

        // Bounds failures must return an error without issuing Avalon.
        issue_request(1'b0, TEST_ARENA_SIZE, 8'd0,
                      1'b1, 8'd0, 1'b0, 1'b1);
        issue_request(1'b1, TEST_ARENA_SIZE + 17, 8'h55,
                      1'b1, 8'd0, 1'b0, 1'b1);
        issue_request(1'b0, 32'hffff_ffff, 8'd0,
                      1'b1, 8'd0, 1'b0, 1'b1);

        arena_size = 32'd0;
        issue_request(1'b0, 32'd0, 8'd0,
                      1'b1, 8'd0, 1'b0, 1'b1);
        arena_base = 32'hffff_fff0;
        arena_size = 32'h0000_0100;
        issue_request(1'b0, 32'h0000_0020, 8'd0,
                      1'b1, 8'd0, 1'b0, 1'b1);
        arena_base = TEST_ARENA_BASE;
        arena_size = TEST_ARENA_SIZE;

        // Optional Avalon read-response checking propagates a downstream
        // SLVERR without misclassifying it as a bounds error.
        inject_next_read_error = 1'b1;
        issue_request(1'b0, 32'h0000_0123, 8'd0,
                      1'b1, 8'd0, 1'b1, 1'b0);

        // Scoreboard-driven random traffic covers waitrequest, read latency,
        // response backpressure, and repeated accesses to arbitrary lanes.
        for (random_index = 0; random_index < RANDOM_OPERATIONS;
             random_index = random_index + 1) begin
            random_offset = $urandom % TEST_ARENA_BYTES;
            random_write = $urandom_range(1, 0);
            random_data = $urandom;
            if (random_write) begin
                issue_request(1'b1, random_offset, random_data,
                              1'b0, 8'd0, 1'b1, 1'b0);
                expected_memory[random_offset] = random_data;
            end else begin
                issue_request(1'b0, random_offset, 8'd0,
                              1'b0, expected_memory[random_offset],
                              1'b1, 1'b0);
            end
        end

        if (accepted_transfers != (accepted_reads + accepted_writes))
            $fatal(1, "accepted transfer accounting mismatch");
        if (accepted_reads == 0 || accepted_writes == 0)
            $fatal(1, "random test did not cover both transfer directions");
        if (rejected_requests < 5)
            $fatal(1, "insufficient rejected-boundary coverage");

        $display(
            "DOOMGPU_BYTE_AVALON_BRIDGE_PASS requests=%0d accepted=%0d reads=%0d writes=%0d rejected=%0d seed=%08x",
            request_count, accepted_transfers, accepted_reads,
            accepted_writes, rejected_requests, random_seed);
        $finish;
    end
endmodule
