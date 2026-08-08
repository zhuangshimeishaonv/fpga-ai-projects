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
    input  logic         ddr_waitrequest,
    input  logic [127:0] ddr_readdata,
    input  logic         ddr_readdatavalid,

    output logic         command_valid,
    input  logic         command_ready,
    output logic [7:0]   command_opcode,
    output logic [15:0]  command_length_bytes,
    output logic [255:0] command_data,

    output logic         fault_valid,
    output logic [31:0]  fault_code,
    output logic [31:0]  fault_address
);

    localparam logic [31:0] DDR_BYTES       = 32'h4000_0000;
    localparam logic [31:0] FAULT_RING_CFG  = 32'h0000_0010;
    localparam logic [31:0] FAULT_CMD_LEN   = 32'h0000_0011;

    typedef enum logic [2:0] {
        S_IDLE,
        S_ISSUE_FIRST,
        S_WAIT_FIRST,
        S_ISSUE_SECOND,
        S_WAIT_SECOND,
        S_DELIVER,
        S_COMMIT,
        S_FAULT
    } state_t;

    state_t state;
    logic [127:0] first_beat;
    logic [1:0] length_beats;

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
        command_valid = (state == S_DELIVER);
        command_opcode = command_data[7:0];
        command_length_bytes = {12'b0, length_beats} << 4;

        case (state)
            S_ISSUE_FIRST: begin
                ddr_read = 1'b1;
                ddr_address = ring_base + ring_head;
            end
            S_ISSUE_SECOND: begin
                ddr_read = 1'b1;
                ddr_address = ring_base + wrapped_add(ring_head, 16, ring_size);
            end
            default: begin end
        endcase
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state <= S_IDLE;
            head_write <= 1'b0;
            head_value <= 32'b0;
            first_beat <= 128'b0;
            length_beats <= 2'b0;
            command_data <= 256'b0;
            fault_valid <= 1'b0;
            fault_code <= 32'b0;
            fault_address <= 32'b0;
        end else begin
            head_write <= 1'b0;
            fault_valid <= 1'b0;

            case (state)
                S_IDLE: begin
                    if (enable && ring_head != ring_tail) begin
                        if (!is_power_of_two(ring_size) || ring_size < 16 ||
                            ring_base[3:0] != 0 || ring_head[3:0] != 0 ||
                            ring_tail[3:0] != 0 || ring_head >= ring_size ||
                            ring_tail >= ring_size || ring_base >= DDR_BYTES ||
                            ring_size > (DDR_BYTES - ring_base)) begin
                            fault_code <= FAULT_RING_CFG;
                            fault_address <= ring_base + ring_head;
                            fault_valid <= 1'b1;
                            state <= S_FAULT;
                        end else begin
                            state <= S_ISSUE_FIRST;
                        end
                    end
                end

                S_ISSUE_FIRST:
                    if (!ddr_waitrequest)
                        state <= S_WAIT_FIRST;

                S_WAIT_FIRST: begin
                    if (ddr_readdatavalid) begin
                        first_beat <= ddr_readdata;
                        command_data[127:0] <= ddr_readdata;
                        command_data[255:128] <= 128'b0;
                        if (ddr_readdata[31:16] == 16'd1) begin
                            length_beats <= 2'd1;
                            state <= S_DELIVER;
                        end else if (ddr_readdata[31:16] == 16'd2) begin
                            length_beats <= 2'd2;
                            state <= S_ISSUE_SECOND;
                        end else begin
                            fault_code <= FAULT_CMD_LEN;
                            fault_address <= ring_base + ring_head;
                            fault_valid <= 1'b1;
                            state <= S_FAULT;
                        end
                    end
                end

                S_ISSUE_SECOND:
                    if (!ddr_waitrequest)
                        state <= S_WAIT_SECOND;

                S_WAIT_SECOND: begin
                    if (ddr_readdatavalid) begin
                        command_data[127:0] <= first_beat;
                        command_data[255:128] <= ddr_readdata;
                        state <= S_DELIVER;
                    end
                end

                S_DELIVER: begin
                    if (command_ready) begin
                        head_value <= wrapped_add(
                            ring_head, {26'b0, length_beats, 4'b0}, ring_size);
                        head_write <= 1'b1;
                        state <= S_COMMIT;
                    end
                end

                /* The owner of ring_head samples head_write on this edge.
                 * Keep one isolation cycle so S_IDLE cannot observe and
                 * refetch the old head value. */
                S_COMMIT:
                    state <= S_IDLE;

                S_FAULT:
                    if (!enable)
                        state <= S_IDLE;

                default:
                    state <= S_IDLE;
            endcase
        end
    end

endmodule
