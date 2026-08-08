`timescale 1ns/1ps

module voxel_command_processor (
    input  logic         clk,
    input  logic         reset_n,

    input  logic         enable,
    input  logic [31:0]  ring_base,
    input  logic [31:0]  ring_size,
    input  logic [31:0]  ring_head,
    input  logic [31:0]  ring_tail,
    output logic         head_write,
    output logic [31:0]  head_value,

    output logic [31:0]  ddr_address,
    output logic         ddr_read,
    output logic [7:0]   ddr_burstcount,
    input  logic         ddr_waitrequest,
    input  logic [127:0] ddr_readdata,
    input  logic         ddr_readdatavalid,

    output logic         command_valid,
    input  logic         command_ready,
    output logic [7:0]   command_opcode,
    output logic [15:0]  command_length_bytes,
    output logic [511:0] command_data,

    output logic         fault_valid,
    output logic [31:0]  fault_code,
    output logic [31:0]  fault_address
);

    localparam logic [31:0] DDR_BYTES       = 32'h4000_0000;
    localparam logic [31:0] FAULT_RING_CFG  = 32'h0000_0010;
    localparam logic [31:0] FAULT_CMD_LEN   = 32'h0000_0011;

    typedef enum logic [2:0] {
        S_IDLE,
        S_PLAN_DISTANCE,
        S_PLAN_LIMIT,
        S_PLAN_BURST,
        S_ISSUE,
        S_WAIT,
        S_FAULT
    } state_t;

    state_t state;
    logic fetch_synced;
    logic [31:0] fetch_offset;
    logic [511:0] fetch_cache;
    logic [2:0] cache_beats;
    logic [2:0] request_beats;
    logic [2:0] response_beats;
    logic [27:0] available_beats_q;
    logic [27:0] uncached_beats_q;
    logic [27:0] boundary_beats_q;
    logic [2:0] needed_beats_q;
    logic output_valid;
    logic [2:0] output_length_beats;
    logic [31:0] output_end_offset;

    logic [31:0] request_offset;
    logic [15:0] cached_length_field;

    function automatic logic is_power_of_two(input logic [31:0] value);
        begin
            is_power_of_two = (value != 0) && ((value & (value - 1)) == 0);
        end
    endfunction

    function automatic logic [31:0] wrapped_add(
        input logic [31:0] offset,
        input logic [31:0] amount,
        input logic [31:0] size
    );
        begin
            wrapped_add = (offset + amount) & (size - 1);
        end
    endfunction

    always @* begin
        ddr_read = 1'b0;
        ddr_address = 32'b0;
        ddr_burstcount = request_beats;
        command_valid = output_valid;
        command_opcode = command_data[7:0];
        command_length_bytes = {13'b0, output_length_beats} << 4;

        case (state)
            S_ISSUE: begin
                ddr_read = 1'b1;
                ddr_address = ring_base + request_offset;
            end
            default: begin end
        endcase
    end

    /*
     * The cache is also a small command prefetch buffer. A four-beat DDR
     * burst may contain several short commands; after one is dispatched the
     * remaining beats are shifted down and parsed without being read again.
     */
    always @* cached_length_field = fetch_cache[31:16];

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state <= S_IDLE;
            fetch_synced <= 1'b0;
            fetch_offset <= 32'b0;
            fetch_cache <= 512'b0;
            cache_beats <= 3'b0;
            request_beats <= 3'b0;
            response_beats <= 3'b0;
            request_offset <= 32'b0;
            available_beats_q <= 0;
            uncached_beats_q <= 0;
            boundary_beats_q <= 0;
            needed_beats_q <= 0;
            output_valid <= 1'b0;
            output_length_beats <= 3'b0;
            output_end_offset <= 32'b0;
            head_write <= 1'b0;
            head_value <= 32'b0;
            command_data <= 512'b0;
            fault_valid <= 1'b0;
            fault_code <= 32'b0;
            fault_address <= 32'b0;
        end else begin
            head_write <= 1'b0;
            fault_valid <= 1'b0;

            if (!enable) begin
                state <= S_IDLE;
                fetch_synced <= 1'b0;
                cache_beats <= 0;
                output_valid <= 1'b0;
            end else begin
                if (output_valid && command_ready) begin
                    head_value <= output_end_offset;
                    head_write <= 1'b1;
                    output_valid <= 1'b0;
                end

                case (state)
                    S_IDLE: begin
                        if (!fetch_synced) begin
                            if (!is_power_of_two(ring_size) || ring_size < 16 ||
                                ring_base[3:0] != 0 || ring_head[3:0] != 0 ||
                                ring_tail[3:0] != 0 ||
                                ring_head >= ring_size || ring_tail >= ring_size ||
                                ring_base >= DDR_BYTES ||
                                ring_size > (DDR_BYTES - ring_base)) begin
                                fault_code <= FAULT_RING_CFG;
                                fault_address <= ring_base + ring_head;
                                fault_valid <= 1'b1;
                                state <= S_FAULT;
                            end else begin
                                fetch_offset <= ring_head;
                                fetch_synced <= 1'b1;
                            end
                        end else if (!output_valid) begin
                            if (cache_beats != 0 &&
                                (cached_length_field < 1 ||
                                 cached_length_field > 4)) begin
                                fault_code <= FAULT_CMD_LEN;
                                fault_address <= ring_base + fetch_offset;
                                fault_valid <= 1'b1;
                                state <= S_FAULT;
                            end else if (cache_beats != 0 &&
                                         cache_beats >= cached_length_field) begin
                                command_data <= fetch_cache;
                                output_length_beats <=
                                    cached_length_field[2:0];
                                output_end_offset <= wrapped_add(
                                    fetch_offset,
                                    {12'b0, cached_length_field, 4'b0},
                                    ring_size);
                                output_valid <= 1'b1;
                                fetch_offset <= wrapped_add(
                                    fetch_offset,
                                    {12'b0, cached_length_field, 4'b0},
                                    ring_size);
                                case (cached_length_field)
                                    16'd1: fetch_cache <=
                                        {128'b0, fetch_cache[511:128]};
                                    16'd2: fetch_cache <=
                                        {256'b0, fetch_cache[511:256]};
                                    16'd3: fetch_cache <=
                                        {384'b0, fetch_cache[511:384]};
                                    default: fetch_cache <= 512'b0;
                                endcase
                                cache_beats <=
                                    cache_beats - cached_length_field[2:0];
                            end else if (fetch_offset != ring_tail)
                                state <= S_PLAN_DISTANCE;
                        end
                    end

                    /*
                     * Three short planning stages intentionally spend ALM
                     * registers. They remove the former ring-tail subtract
                     * -> cache compare -> burst clamp chain from the 100 MHz
                     * command control path.
                     */
                    S_PLAN_DISTANCE: begin
                        if (ring_tail >= fetch_offset)
                            available_beats_q <=
                                (ring_tail - fetch_offset) >> 4;
                        else
                            available_beats_q <=
                                (ring_size - fetch_offset + ring_tail) >> 4;
                        state <= S_PLAN_LIMIT;
                    end

                    S_PLAN_LIMIT: begin
                        if (available_beats_q > cache_beats)
                            uncached_beats_q <=
                                available_beats_q - cache_beats;
                        else
                            uncached_beats_q <= 0;
                        request_offset <= wrapped_add(
                            fetch_offset,
                            {25'b0, cache_beats, 4'b0}, ring_size);
                        boundary_beats_q <=
                            (ring_size - wrapped_add(
                                fetch_offset,
                                {25'b0, cache_beats, 4'b0},
                                ring_size)) >> 4;
                        if (cache_beats != 0 &&
                            cached_length_field >= 1 &&
                            cached_length_field <= 4)
                            needed_beats_q <=
                                cached_length_field[2:0] - cache_beats;
                        else
                            needed_beats_q <= 4 - cache_beats;
                        state <= S_PLAN_BURST;
                    end

                    S_PLAN_BURST: begin
                        response_beats <= 0;
                        if (uncached_beats_q == 0 ||
                            boundary_beats_q == 0 ||
                            needed_beats_q == 0) begin
                            state <= S_IDLE;
                        end else begin
                            if (uncached_beats_q < needed_beats_q)
                                request_beats <= uncached_beats_q[2:0];
                            else if (boundary_beats_q < needed_beats_q)
                                request_beats <= boundary_beats_q[2:0];
                            else
                                request_beats <= needed_beats_q;
                            state <= S_ISSUE;
                        end
                    end

                    S_ISSUE:
                        if (!ddr_waitrequest)
                            state <= S_WAIT;

                    S_WAIT: begin
                        if (ddr_readdatavalid) begin
                            fetch_cache[(cache_beats + response_beats) * 128
                                        +: 128] <= ddr_readdata;
                            if (response_beats + 1 == request_beats) begin
                                cache_beats <= cache_beats + request_beats;
                                response_beats <= 0;
                                state <= S_IDLE;
                            end else begin
                                response_beats <= response_beats + 1'b1;
                            end
                        end
                    end

                    S_FAULT: begin
                        output_valid <= 1'b0;
                        cache_beats <= 0;
                    end

                    default:
                        state <= S_IDLE;
                endcase
            end
        end
    end

endmodule
