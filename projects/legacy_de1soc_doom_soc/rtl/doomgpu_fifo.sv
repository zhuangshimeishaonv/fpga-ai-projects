module doomgpu_fifo #(
    parameter int unsigned WIDTH = 32,
    parameter int unsigned DEPTH = 64
) (
    input  logic             clk,
    input  logic             reset_n,
    input  logic             clear,

    input  logic             in_valid,
    output logic             in_ready,
    input  logic [WIDTH-1:0] in_data,

    output logic             out_valid,
    input  logic             out_ready,
    output logic [WIDTH-1:0] out_data,

    output logic [$clog2(DEPTH+1)-1:0] level
);
    timeunit 1ns;
    timeprecision 1ps;

    localparam int unsigned PTR_WIDTH = $clog2(DEPTH);
    localparam int unsigned COUNT_WIDTH = $clog2(DEPTH + 1);
    localparam logic [COUNT_WIDTH-1:0] DEPTH_COUNT = COUNT_WIDTH'(DEPTH);

    logic [WIDTH-1:0] mem [0:DEPTH-1];
    logic [PTR_WIDTH-1:0] write_ptr;
    logic [PTR_WIDTH-1:0] read_ptr;
    logic push;
    logic pop;

    initial begin
        if (DEPTH < 2 || (DEPTH & (DEPTH - 1)) != 0)
            $error("doomgpu_fifo DEPTH must be a power of two and at least 2");
    end

    assign in_ready = (level != DEPTH_COUNT);
    assign out_valid = (level != 0);
    assign out_data = mem[read_ptr];
    assign push = in_valid && in_ready;
    assign pop = out_valid && out_ready;

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            write_ptr <= '0;
            read_ptr <= '0;
            level <= '0;
        end else if (clear) begin
            write_ptr <= '0;
            read_ptr <= '0;
            level <= '0;
        end else begin
            if (push) begin
                mem[write_ptr] <= in_data;
                write_ptr <= write_ptr + 1'b1;
            end

            if (pop)
                read_ptr <= read_ptr + 1'b1;

            unique case ({push, pop})
                2'b10: level <= level + 1'b1;
                2'b01: level <= level - 1'b1;
                default: level <= level;
            endcase
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge clk) begin
        if (reset_n && !clear) begin
            assert (level <= DEPTH_COUNT)
                else $fatal(1, "doomgpu_fifo level exceeded DEPTH");
        end
    end
`endif
endmodule
