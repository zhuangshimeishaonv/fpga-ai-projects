`timescale 1ns/1ps

/*
 * DDR-framebuffer VGA scanout.
 *
 * The 100 MHz fabric clock is divided by four into the 25 MHz pixel clock
 * exactly as in the proven on-chip design (same pixel_phase register, same
 * sync/blank scheduling, so vga_output.sdc applies unchanged).  Pixel data
 * now comes from a 640x480 RGB565 framebuffer in HPS DDR: beats are
 * prefetched through the shared F2SDRAM port into a 128-beat FIFO.
 *
 * Frame sequencing: at every vertical-blank start the module drains
 * outstanding reads, resets the FIFO, latches fb_base and refetches the
 * whole frame.  A FIFO underrun repeats the previous beat (visual artifact
 * only) and increments underrun_count; the next vblank resynchronizes.
 *
 * Geometry parameters exist only so the testbench can simulate a tiny
 * frame; production instantiation uses the defaults below.
 */
module channel_vga_scanout #(
    parameter integer H_VISIBLE    = 640,
    parameter integer H_SYNC_START = 656,
    parameter integer H_SYNC_END   = 752,
    parameter integer H_TOTAL      = 800,
    parameter integer V_VISIBLE    = 480,
    parameter integer V_SYNC_START = 490,
    parameter integer V_SYNC_END   = 492,
    parameter integer V_TOTAL      = 525
) (
    input  logic         clk,
    input  logic         reset_n,

    /* DDR fetch master gate.  Deasserted out of reset: the PL must not
     * issue F2SDRAM traffic before software has initialized the SDRAM
     * controller (doing so wedges DDR calibration and then the CPU).
     * Software sets this only after DDR init completes. */
    input  logic         enable,
    input  logic [31:0]  fb_base,
    output logic [31:0]  frame_count,
    output logic [15:0]  underrun_count,

    output logic [31:0]  rd_address,
    output logic         rd_read,
    input  logic         rd_waitrequest,
    input  logic [127:0] rd_readdata,
    input  logic         rd_readdatavalid,

    output logic [7:0]   vga_red,
    output logic [7:0]   vga_green,
    output logic [7:0]   vga_blue,
    output logic         vga_hsync,
    output logic         vga_vsync,
    output logic         vga_blank_n,
    output logic         vga_sync_n,
    output logic         vga_clock
);
    localparam integer FRAME_BEATS = (H_VISIBLE * V_VISIBLE * 2) / 16;
    localparam integer FIFO_DEPTH  = 128;
    localparam integer MAX_INFLIGHT = 8;

    logic [1:0] pixel_phase;
    logic [9:0] horizontal;
    logic [9:0] vertical;
    logic visible;

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            pixel_phase <= 0;
            horizontal <= 0;
            vertical <= 0;
        end else begin
            pixel_phase <= pixel_phase + 1'b1;
            /* Advance immediately after the DAC rising edge.  The FIFO beat
             * is already registered, and the output registers load on phase
             * 3, leaving 20 ns before the next rising edge. */
            if (pixel_phase == 2'b01) begin
                if (horizontal == H_TOTAL - 1) begin
                    horizontal <= 0;
                    vertical <= (vertical == V_TOTAL - 1) ? 10'd0
                                                          : vertical + 1'b1;
                end else begin
                    horizontal <= horizontal + 1'b1;
                end
            end
        end
    end

    always @* begin
        visible = (horizontal < H_VISIBLE) && (vertical < V_VISIBLE);
        vga_clock = pixel_phase[1];
    end

    /* Counters advance on phase 1, so this compare is stable for a full
     * pixel period; qualifying with one phase makes it a one-cycle pulse. */
    logic vblank_pulse;
    always @* begin
        vblank_pulse = (vertical == V_VISIBLE) && (horizontal == 0) &&
                       (pixel_phase == 2'b10);
    end

    /* Beat FIFO: single unconditional write site and single read site so
     * Quartus infers one simple dual-port RAM.  no_rw_check is required:
     * without it Quartus silently falls back to 16k registers because
     * M10K mixed-port read-during-write cannot return old data.  The
     * design never consumes a slot on the cycle it is written (pops are
     * delayed one cycle behind fifo_count), so the relaxation is safe. */
    (* ramstyle = "M10K, no_rw_check" *)
    logic [127:0] fifo_mem [0:FIFO_DEPTH-1];
    logic [6:0] fifo_wr_ptr;
    logic [6:0] fifo_rd_ptr;
    logic [7:0] fifo_count;
    logic [127:0] fifo_q;

    always_ff @(posedge clk) begin
        if (rd_readdatavalid)
            fifo_mem[fifo_wr_ptr] <= rd_readdata;
        fifo_q <= fifo_mem[fifo_rd_ptr];
    end

    typedef enum logic [1:0] { F_WAIT_VBLANK, F_DRAIN, F_RUN } fetch_state_t;
    fetch_state_t fetch_state;

    logic [31:0] fetch_addr;
    logic [16:0] fetch_remaining;
    logic [16:0] beats_popped;
    logic [3:0]  in_flight;
    logic        streaming;
    logic        primed;
    logic        prime_pending;
    logic [127:0] current_beat;
    logic [2:0]  pix_idx;

    logic fifo_push;
    logic fifo_pop;
    logic consume_advance;
    logic can_issue;

    always @* begin
        fifo_push = rd_readdatavalid;
        consume_advance = streaming && primed && visible &&
                          (pixel_phase == 2'b11);
        /* The pop at a pixel-index wrap prefetches the NEXT beat, so the
         * frame's final wrap must not pop (beat FRAME_BEATS does not
         * exist) nor count as an underrun. */
        fifo_pop = 1'b0;
        if (fetch_state == F_RUN && !primed && prime_pending)
            fifo_pop = (fifo_count != 0);
        else if (consume_advance && pix_idx == 3'd7 &&
                 beats_popped < FRAME_BEATS[16:0])
            fifo_pop = (fifo_count != 0);
        can_issue = (fetch_state == F_RUN) && (fetch_remaining != 0) &&
                    (in_flight < MAX_INFLIGHT) &&
                    ({1'b0, fifo_count} + {5'b0, in_flight} < FIFO_DEPTH - 2);
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            fetch_state <= F_WAIT_VBLANK;
            fetch_addr <= 32'h2000_0000;
            fetch_remaining <= 0;
            beats_popped <= 0;
            in_flight <= 0;
            streaming <= 1'b0;
            primed <= 1'b0;
            prime_pending <= 1'b0;
            fifo_wr_ptr <= 0;
            fifo_rd_ptr <= 0;
            fifo_count <= 0;
            current_beat <= 128'b0;
            pix_idx <= 0;
            frame_count <= 0;
            underrun_count <= 0;
            rd_address <= 32'h2000_0000;
            rd_read <= 1'b0;
        end else begin
            /* Read issue: hold rd_read until acceptance, then re-evaluate
             * on the following cycle (fetch rate is not the bottleneck). */
            if (rd_read) begin
                if (!rd_waitrequest) begin
                    rd_read <= 1'b0;
                    fetch_addr <= fetch_addr + 16;
                    if (fetch_remaining != 0)
                        fetch_remaining <= fetch_remaining - 1'b1;
                    in_flight <= in_flight + 1'b1;
                end
            end else if (can_issue) begin
                rd_read <= 1'b1;
                rd_address <= fetch_addr;
            end

            if (fifo_push) begin
                fifo_wr_ptr <= (fifo_wr_ptr == FIFO_DEPTH - 1) ? 7'd0
                                                               : fifo_wr_ptr + 1'b1;
                in_flight <= in_flight - 1'b1 +
                             ((rd_read && !rd_waitrequest) ? 1'b1 : 1'b0);
            end

            if (fifo_pop) begin
                fifo_rd_ptr <= (fifo_rd_ptr == FIFO_DEPTH - 1) ? 7'd0
                                                               : fifo_rd_ptr + 1'b1;
                current_beat <= fifo_q;
            end
            case ({fifo_push, fifo_pop})
                2'b10: fifo_count <= fifo_count + 1'b1;
                2'b01: fifo_count <= fifo_count - 1'b1;
                default: begin end
            endcase

            /* prime_pending delays the first pop one cycle after data lands
             * so fifo_q has caught up with fifo_rd_ptr. */
            prime_pending <= (fifo_count != 0);
            if (fetch_state == F_RUN && !primed && fifo_pop) begin
                primed <= 1'b1;
                pix_idx <= 0;
            end

            if (fifo_pop)
                beats_popped <= beats_popped + 1'b1;

            if (consume_advance) begin
                if (pix_idx == 3'd7) begin
                    pix_idx <= 0;
                    if (fifo_count == 0 &&
                        beats_popped < FRAME_BEATS[16:0])
                        underrun_count <= underrun_count + 1'b1;
                end else begin
                    pix_idx <= pix_idx + 1'b1;
                end
            end

            case (fetch_state)
                F_WAIT_VBLANK: begin
                    if (vblank_pulse && enable)
                        fetch_state <= F_DRAIN;
                end
                F_DRAIN: begin
                    if (in_flight == 0 && !rd_read) begin
                        fifo_wr_ptr <= 0;
                        fifo_rd_ptr <= 0;
                        fifo_count <= 0;
                        primed <= 1'b0;
                        prime_pending <= 1'b0;
                        pix_idx <= 0;
                        fetch_addr <= fb_base;
                        fetch_remaining <= FRAME_BEATS[16:0];
                        beats_popped <= 0;
                        frame_count <= frame_count + 1'b1;
                        streaming <= 1'b1;
                        fetch_state <= F_RUN;
                    end
                end
                F_RUN: begin
                    if (vblank_pulse)
                        fetch_state <= enable ? F_DRAIN : F_WAIT_VBLANK;
                end
                default: fetch_state <= F_WAIT_VBLANK;
            endcase
        end
    end

    logic [15:0] pixel_color;
    always @* pixel_color = current_beat[pix_idx * 16 +: 16];

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            vga_red <= 0;
            vga_green <= 0;
            vga_blue <= 0;
            vga_hsync <= 1'b1;
            vga_vsync <= 1'b1;
            vga_blank_n <= 1'b0;
            vga_sync_n <= 1'b0;
        end else if (pixel_phase == 2'b11) begin
            vga_hsync <= !((horizontal >= H_SYNC_START) &&
                           (horizontal < H_SYNC_END));
            vga_vsync <= !((vertical >= V_SYNC_START) &&
                           (vertical < V_SYNC_END));
            vga_blank_n <= visible;
            vga_sync_n <= 1'b0;
            if (visible && streaming && primed) begin
                vga_red <= {pixel_color[15:11], pixel_color[15:13]};
                vga_green <= {pixel_color[10:5], pixel_color[10:9]};
                vga_blue <= {pixel_color[4:0], pixel_color[4:2]};
            end else begin
                vga_red <= 0;
                vga_green <= 0;
                vga_blue <= 0;
            end
        end
    end
endmodule
