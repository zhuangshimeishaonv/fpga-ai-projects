#ifndef DOOM_GPU_V2_H
#define DOOM_GPU_V2_H

#include <stdint.h>

/*
 * Minimal command writer for a Doom-style column/span renderer.
 *
 * The caller owns ring synchronization and publishes the returned cursor to
 * RING_TAIL only after a complete batch has been written.
 */
#define DOOM_GPU_OP_CLEAR   0x03u
#define DOOM_GPU_OP_RECT    0x21u
#define DOOM_GPU_OP_COLUMN  0x22u
#define DOOM_GPU_OP_SPAN    0x23u
#define DOOM_GPU_OP_FLUSH   0x30u

static inline uint32_t doom_gpu_pack_xy(int32_t x, int32_t y)
{
    return ((uint32_t)(y & 0xffff) << 16) | (uint32_t)(x & 0xffff);
}

static inline uint32_t doom_gpu_write_primitive(
    volatile uint32_t *ring, uint32_t ring_mask, uint32_t cursor,
    uint32_t opcode, int32_t x0, int32_t y0, int32_t x1, int32_t y1,
    uint16_t depth, uint16_t rgb565)
{
    volatile uint32_t *command =
        &ring[(cursor & ring_mask) >> 2];
    command[0] = 0x00010000u | opcode;
    command[1] = doom_gpu_pack_xy(x0, y0);
    command[2] = doom_gpu_pack_xy(x1, y1);
    command[3] = ((uint32_t)depth << 16) | rgb565;
    return (cursor + 16u) & ring_mask;
}

static inline uint32_t doom_gpu_draw_column(
    volatile uint32_t *ring, uint32_t ring_mask, uint32_t cursor,
    int32_t x, int32_t y0, int32_t y1, uint16_t depth, uint16_t rgb565)
{
    return doom_gpu_write_primitive(
        ring, ring_mask, cursor, DOOM_GPU_OP_COLUMN,
        x, y0, x, y1, depth, rgb565);
}

static inline uint32_t doom_gpu_draw_span(
    volatile uint32_t *ring, uint32_t ring_mask, uint32_t cursor,
    int32_t y, int32_t x0, int32_t x1, uint16_t depth, uint16_t rgb565)
{
    return doom_gpu_write_primitive(
        ring, ring_mask, cursor, DOOM_GPU_OP_SPAN,
        x0, y, x1, y, depth, rgb565);
}

static inline uint32_t doom_gpu_fill_rect(
    volatile uint32_t *ring, uint32_t ring_mask, uint32_t cursor,
    int32_t x0, int32_t y0, int32_t x1, int32_t y1,
    uint16_t depth, uint16_t rgb565)
{
    return doom_gpu_write_primitive(
        ring, ring_mask, cursor, DOOM_GPU_OP_RECT,
        x0, y0, x1, y1, depth, rgb565);
}

#endif
