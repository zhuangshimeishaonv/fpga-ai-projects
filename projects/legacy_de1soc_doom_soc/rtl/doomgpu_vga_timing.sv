module doomgpu_vga_timing #(
    parameter int unsigned H_ACTIVE = 640,
    parameter int unsigned H_FRONT  = 16,
    parameter int unsigned H_SYNC   = 96,
    parameter int unsigned H_BACK   = 48,
    parameter int unsigned V_ACTIVE = 480,
    parameter int unsigned V_FRONT  = 10,
    parameter int unsigned V_SYNC   = 2,
    parameter int unsigned V_BACK   = 33
) (
    input  logic       pixel_clk,
    input  logic       reset_n,

    output logic [9:0] x,
    output logic [9:0] y,
    output logic       active,
    output logic       hsync,
    output logic       vsync,
    output logic       line_start,
    output logic       frame_start,
    output logic       vblank,
    output logic       vblank_start
);
    timeunit 1ns;
    timeprecision 1ps;

    localparam int unsigned H_TOTAL = H_ACTIVE + H_FRONT + H_SYNC + H_BACK;
    localparam int unsigned V_TOTAL = V_ACTIVE + V_FRONT + V_SYNC + V_BACK;
    localparam int unsigned H_SYNC_START = H_ACTIVE + H_FRONT;
    localparam int unsigned H_SYNC_END = H_SYNC_START + H_SYNC;
    localparam int unsigned V_SYNC_START = V_ACTIVE + V_FRONT;
    localparam int unsigned V_SYNC_END = V_SYNC_START + V_SYNC;

    logic [9:0] h_count;
    logic [9:0] v_count;

    initial begin
        if ((H_TOTAL > 1024) || (V_TOTAL > 1024))
            $error("doomgpu_vga_timing totals must fit the 10-bit counters");
        if ((H_ACTIVE == 0) || (V_ACTIVE == 0) ||
            (H_SYNC == 0) || (V_SYNC == 0))
            $error("doomgpu_vga_timing active and sync intervals must be nonzero");
    end

    always_ff @(posedge pixel_clk or negedge reset_n) begin
        if (!reset_n) begin
            h_count <= 10'd0;
            v_count <= 10'd0;
        end else if (h_count == (H_TOTAL - 1)) begin
            h_count <= 10'd0;
            if (v_count == (V_TOTAL - 1))
                v_count <= 10'd0;
            else
                v_count <= v_count + 1'b1;
        end else begin
            h_count <= h_count + 1'b1;
        end
    end

    assign x = h_count;
    assign y = v_count;
    assign active = (h_count < H_ACTIVE) && (v_count < V_ACTIVE);

    // 640x480 VGA uses negative-polarity horizontal and vertical sync.
    assign hsync = !((h_count >= H_SYNC_START) && (h_count < H_SYNC_END));
    assign vsync = !((v_count >= V_SYNC_START) && (v_count < V_SYNC_END));

    assign line_start = (h_count == 0);
    assign frame_start = (h_count == 0) && (v_count == 0);
    assign vblank = (v_count >= V_ACTIVE);
    assign vblank_start = (h_count == 0) && (v_count == V_ACTIVE);
endmodule
