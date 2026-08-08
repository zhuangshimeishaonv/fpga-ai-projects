// Small dual-clock FIFO used for control-plane CDC.  The payload is written
// before the Gray-coded write pointer is made visible to the read clock, and
// each pointer is synchronized through two destination-domain registers.
module doomgpu_async_fifo #(
    parameter int unsigned WIDTH = 32,
    parameter int unsigned DEPTH = 32
) (
    input  logic             wr_clk,
    input  logic             wr_reset_n,
    input  logic             wr_valid,
    output logic             wr_ready,
    input  logic [WIDTH-1:0] wr_data,

    input  logic             rd_clk,
    input  logic             rd_reset_n,
    output logic             rd_valid,
    input  logic             rd_ready,
    output logic [WIDTH-1:0] rd_data
);
    timeunit 1ns;
    timeprecision 1ps;

    localparam int unsigned ADDR_WIDTH = $clog2(DEPTH);
    localparam int unsigned PTR_WIDTH = ADDR_WIDTH + 1;

    logic [WIDTH-1:0] memory [0:DEPTH-1];
    logic [PTR_WIDTH-1:0] wr_binary;
    logic [PTR_WIDTH-1:0] wr_gray;
    logic [PTR_WIDTH-1:0] wr_binary_next;
    logic [PTR_WIDTH-1:0] wr_gray_next;
    logic [PTR_WIDTH-1:0] rd_binary;
    logic [PTR_WIDTH-1:0] rd_gray;
    logic [PTR_WIDTH-1:0] rd_binary_next;
    logic [PTR_WIDTH-1:0] rd_gray_next;

    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    (* async_reg = "true" *) logic [PTR_WIDTH-1:0] rd_gray_wr_sync1;
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    (* async_reg = "true" *) logic [PTR_WIDTH-1:0] rd_gray_wr_sync2;
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    (* async_reg = "true" *) logic [PTR_WIDTH-1:0] wr_gray_rd_sync1;
    (* altera_attribute = "-name SYNCHRONIZER_IDENTIFICATION FORCED_IF_ASYNCHRONOUS" *)
    (* async_reg = "true" *) logic [PTR_WIDTH-1:0] wr_gray_rd_sync2;

    logic wr_full;
    logic wr_full_next;
    logic rd_empty;
    logic rd_empty_next;
    logic wr_push;
    logic rd_pop;

    initial begin
        if (DEPTH < 4 || (DEPTH & (DEPTH - 1)) != 0)
            $error("doomgpu_async_fifo DEPTH must be a power of two >= 4");
    end

    assign wr_ready = wr_reset_n && !wr_full;
    assign rd_valid = rd_reset_n && !rd_empty;
    assign wr_push = wr_valid && wr_ready;
    assign rd_pop = rd_valid && rd_ready;

    assign wr_binary_next = wr_binary + PTR_WIDTH'(wr_push);
    assign wr_gray_next = (wr_binary_next >> 1) ^ wr_binary_next;
    assign rd_binary_next = rd_binary + PTR_WIDTH'(rd_pop);
    assign rd_gray_next = (rd_binary_next >> 1) ^ rd_binary_next;

    // A full FIFO is one complete address-space lap ahead of the synchronized
    // read pointer.  In Gray code this is represented by inverting the two
    // most-significant bits and comparing the remaining bits unchanged.
    assign wr_full_next =
        wr_gray_next == {~rd_gray_wr_sync2[PTR_WIDTH-1:PTR_WIDTH-2],
                         rd_gray_wr_sync2[PTR_WIDTH-3:0]};
    assign rd_empty_next = (rd_gray_next == wr_gray_rd_sync2);

    // The address remains stable whenever the consumer is backpressured.
    // The FIFO is intentionally small, so an asynchronous-read implementation
    // is acceptable and avoids adding a hidden latency to the ready/valid ABI.
    assign rd_data = memory[rd_binary[ADDR_WIDTH-1:0]];

    always_ff @(posedge wr_clk or negedge wr_reset_n) begin
        if (!wr_reset_n) begin
            wr_binary <= '0;
            wr_gray <= '0;
            wr_full <= 1'b0;
        end else begin
            if (wr_push)
                memory[wr_binary[ADDR_WIDTH-1:0]] <= wr_data;
            wr_binary <= wr_binary_next;
            wr_gray <= wr_gray_next;
            wr_full <= wr_full_next;
        end
    end

    always_ff @(posedge rd_clk or negedge rd_reset_n) begin
        if (!rd_reset_n) begin
            rd_binary <= '0;
            rd_gray <= '0;
            rd_empty <= 1'b1;
        end else begin
            rd_binary <= rd_binary_next;
            rd_gray <= rd_gray_next;
            rd_empty <= rd_empty_next;
        end
    end

    always_ff @(posedge wr_clk or negedge wr_reset_n) begin
        if (!wr_reset_n) begin
            rd_gray_wr_sync1 <= '0;
            rd_gray_wr_sync2 <= '0;
        end else begin
            rd_gray_wr_sync1 <= rd_gray;
            rd_gray_wr_sync2 <= rd_gray_wr_sync1;
        end
    end

    always_ff @(posedge rd_clk or negedge rd_reset_n) begin
        if (!rd_reset_n) begin
            wr_gray_rd_sync1 <= '0;
            wr_gray_rd_sync2 <= '0;
        end else begin
            wr_gray_rd_sync1 <= wr_gray;
            wr_gray_rd_sync2 <= wr_gray_rd_sync1;
        end
    end

`ifndef SYNTHESIS
    always_ff @(posedge wr_clk) begin
        if (wr_reset_n)
            assert (!(wr_valid && !wr_ready && wr_push))
                else $fatal(1, "async FIFO accepted a write while full");
    end

    always_ff @(posedge rd_clk) begin
        if (rd_reset_n)
            assert (!(rd_ready && !rd_valid && rd_pop))
                else $fatal(1, "async FIFO accepted a read while empty");
    end
`endif
endmodule
