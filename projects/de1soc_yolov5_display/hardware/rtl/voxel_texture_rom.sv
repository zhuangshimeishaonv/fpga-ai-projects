`timescale 1ns/1ps

/*
 * One read lane of the VGX3 16-material x 16x16 RGB565 texture atlas.
 *
 * Four instances provide four independent texels per shader group.  The
 * synchronous read maps to Cyclone V block RAM and intentionally replaces
 * the old high-fanout combinational procedural sampler.
 */
module voxel_texture_rom (
    input  logic        clk,
    input  logic [11:0] address,
    output logic [15:0] color
);
    logic [15:0] memory [0:4095];

    initial
        $readmemh("../rtl/voxel_texture_atlas.hex", memory);

    always_ff @(posedge clk)
        color <= memory[address];
endmodule
