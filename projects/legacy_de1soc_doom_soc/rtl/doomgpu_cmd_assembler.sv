module doomgpu_cmd_assembler (
    input  logic         clk,
    input  logic         reset_n,
    input  logic         clear,

    input  logic         word_valid,
    output logic         word_ready,
    input  logic [31:0]  word_data,

    output logic         command_valid,
    input  logic         command_ready,
    output logic [511:0] command_data,
    output logic [4:0]   partial_word_count
);
    timeunit 1ns;
    timeprecision 1ps;

    logic [3:0] write_index;

    assign word_ready = !command_valid;
    assign partial_word_count = command_valid ? 5'd16 : {1'b0, write_index};

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            write_index <= '0;
            command_valid <= 1'b0;
            command_data <= '0;
        end else if (clear) begin
            write_index <= '0;
            command_valid <= 1'b0;
            command_data <= '0;
        end else begin
            if (command_valid && command_ready) begin
                command_valid <= 1'b0;
                write_index <= '0;
            end

            if (word_valid && word_ready) begin
                command_data[write_index * 32 +: 32] <= word_data;
                if (write_index == 4'd15) begin
                    command_valid <= 1'b1;
                    write_index <= '0;
                end else begin
                    write_index <= write_index + 1'b1;
                end
            end
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge clk) begin
        if (reset_n && !clear) begin
            assert (!(command_valid && word_ready))
                else $fatal(1, "assembler accepted a word while holding a packet");
        end
    end
`endif
endmodule
