`timescale 1ns/1ps

/*
 * Fixed-priority arbiter for the single 128-bit F2SDRAM Avalon-MM master.
 *
 * Clients (highest priority first):
 *   0  VGA scanout        read   (starving it corrupts the display)
 *   1  tile flusher       write
 *   2  command processor  read
 *   3  DMA self-test      write
 *
 * The grant is locked from request to acceptance so a client's address
 * never changes mid-transaction; re-arbitration happens on every accepted
 * beat.  All transactions are single-beat (burstcount 1).  Read data is
 * broadcast; readdatavalid is routed by a small in-order tag queue.
 */
module voxel_ddr_arbiter (
    input  logic         clk,
    input  logic         reset_n,

    input  logic [31:0]  scan_address,
    input  logic         scan_read,
    output logic         scan_waitrequest,
    output logic         scan_readdatavalid,

    input  logic [31:0]  flush_address,
    input  logic         flush_write,
    input  logic [127:0] flush_writedata,
    output logic         flush_waitrequest,

    input  logic [31:0]  cmd_address,
    input  logic         cmd_read,
    input  logic [7:0]   cmd_burstcount,
    output logic         cmd_waitrequest,
    output logic         cmd_readdatavalid,

    input  logic [31:0]  dma_address,
    input  logic         dma_write,
    input  logic [127:0] dma_writedata,
    output logic         dma_waitrequest,

    output logic [31:0]  ddr_address,
    output logic         ddr_read,
    output logic         ddr_write,
    output logic [127:0] ddr_writedata,
    output logic [15:0]  ddr_byteenable,
    output logic [7:0]   ddr_burstcount,
    input  logic         ddr_waitrequest,
    input  logic         ddr_readdatavalid
);
    localparam logic [2:0] G_SCAN  = 3'd0;
    localparam logic [2:0] G_FLUSH = 3'd1;
    localparam logic [2:0] G_CMD   = 3'd2;
    localparam logic [2:0] G_DMA   = 3'd3;
    localparam logic [2:0] G_NONE  = 3'd7;

    logic [2:0] grant;
    logic granted_request;
    logic accepted;
    logic [2:0] next_pick;

    always @* begin
        case (grant)
            G_SCAN:  granted_request = scan_read;
            G_FLUSH: granted_request = flush_write;
            G_CMD:   granted_request = cmd_read;
            G_DMA:   granted_request = dma_write;
            default: granted_request = 1'b0;
        endcase
        accepted = granted_request && !ddr_waitrequest;

        if (scan_read)        next_pick = G_SCAN;
        else if (flush_write) next_pick = G_FLUSH;
        else if (cmd_read)    next_pick = G_CMD;
        else if (dma_write)   next_pick = G_DMA;
        else                  next_pick = G_NONE;
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n)
            grant <= G_NONE;
        else if (!granted_request || accepted)
            grant <= next_pick;
    end

    always @* begin
        ddr_read = 1'b0;
        ddr_write = 1'b0;
        ddr_address = 32'b0;
        ddr_writedata = flush_writedata;
        ddr_byteenable = 16'hffff;
        ddr_burstcount = 8'd1;
        case (grant)
            G_SCAN: begin
                ddr_read = scan_read;
                ddr_address = scan_address;
            end
            G_FLUSH: begin
                ddr_write = flush_write;
                ddr_address = flush_address;
                ddr_writedata = flush_writedata;
            end
            G_CMD: begin
                ddr_read = cmd_read;
                ddr_address = cmd_address;
                ddr_burstcount = cmd_burstcount;
            end
            G_DMA: begin
                ddr_write = dma_write;
                ddr_address = dma_address;
                ddr_writedata = dma_writedata;
            end
            default: begin end
        endcase
        scan_waitrequest  = (grant != G_SCAN)  || ddr_waitrequest;
        flush_waitrequest = (grant != G_FLUSH) || ddr_waitrequest;
        cmd_waitrequest   = (grant != G_CMD)   || ddr_waitrequest;
        dma_waitrequest   = (grant != G_DMA)   || ddr_waitrequest;
    end

    /* One response tag is reserved for every beat of an accepted burst. */
    logic [15:0] tag_queue;
    logic [3:0] tag_wr_ptr;
    logic [3:0] tag_rd_ptr;

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            tag_queue <= 16'b0;
            tag_wr_ptr <= 0;
            tag_rd_ptr <= 0;
        end else begin
            if (accepted && ddr_read) begin : enqueue_burst_tags
                integer tag_i;
                for (tag_i = 0; tag_i < 16; tag_i = tag_i + 1)
                    if (tag_i < ddr_burstcount)
                        tag_queue[tag_wr_ptr + tag_i[3:0]] <=
                            (grant == G_SCAN);
                tag_wr_ptr <= tag_wr_ptr + ddr_burstcount[3:0];
            end
            if (ddr_readdatavalid)
                tag_rd_ptr <= tag_rd_ptr + 1'b1;
        end
    end

    always @* begin
        scan_readdatavalid = ddr_readdatavalid && tag_queue[tag_rd_ptr];
        cmd_readdatavalid = ddr_readdatavalid && !tag_queue[tag_rd_ptr];
    end
endmodule
