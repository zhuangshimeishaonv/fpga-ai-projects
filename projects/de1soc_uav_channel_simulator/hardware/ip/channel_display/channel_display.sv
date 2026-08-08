`timescale 1ns/1ps

/*
 * Lightweight 2-D RGB565 engine and 640x480 DDR scanout.
 *
 * The command engine accelerates line and filled-rectangle primitives by
 * issuing byte-enabled 16-bit writes into a 128-bit F2SDRAM data port.
 * Software composes text/polyline/heatmap widgets from these primitives.
 */
module channel_display (
    input  logic         clk,
    input  logic         reset_n,

    input  logic [4:0]   csr_address,
    input  logic         csr_read,
    input  logic         csr_write,
    input  logic [31:0]  csr_writedata,
    input  logic [3:0]   csr_byteenable,
    output logic [31:0]  csr_readdata,
    output logic         csr_waitrequest,

    output logic [31:0]  ddr_address,
    output logic         ddr_read,
    output logic         ddr_write,
    output logic [127:0] ddr_writedata,
    output logic [15:0]  ddr_byteenable,
    output logic [7:0]   ddr_burstcount,
    input  logic         ddr_waitrequest,
    input  logic [127:0] ddr_readdata,
    input  logic         ddr_readdatavalid,

    output logic [7:0]   vga_red,
    output logic [7:0]   vga_green,
    output logic [7:0]   vga_blue,
    output logic         vga_hsync,
    output logic         vga_vsync,
    output logic         vga_blank_n,
    output logic         vga_sync_n,
    output logic         vga_clock,
    input  logic [3:0]   buttons_n
);
    localparam logic [31:0] DISPLAY_ID = 32'h4432_4431; // "D2D1"
    localparam logic [1:0] OP_LINE = 2'd1;
    localparam logic [1:0] OP_FILL_RECT = 2'd2;

    logic enabled;
    logic [31:0] fb_base;
    logic [9:0] reg_x0, reg_y0, reg_x1, reg_y1;
    logic [15:0] reg_color;
    logic [1:0] operation;
    logic busy;
    logic [31:0] draw_count;
    logic [3:0] buttons_meta;
    logic [3:0] buttons_sync;

    logic signed [11:0] cur_x, cur_y;
    logic signed [11:0] end_x, end_y;
    logic signed [12:0] line_dx, line_dy;
    logic signed [12:0] line_sx, line_sy;
    logic signed [13:0] line_err;
    logic signed [14:0] line_e2;
    logic signed [13:0] next_err;
    logic signed [11:0] next_x, next_y;
    logic line_last;
    logic draw_request;
    logic draw_skip;
    logic draw_accepted;

    logic [31:0] scan_address;
    logic scan_read;
    logic scan_waitrequest;
    logic [31:0] frame_count;
    logic [15:0] underrun_count;

    function automatic logic signed [12:0] abs_delta(
        input logic signed [11:0] a,
        input logic signed [11:0] b
    );
        logic signed [12:0] delta;
        begin
            delta = a - b;
            abs_delta = (delta < 0) ? -delta : delta;
        end
    endfunction

    always_comb begin
        line_e2 = line_err <<< 1;
        next_err = line_err;
        next_x = cur_x;
        next_y = cur_y;
        if (line_e2 >= line_dy) begin
            next_err = next_err + line_dy;
            next_x = cur_x + line_sx;
        end
        if (line_e2 <= line_dx) begin
            next_err = next_err + line_dx;
            next_y = cur_y + line_sy;
        end
        line_last = (cur_x == end_x) && (cur_y == end_y);
    end

    assign csr_waitrequest = 1'b0;
    always_comb begin
        case (csr_address)
            5'd0: csr_readdata = DISPLAY_ID;
            5'd1: csr_readdata = {27'd0, buttons_sync, enabled};
            5'd2: csr_readdata = fb_base;
            5'd3: csr_readdata = {15'd0, underrun_count, busy};
            5'd4: csr_readdata = {6'd0, reg_y0, 6'd0, reg_x0};
            5'd5: csr_readdata = {6'd0, reg_y1, 6'd0, reg_x1};
            5'd6: csr_readdata = {14'd0, operation, reg_color};
            5'd7: csr_readdata = frame_count;
            5'd8: csr_readdata = draw_count;
            default: csr_readdata = 32'd0;
        endcase
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            buttons_meta <= 4'hf;
            buttons_sync <= 4'hf;
        end else begin
            buttons_meta <= buttons_n;
            buttons_sync <= buttons_meta;
        end
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            enabled <= 1'b0;
            fb_base <= 32'h2000_0000;
            reg_x0 <= 0;
            reg_y0 <= 0;
            reg_x1 <= 0;
            reg_y1 <= 0;
            reg_color <= 0;
            operation <= 0;
            busy <= 1'b0;
            draw_count <= 0;
            cur_x <= 0;
            cur_y <= 0;
            end_x <= 0;
            end_y <= 0;
            line_dx <= 0;
            line_dy <= 0;
            line_sx <= 0;
            line_sy <= 0;
            line_err <= 0;
        end else begin
            if (csr_write && csr_byteenable[0]) begin
                case (csr_address)
                    5'd1: begin
                        enabled <= csr_writedata[0];
                        if (csr_writedata[1])
                            draw_count <= 0;
                    end
                    5'd2: fb_base <= {csr_writedata[31:4], 4'b0};
                    5'd4: begin
                        reg_x0 <= csr_writedata[9:0];
                        reg_y0 <= csr_writedata[25:16];
                    end
                    5'd5: begin
                        reg_x1 <= csr_writedata[9:0];
                        reg_y1 <= csr_writedata[25:16];
                    end
                    5'd6: begin
                        reg_color <= csr_writedata[15:0];
                        operation <= csr_writedata[17:16];
                        if (csr_writedata[24] && !busy &&
                            csr_writedata[17:16] != 0) begin
                            cur_x <= $signed({2'b0, reg_x0});
                            cur_y <= $signed({2'b0, reg_y0});
                            end_x <= $signed({2'b0, reg_x1});
                            end_y <= $signed({2'b0, reg_y1});
                            line_dx <= abs_delta(
                                $signed({2'b0, reg_x1}),
                                $signed({2'b0, reg_x0}));
                            line_dy <= -abs_delta(
                                $signed({2'b0, reg_y1}),
                                $signed({2'b0, reg_y0}));
                            line_sx <= (reg_x0 < reg_x1) ? 13'sd1 :
                                       (reg_x0 > reg_x1) ? -13'sd1 : 13'sd0;
                            line_sy <= (reg_y0 < reg_y1) ? 13'sd1 :
                                       (reg_y0 > reg_y1) ? -13'sd1 : 13'sd0;
                            line_err <= abs_delta(
                                $signed({2'b0, reg_x1}),
                                $signed({2'b0, reg_x0})) -
                                abs_delta($signed({2'b0, reg_y1}),
                                          $signed({2'b0, reg_y0}));
                            busy <= 1'b1;
                        end
                    end
                    default: begin end
                endcase
            end

            if (draw_accepted) begin
                draw_count <= draw_count + 1'b1;
                if (operation == OP_LINE) begin
                    if (line_last) begin
                        busy <= 1'b0;
                    end else begin
                        cur_x <= next_x;
                        cur_y <= next_y;
                        line_err <= next_err;
                    end
                end else if (operation == OP_FILL_RECT) begin
                    if (cur_x >= end_x) begin
                        cur_x <= $signed({2'b0, reg_x0});
                        if (cur_y >= end_y)
                            busy <= 1'b0;
                        else
                            cur_y <= cur_y + 1'b1;
                    end else begin
                        cur_x <= cur_x + 1'b1;
                    end
                end else begin
                    busy <= 1'b0;
                end
            end
        end
    end

    assign draw_request = busy && enabled &&
                          cur_x >= 0 && cur_x < 640 &&
                          cur_y >= 0 && cur_y < 480;
    assign draw_skip = busy && enabled && !draw_request;

    channel_vga_scanout scanout (
        .clk,
        .reset_n,
        .enable(enabled),
        .fb_base,
        .frame_count,
        .underrun_count,
        .rd_address(scan_address),
        .rd_read(scan_read),
        .rd_waitrequest(scan_waitrequest),
        .rd_readdata(ddr_readdata),
        .rd_readdatavalid(ddr_readdatavalid),
        .vga_red,
        .vga_green,
        .vga_blue,
        .vga_hsync,
        .vga_vsync,
        .vga_blank_n,
        .vga_sync_n,
        .vga_clock
    );

    logic [31:0] pixel_byte_address;
    logic [2:0] pixel_lane;
    always_comb begin
        pixel_byte_address = fb_base +
            ((((cur_y << 9) + (cur_y << 7)) + cur_x) << 1);
        pixel_lane = pixel_byte_address[3:1];

        ddr_address = 0;
        ddr_read = 1'b0;
        ddr_write = 1'b0;
        ddr_writedata = {8{reg_color}};
        ddr_byteenable = 16'd0;
        ddr_burstcount = 8'd1;
        scan_waitrequest = 1'b1;
        draw_accepted = draw_skip;

        if (scan_read) begin
            ddr_address = scan_address;
            ddr_read = 1'b1;
            scan_waitrequest = ddr_waitrequest;
        end else if (draw_request) begin
            ddr_address = {pixel_byte_address[31:4], 4'b0};
            ddr_write = 1'b1;
            ddr_byteenable = 16'h0003 << (pixel_lane * 2);
            draw_accepted = !ddr_waitrequest;
        end
    end
endmodule
