/*
 * Stage1: bare-metal Minecraft-Classic-style voxel game for the DE1-SoC
 * voxel GPU, rendering natively at 640x480 through the DDR framebuffer.
 *
 * The PL now exposes a tiled pipeline: the on-chip 160x96 buffer is a
 * render tile.  Each frame the CPU builds one screen-space triangle list
 * at 640x480, then per tile emits CLEAR + the intersecting TRIANGLEs
 * (tile-relative coordinates) + FLUSH into the DDR back buffer, waits for
 * completion and flips FRONT_BUFFER.  Scanout reads the front buffer.
 *
 * Visual detail on top of the flat-shaded raster: per-face directional
 * shading, distance-adaptive 2x2/4x4/8x8 procedural material texturing,
 * water, distance fog, sky gradient bands, sun, drifting clouds and HUD.
 *
 * Commands (AI_HANDOFF_MANUAL section 7 + FLUSH):
 *   CLEAR    0x03  16 B   color+depth fill of the tile
 *   TRIANGLE 0x20  32 B   constant-depth screen triangle
 *   FLUSH    0x30  16 B   copy tile -> DDR (base, stride)
 *
 * HOST_PREVIEW builds this file as a native program that simulates input
 * and exports one frame's exact command stream for
 * tools/rasterize_commands.py (which understands the tile flushes).
 */
#include <stdint.h>
#ifdef HOST_PREVIEW
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#endif

#define CSR_BASE       0xff200000u
#define RING_BASE      0x02000000u
#define RING_BYTES     0x00400000u
#define PROFILE_BASE   0x02400000u
#define SYSMGR_MAILBOX 0xffd08094u
#define REG_STATUS       3u
#define REG_CONTROL      4u
#define REG_FAULT        5u
#define REG_RING_SIZE    9u
#define REG_RING_HEAD   10u
#define REG_RING_TAIL   11u
#define REG_DOORBELL    12u
#define REG_FRONT_BUF   16u
#define REG_FRAME_COUNT 19u
#define REG_INPUT_STATE 52u   /* byte offset 0x0D0 */
#define REG_SCAN_UNDERRUN 56u

#define STATUS_FLUSH_BUSY (1u << 3)
#define PRESENT_TIMEOUT 0x08000000u

#define FB0_ADDR 0x20000000u
#define FB1_ADDR 0x20100000u
#define FB_STRIDE 1280u

/* Pushbutton-only INPUT_STATE ABI v2. */
#define IN_FORWARD    (1u << 0) /* KEY0 */
#define IN_BACKWARD   (1u << 1) /* KEY1 */
#define IN_TURN_LEFT  (1u << 2) /* KEY2 */
#define IN_TURN_RIGHT (1u << 3) /* KEY3 */
#define IN_FIRE       (1u << 4) /* KEY0 + KEY1 */
#define IN_USE        (1u << 5) /* KEY2 + KEY3 */

/* Screen and tile geometry. */
#define SCREEN_W 640
#define SCREEN_H 480
#define TILE_W   160
#define TILE_H   96

/* World dimensions in blocks. */
#define WX 32
#define WY 16
#define WZ 32

/* Q8 fixed-point player constants (256 = one block). */
#define PLAYER_HALF   77      /* 0.30 block half width           */
#define PLAYER_HEIGHT 461     /* 1.80 block AABB height          */
#define PLAYER_EYE    415     /* 1.62 block eye height over feet */
#define WALK_SPEED    52      /* blocks/tick in Q8               */
#define SNEAK_SPEED   20
#define GRAVITY       10
#define TERMINAL_FALL 240
#define JUMP_SPEED    82
#define TURN_SPEED     4      /* angle units/tick, 256 = 360 deg */
#define PITCH_MAX     58      /* about +/-82 degrees             */
#define NEAR_Z        64      /* 0.25 block near plane, Q8       */
#define FOCAL        320      /* ~74 deg vertical / 90 deg horizontal FOV */
#define VIEW_RADIUS   16      /* horizontal cull radius, blocks  */
#define FOG_START2   144      /* distance-squared: 12 blocks    */
#define CLOUD_RADIUS  26
#define REACH_Q8    1280      /* 5 block interaction reach       */
#define ACT_REPEAT     6      /* break/place autorepeat ticks    */

/* Block materials. */
#define M_AIR    0
#define M_GRASS  1
#define M_DIRT   2
#define M_STONE  3
#define M_WOOD   4
#define M_LEAF   5
#define M_PLANK  6
#define M_BRICK  7
#define M_SAND   8
#define M_LAMP   9
#define M_WATER 10
#define M_COUNT 11
#define SEA_LEVEL 4

/* Sky palette: zenith deep blue fading to a pale horizon. */
#define SKY_TOP     0x4d1fu
#define SKY_HORIZON 0xa6dfu
#define FOG_COLOR   0xa6dfu
#define CLOUD_COLOR 0xef7du
#define SUN_COLOR   0xffd8u

#define HOTBAR_LEN  9
#define MAX_TRIS   12288

typedef struct { int32_t x, y, z; } v3;

typedef struct {
    int16_t x0, y0, x1, y1, x2, y2;
    uint16_t depth;
    uint16_t color;
} tri_t;

#ifdef HOST_PREVIEW
static volatile uint32_t host_csr[64];
static volatile uint32_t host_ring[RING_BYTES / sizeof(uint32_t)];
static volatile uint32_t host_mailbox[3];
static volatile uint32_t * const csr = host_csr;
static volatile uint32_t * const ring = host_ring;
static volatile uint32_t * const mailbox = host_mailbox;
static uint32_t host_input;
#else
static volatile uint32_t * const csr = (volatile uint32_t *)CSR_BASE;
static volatile uint32_t * const ring = (volatile uint32_t *)RING_BASE;
static volatile uint32_t * const mailbox = (volatile uint32_t *)SYSMGR_MAILBOX;
static volatile uint32_t * const profile = (volatile uint32_t *)PROFILE_BASE;
#endif

static uint32_t tail;
static uint32_t frame;
static uint8_t world[WX * WY * WZ];

#ifndef HOST_PREVIEW
/*
 * Cortex-A9 stage1 memory map.
 *
 * Stage0 deliberately enters with MMU and D-cache disabled.  That is safe
 * for DDR bring-up but catastrophically slow for a game which rebuilds a
 * multi-thousand-triangle list every frame.  Stage1 uses an identity-mapped
 * short-descriptor table:
 *   0x00000000..0x3fffffff  normal WB/WA DDR
 *   0x02000000..0x023fffff  normal non-cacheable GPU command ring
 *   0x02400000..0x024fffff  shared-device live profile
 *   everything else        shared device, execute-never
 *
 * Keeping the command ring non-cacheable is mandatory: Cyclone V F2SDRAM is
 * not coherent with the Cortex-A9 L1 cache. Normal-NC permits write buffering
 * while a DSB before the doorbell guarantees FPGA visibility.
 */
static uint32_t l1_table[4096] __attribute__((aligned(16384)));

#define L1_SECTION_NORMAL_WBWA 0x00011c0eu
#define L1_SECTION_NORMAL_NC_XN 0x00011c12u
#define L1_SECTION_DEVICE_XN   0x00010c16u

static inline void dsb(void)
{
    __asm__ volatile("dsb sy" ::: "memory");
}

static inline void isb(void)
{
    __asm__ volatile("isb sy" ::: "memory");
}

static void enable_cached_identity_map(void)
{
    uint32_t i, descriptor, ttbr0, sctlr;

    for (i = 0; i < 4096u; ++i) {
        descriptor = (i << 20) | L1_SECTION_DEVICE_XN;
        if (i < 0x400u)
            descriptor = (i << 20) | L1_SECTION_NORMAL_WBWA;
        if (i >= (RING_BASE >> 20) &&
            i < (PROFILE_BASE >> 20))
            descriptor = (i << 20) | L1_SECTION_NORMAL_NC_XN;
        if (i == (PROFILE_BASE >> 20))
            descriptor = (i << 20) | L1_SECTION_DEVICE_XN;
        l1_table[i] = descriptor;
    }

    dsb();
    /* Stage1 is entered from Stage0 with D-cache disabled and no dirty data.
     * The non-secure Cyclone V execution state traps the privileged
     * invalidate-entire-D-cache CP15 operation, so invalidate only the
     * architecturally permitted I-cache/TLB/predictor state here. */
    __asm__ volatile(
        "mov r0, #0\n"
        "mcr p15, 0, r0, c7, c5, 0\n"
        "mcr p15, 0, r0, c7, c5, 6\n"
        "mcr p15, 0, r0, c8, c7, 0\n"
        ::: "r0", "memory");
    dsb();
    isb();

    ttbr0 = ((uint32_t)l1_table & 0xffffc000u) | 0x4au;
    __asm__ volatile(
        "mcr p15, 0, %0, c2, c0, 0\n"
        "mov r0, #0\n"
        "mcr p15, 0, r0, c2, c0, 2\n"
        "mov r0, #3\n"
        "mcr p15, 0, r0, c3, c0, 0\n"
        :: "r"(ttbr0) : "r0", "memory");
    dsb();
    isb();

    __asm__ volatile("mrc p15, 0, %0, c1, c0, 0" : "=r"(sctlr));
    sctlr |= (1u << 12) | (1u << 2) | 1u; /* I-cache, D-cache, MMU */
    __asm__ volatile("mcr p15, 0, %0, c1, c0, 0"
                     :: "r"(sctlr) : "memory");
    isb();
}

/* Cortex-A9 global timer in the private-peripheral region. It runs at
 * one-half the MPU clock and is accessible as ordinary device MMIO in the
 * non-secure bare-metal state, unlike several PMU maintenance operations. */
#define GLOBAL_TIMER_BASE 0xfffec200u

static void frame_timer_start(void)
{
    volatile uint32_t * const timer =
        (volatile uint32_t *)GLOBAL_TIMER_BASE;

    timer[2] = 0;
    timer[0] = 0;
    timer[1] = 0;
    timer[2] = 1;
}

static inline uint32_t frame_timer_cycles(void)
{
    volatile uint32_t * const timer =
        (volatile uint32_t *)GLOBAL_TIMER_BASE;

    return timer[0];
}
#endif

/* Screen-space triangle list built once per frame, replayed per tile. */
static tri_t tris[MAX_TRIS];
static int32_t tri_count;

#define RECIP_Z_LIMIT 8192
static uint32_t reciprocal_q24[RECIP_Z_LIMIT];

/* Player state: feet-center position and velocity in Q8 blocks. */
static int32_t px, py, pz, vx, vy, vz;
static int32_t yaw;        /* 0..255 wraps, 0 looks toward +Z */
static int32_t pitch;      /* +up, clamped to +/-PITCH_MAX    */
static int32_t grounded;
static int32_t bob_phase;  /* first-person walking view bob   */

/* Frame camera state. */
static int32_t eye_x, eye_y, eye_z;
static int32_t sin_yaw, cos_yaw, sin_pitch, cos_pitch;

/* Interaction state. */
static uint32_t prev_input;
static int32_t break_held, place_held;
static int32_t sel_valid, sel_x, sel_y, sel_z, sel_face;
static int32_t hotbar_sel;
static const uint8_t hotbar_item[HOTBAR_LEN] = {
    M_GRASS, M_DIRT, M_STONE, M_WOOD, M_LEAF,
    M_PLANK, M_BRICK, M_SAND, M_LAMP
};

/* Face order: 0:+Y 1:-Y 2:+X 3:-X 4:+Z 5:-Z. */
static uint16_t face_color[M_COUNT][6];

/* sin(i * 2*pi/256) in Q14. */
static const int16_t sin_lut[256] = {
         0,    402,    804,   1205,   1606,   2006,   2404,   2801,
      3196,   3590,   3981,   4370,   4756,   5139,   5520,   5897,
      6270,   6639,   7005,   7366,   7723,   8076,   8423,   8765,
      9102,   9434,   9760,  10080,  10394,  10702,  11003,  11297,
     11585,  11866,  12140,  12406,  12665,  12916,  13160,  13395,
     13623,  13842,  14053,  14256,  14449,  14635,  14811,  14978,
     15137,  15286,  15426,  15557,  15679,  15791,  15893,  15986,
     16069,  16143,  16207,  16261,  16305,  16340,  16364,  16379,
     16383,  16379,  16364,  16340,  16305,  16261,  16207,  16143,
     16069,  15986,  15893,  15791,  15679,  15557,  15426,  15286,
     15137,  14978,  14811,  14635,  14449,  14256,  14053,  13842,
     13623,  13395,  13160,  12916,  12665,  12406,  12140,  11866,
     11585,  11297,  11003,  10702,  10394,  10080,   9760,   9434,
      9102,   8765,   8423,   8076,   7723,   7366,   7005,   6639,
      6270,   5897,   5520,   5139,   4756,   4370,   3981,   3590,
      3196,   2801,   2404,   2006,   1606,   1205,    804,    402,
         0,   -402,   -804,  -1205,  -1606,  -2006,  -2404,  -2801,
     -3196,  -3590,  -3981,  -4370,  -4756,  -5139,  -5520,  -5897,
     -6270,  -6639,  -7005,  -7366,  -7723,  -8076,  -8423,  -8765,
     -9102,  -9434,  -9760, -10080, -10394, -10702, -11003, -11297,
    -11585, -11866, -12140, -12406, -12665, -12916, -13160, -13395,
    -13623, -13842, -14053, -14256, -14449, -14635, -14811, -14978,
    -15137, -15286, -15426, -15557, -15679, -15791, -15893, -15986,
    -16069, -16143, -16207, -16261, -16305, -16340, -16364, -16379,
    -16384, -16379, -16364, -16340, -16305, -16261, -16207, -16143,
    -16069, -15986, -15893, -15791, -15679, -15557, -15426, -15286,
    -15137, -14978, -14811, -14635, -14449, -14256, -14053, -13842,
    -13623, -13395, -13160, -12916, -12665, -12406, -12140, -11866,
    -11585, -11297, -11003, -10702, -10394, -10080,  -9760,  -9434,
     -9102,  -8765,  -8423,  -8076,  -7723,  -7366,  -7005,  -6639,
     -6270,  -5897,  -5520,  -5139,  -4756,  -4370,  -3981,  -3590,
     -3196,  -2801,  -2404,  -2006,  -1606,  -1205,   -804,   -402
};

static int32_t sin_q14(int32_t angle) { return sin_lut[angle & 255]; }
static int32_t cos_q14(int32_t angle) { return sin_lut[(angle + 64) & 255]; }

/*
 * Cortex-A9 has no integer divide instruction, but libgcc's EABI helpers
 * use operand normalization/CLZ and are substantially faster than the old
 * fixed 32-iteration restoring divider.  Stage1 explicitly links -lgcc.
 * Callers never pass d == 0.
 */
static uint32_t udiv32(uint32_t n, uint32_t d)
{
    if (d == 32u) return n >> 5;
    if (d == 16u) return n >> 4;
    if (d == 8u) return n >> 3;
    if (d == 4u) return n >> 2;
    if (d == 2u) return n >> 1;
    return n / d;
}

static int32_t sdiv32(int32_t n, int32_t d)
{
    return n / d;
}

static void init_projection_reciprocals(void)
{
    int32_t z;

    reciprocal_q24[0] = 0;
    for (z = 1; z < RECIP_Z_LIMIT; ++z)
        reciprocal_q24[z] = udiv32(1u << 24, (uint32_t)z);
}

/* Signed n/z, truncated toward zero. World/cloud culling keeps almost every
 * projected vertex inside the exact Q24 reciprocal table. */
static int32_t project_divide(int32_t n, int32_t z)
{
    if (z > 0 && z < RECIP_Z_LIMIT) {
        uint32_t magnitude = n < 0 ? (uint32_t)-n : (uint32_t)n;
        uint32_t q = (uint32_t)
            (((uint64_t)magnitude * reciprocal_q24[z]) >> 24);

        return n < 0 ? -(int32_t)q : (int32_t)q;
    }
    return sdiv32(n, z);
}

/* ------------------------------------------------------------------ */
/* Command ring                                                       */
/* ------------------------------------------------------------------ */

static void write_word(uint32_t byte_offset, uint32_t value)
{
    ring[(byte_offset & (RING_BYTES - 1u)) >> 2] = value;
}

static uint32_t pack_xy(int32_t x, int32_t y)
{
    return ((uint32_t)(y & 0xffff) << 16) | (uint32_t)(x & 0xffff);
}

static void emit_clear(uint16_t color)
{
    write_word(tail + 0, 0x00010003u);
    write_word(tail + 4, 0xffff0000u | color);
    write_word(tail + 8, 0);
    write_word(tail + 12, 0);
    tail = (tail + 16u) & (RING_BYTES - 1u);
}

static void emit_flush(uint32_t dest, uint32_t stride)
{
    write_word(tail + 0, 0x00010030u);
    write_word(tail + 4, dest);
    write_word(tail + 8, stride);
    write_word(tail + 12, 0);
    tail = (tail + 16u) & (RING_BYTES - 1u);
}

static void emit_ring_tri(int32_t x0, int32_t y0, int32_t x1, int32_t y1,
                          int32_t x2, int32_t y2, uint32_t depth,
                          uint16_t color)
{
    write_word(tail + 0, 0x00020020u);
    write_word(tail + 4, pack_xy(x0, y0));
    write_word(tail + 8, pack_xy(x1, y1));
    write_word(tail + 12, pack_xy(x2, y2));
    write_word(tail + 16, depth << 16);
    write_word(tail + 20, 0);
    write_word(tail + 24, 0);
    write_word(tail + 28, color);
    tail = (tail + 32u) & (RING_BYTES - 1u);
}

/* ------------------------------------------------------------------ */
/* Screen-space triangle list                                         */
/* ------------------------------------------------------------------ */

static void list_tri(int32_t x0, int32_t y0, int32_t x1, int32_t y1,
                     int32_t x2, int32_t y2, uint32_t depth, uint16_t color)
{
    tri_t *t;
    int32_t area = (x1 - x0) * (y2 - y0) - (y1 - y0) * (x2 - x0);

    if (area == 0 || tri_count >= MAX_TRIS)
        return;
    t = &tris[tri_count++];
    t->x0 = (int16_t)x0; t->y0 = (int16_t)y0;
    t->x1 = (int16_t)x1; t->y1 = (int16_t)y1;
    t->x2 = (int16_t)x2; t->y2 = (int16_t)y2;
    t->depth = (uint16_t)depth;
    t->color = color;
}

static void list_rect(int32_t x0, int32_t y0, int32_t x1, int32_t y1,
                      uint32_t depth, uint16_t color)
{
    if (x1 < x0 || y1 < y0)
        return;
    list_tri(x0, y0, x1, y0, x1, y1, depth, color);
    list_tri(x0, y0, x1, y1, x0, y1, depth, color);
}

/* ------------------------------------------------------------------ */
/* World                                                              */
/* ------------------------------------------------------------------ */

static int32_t widx(int32_t x, int32_t y, int32_t z)
{
    return (y * WZ + z) * WX + x;
}

static uint32_t hash2(int32_t x, int32_t z)
{
    uint32_t h = (uint32_t)x * 0x9e3779b1u ^ (uint32_t)z * 0x85ebca6bu;
    h ^= h >> 13;
    h *= 0xc2b2ae35u;
    h ^= h >> 16;
    return h;
}

static int32_t corner_height(int32_t cx, int32_t cz)
{
    return 3 + (int32_t)(hash2(cx, cz) % 6u);
}

static int32_t ground_height(int32_t x, int32_t z)
{
    int32_t cx = x >> 3, cz = z >> 3;
    int32_t fx = x & 7, fz = z & 7;
    int32_t h00 = corner_height(cx, cz);
    int32_t h10 = corner_height(cx + 1, cz);
    int32_t h01 = corner_height(cx, cz + 1);
    int32_t h11 = corner_height(cx + 1, cz + 1);

    return (h00 * (8 - fx) * (8 - fz) + h10 * fx * (8 - fz) +
            h01 * (8 - fx) * fz + h11 * fx * fz + 32) >> 6;
}

static int32_t in_world(int32_t x, int32_t y, int32_t z)
{
    return x >= 0 && x < WX && y >= 0 && y < WY && z >= 0 && z < WZ;
}

static uint8_t block_at(int32_t x, int32_t y, int32_t z)
{
    if (!in_world(x, y, z))
        return M_AIR;
    return world[widx(x, y, z)];
}

/* Solid for collision: world edges and the floor are invisible walls. */
static int32_t solid_at(int32_t x, int32_t y, int32_t z)
{
    uint8_t material;

    if (y >= WY)
        return 0;
    if (x < 0 || x >= WX || z < 0 || z >= WZ || y < 0)
        return 1;
    material = world[widx(x, y, z)];
    return material != M_AIR && material != M_WATER;
}

static void set_leaves(int32_t x, int32_t y, int32_t z)
{
    if (in_world(x, y, z) && world[widx(x, y, z)] == M_AIR)
        world[widx(x, y, z)] = M_LEAF;
}

/*
 * Build a strong, Minecraft-like visual landmark beside the spawn path.
 * The small house has a stone foundation, log corners, plank walls,
 * lit windows, a two-step brick roof and a real two-block doorway.
 */
static void build_spawn_house(void)
{
    int32_t x, y, z;

    /* Flatten and clear the 8x9 building lot. */
    for (z = 10; z <= 18; ++z)
        for (x = 20; x <= 27; ++x) {
            for (y = 0; y <= 6; ++y)
                world[widx(x, y, z)] = (y == 6) ? M_PLANK : M_STONE;
            for (y = 7; y < WY; ++y)
                world[widx(x, y, z)] = M_AIR;
        }

    /* Walls and log corner posts. */
    for (y = 7; y <= 10; ++y)
        for (z = 10; z <= 18; ++z)
            for (x = 20; x <= 27; ++x) {
                int32_t edge = x == 20 || x == 27 || z == 10 || z == 18;
                int32_t corner = (x == 20 || x == 27) &&
                                 (z == 10 || z == 18);

                if (edge)
                    world[widx(x, y, z)] = corner ? M_WOOD : M_PLANK;
            }

    /* Front faces -X toward the spawn path: double door and windows. */
    world[widx(20, 7, 14)] = M_AIR;
    world[widx(20, 8, 14)] = M_AIR;
    world[widx(20, 7, 15)] = M_AIR;
    world[widx(20, 8, 15)] = M_AIR;
    world[widx(20, 8, 11)] = M_LAMP;
    world[widx(20, 8, 17)] = M_LAMP;
    world[widx(23, 8, 10)] = M_LAMP;
    world[widx(26, 8, 10)] = M_LAMP;
    world[widx(27, 8, 13)] = M_LAMP;
    world[widx(27, 8, 16)] = M_LAMP;

    /* Overhanging stepped roof. */
    for (z = 9; z <= 19; ++z)
        for (x = 19; x <= 28; ++x)
            world[widx(x, 11, z)] = M_BRICK;
    for (z = 10; z <= 18; ++z)
        for (x = 20; x <= 27; ++x)
            world[widx(x, 12, z)] = M_BRICK;
    for (z = 11; z <= 17; ++z)
        for (x = 21; x <= 26; ++x)
            world[widx(x, 13, z)] = M_BRICK;

    /*
     * Two-block-wide level path from spawn to the house. Keep the walking
     * surface at y=4 until the doorstep so holding W produces useful travel
     * rather than immediately colliding with procedural one-block terraces.
     */
    for (x = 4; x <= 19; ++x)
        for (z = 14; z <= 15; ++z) {
            int32_t h = x <= 18 ? 4 : 5;
            int32_t fill_y;

            for (fill_y = 0; fill_y < h; ++fill_y)
                if (world[widx(x, fill_y, z)] == M_AIR ||
                    world[widx(x, fill_y, z)] == M_WATER)
                    world[widx(x, fill_y, z)] = M_DIRT;
            world[widx(x, h, z)] = M_SAND;
            for (fill_y = h + 1; fill_y < WY; ++fill_y)
                world[widx(x, fill_y, z)] = M_AIR;
        }

    /* The foundation top at x=20 is the second visible entrance step. */
}

static void init_world(void)
{
    int32_t x, y, z, i;

    for (z = 0; z < WZ; ++z)
        for (x = 0; x < WX; ++x) {
            int32_t h = ground_height(x, z);
            if (h > WY - 5)
                h = WY - 5;
            for (y = 0; y <= h; ++y) {
                uint8_t m = M_STONE;
                if (y == h)
                    m = h <= 3 ? M_SAND : M_GRASS;
                else if (y >= h - 2)
                    m = M_DIRT;
                world[widx(x, y, z)] = m;
            }
            /* Shallow lakes make low terrain read as a coherent world
             * rather than isolated green columns. Water is opaque in the
             * current fixed-function GPU, but remains non-solid to player
             * collision and is not selected by the ray cast. */
            for (y = h + 1; y <= SEA_LEVEL && y < WY; ++y)
                world[widx(x, y, z)] = M_WATER;
        }

    build_spawn_house();

    /* Deterministic trees on reasonably flat grass. */
    for (i = 0; i < 10; ++i) {
        int32_t tx = 2 + (int32_t)(hash2(i, 101) % (WX - 4));
        int32_t tz = 2 + (int32_t)(hash2(i, 211) % (WZ - 4));
        int32_t h = ground_height(tx, tz);
        int32_t ty, lx, lz;

        if (h > WY - 5)
            h = WY - 5;
        /* Keep the spawn meadow, path and house facade unobstructed. */
        if (tx >= 7 && tx <= 29 && tz >= 8 && tz <= 20)
            continue;
        if (block_at(tx, h, tz) != M_GRASS || h + 5 >= WY)
            continue;
        for (ty = h + 1; ty <= h + 3; ++ty)
            world[widx(tx, ty, tz)] = M_WOOD;
        for (lx = tx - 1; lx <= tx + 1; ++lx)
            for (lz = tz - 1; lz <= tz + 1; ++lz) {
                set_leaves(lx, h + 3, lz);
                set_leaves(lx, h + 4, lz);
            }
        set_leaves(tx, h + 5, tz);
    }
}

/* ------------------------------------------------------------------ */
/* Materials                                                          */
/* ------------------------------------------------------------------ */

static uint16_t shade565(uint16_t color, uint32_t num, uint32_t den)
{
    uint32_t r = udiv32(((color >> 11) & 31u) * num, den);
    uint32_t g = udiv32(((color >> 5) & 63u) * num, den);
    uint32_t b = udiv32((color & 31u) * num, den);

    if (r > 31u) r = 31u;
    if (g > 63u) g = 63u;
    if (b > 31u) b = 31u;
    return (uint16_t)((r << 11) | (g << 5) | b);
}

/* num/den blend of a toward b. */
static uint16_t blend565(uint16_t a, uint16_t b, uint32_t num, uint32_t den)
{
    uint32_t ra = (a >> 11) & 31u, ga = (a >> 5) & 63u, ba = a & 31u;
    uint32_t rb = (b >> 11) & 31u, gb = (b >> 5) & 63u, bb = b & 31u;
    uint32_t r = udiv32(ra * (den - num) + rb * num, den);
    uint32_t g = udiv32(ga * (den - num) + gb * num, den);
    uint32_t bl = udiv32(ba * (den - num) + bb * num, den);

    return (uint16_t)((r << 11) | (g << 5) | bl);
}

static void init_materials(void)
{
    static const uint16_t base[M_COUNT] = {
        0x0000, /* air              */
        0x3ce8, /* grass green      */
        0x8b0a, /* dirt brown       */
        0x8410, /* stone gray       */
        0x6b06, /* wood log         */
        0x2c66, /* leaves           */
        0xa48c, /* plank            */
        0x9a48, /* brick            */
        0xe6d8, /* sand             */
        0xff8a, /* lamp yellow      */
        0x2d7f  /* water blue       */
    };
    int32_t m;

    for (m = 1; m < M_COUNT; ++m) {
        uint16_t c = base[m];
        face_color[m][0] = c;                    /* +Y top   */
        face_color[m][1] = shade565(c, 5, 9);    /* -Y down  */
        face_color[m][2] = shade565(c, 3, 4);    /* +X       */
        face_color[m][3] = shade565(c, 5, 8);    /* -X       */
        face_color[m][4] = shade565(c, 7, 8);    /* +Z       */
        face_color[m][5] = shade565(c, 4, 7);    /* -Z       */
    }
    /* Grass reads as green on top, dirt-green mix on the sides and
     * dirt underneath, matching the Minecraft Classic silhouette. */
    face_color[M_GRASS][1] = shade565(0x8b0a, 5, 9);
    face_color[M_GRASS][2] = shade565(0x6c67, 3, 4);
    face_color[M_GRASS][3] = shade565(0x6c67, 5, 8);
    face_color[M_GRASS][4] = shade565(0x6c67, 7, 8);
    face_color[M_GRASS][5] = shade565(0x6c67, 4, 7);
    face_color[M_WATER][0] = 0x35bfu;
    face_color[M_WATER][1] = 0x1b19u;
    face_color[M_WATER][2] = 0x247du;
    face_color[M_WATER][3] = 0x1b9bu;
    face_color[M_WATER][4] = 0x2cfeu;
    face_color[M_WATER][5] = 0x1bfbu;
}

/* ------------------------------------------------------------------ */
/* Camera and face rendering                                          */
/* ------------------------------------------------------------------ */

static void update_camera(void)
{
    int32_t bob = sin_q14(bob_phase);

    if (bob < 0)
        bob = -bob;
    eye_x = px;
    eye_y = py + PLAYER_EYE + (bob >> 10);
    eye_z = pz;
    sin_yaw = sin_q14(yaw);
    cos_yaw = cos_q14(yaw);
    sin_pitch = sin_q14(pitch);
    cos_pitch = cos_q14(pitch);
}

/* World Q8 -> camera Q8 (x right, y up, z forward). */
static void to_camera(int32_t wx, int32_t wy, int32_t wz,
                      int32_t *cx, int32_t *cy, int32_t *cz)
{
    int32_t dx = wx - eye_x;
    int32_t dy = wy - eye_y;
    int32_t dz = wz - eye_z;
    int32_t rx = (dx * cos_yaw - dz * sin_yaw) >> 14;
    int32_t rz = (dx * sin_yaw + dz * cos_yaw) >> 14;

    *cx = rx;
    *cy = (dy * cos_pitch - rz * sin_pitch) >> 14;
    *cz = (rz * cos_pitch + dy * sin_pitch) >> 14;
}

/*
 * Append one world-space quad (corners in Q8, convex order) to the
 * triangle list.  Clips against the near plane, projects at 640x480,
 * fan-triangulates with a constant per-face depth.
 */
static void emit_world_quad(const v3 *quad, uint16_t color, int32_t depth_bias)
{
    int32_t cx[4], cy[4], cz[4];
    int32_t kx[8], ky[8], kz[8];
    int32_t sx[8], sy[8];
    int32_t i, n = 0;
    int32_t zsum, depth;
    int32_t min_sx, max_sx, min_sy, max_sy;

    for (i = 0; i < 4; ++i)
        to_camera(quad[i].x, quad[i].y, quad[i].z, &cx[i], &cy[i], &cz[i]);

    /* Sutherland-Hodgman clip against cz >= NEAR_Z. */
    for (i = 0; i < 4; ++i) {
        int32_t j = (i + 1) & 3;
        int32_t in_i = cz[i] >= NEAR_Z, in_j = cz[j] >= NEAR_Z;

        if (in_i) {
            kx[n] = cx[i]; ky[n] = cy[i]; kz[n] = cz[i]; ++n;
        }
        if (in_i != in_j) {
            /* Operands stay well under 2^31: camera coords are bounded
             * by the cloud cull radius (|c| < 8000 in Q8). */
            int32_t dz = cz[j] - cz[i];
            int32_t num = NEAR_Z - cz[i];
            kx[n] = cx[i] + sdiv32((cx[j] - cx[i]) * num, dz);
            ky[n] = cy[i] + sdiv32((cy[j] - cy[i]) * num, dz);
            kz[n] = NEAR_Z;
            ++n;
        }
    }
    if (n < 3)
        return;

    zsum = 0;
    for (i = 0; i < n; ++i) {
        int32_t ex = 320 + project_divide(kx[i] * FOCAL, kz[i]);
        int32_t ey = 240 - project_divide(ky[i] * FOCAL, kz[i]);

        if (ex < -6000) ex = -6000;
        if (ex > 6000) ex = 6000;
        if (ey < -6000) ey = -6000;
        if (ey > 6000) ey = 6000;
        sx[i] = ex;
        sy[i] = ey;
        zsum += kz[i];
    }

    min_sx = max_sx = sx[0];
    min_sy = max_sy = sy[0];
    for (i = 1; i < n; ++i) {
        if (sx[i] < min_sx) min_sx = sx[i];
        if (sx[i] > max_sx) max_sx = sx[i];
        if (sy[i] < min_sy) min_sy = sy[i];
        if (sy[i] > max_sy) max_sy = sy[i];
    }
    if (max_sx < 0 || min_sx > SCREEN_W - 1 ||
        max_sy < 0 || min_sy > SCREEN_H - 1)
        return;

    depth = sdiv32(zsum, n) * 5 + depth_bias;
    if (depth < 8) depth = 8;
    /*
     * The triangle ABI carries 16.16 depth in a signed 32-bit word.
     * Keep the integer half below 0x8000; otherwise a far primitive would
     * be interpreted as a negative depth and incorrectly win every test.
     */
    if (depth > 0x7ffe) depth = 0x7ffe;

    for (i = 2; i < n; ++i)
        list_tri(sx[0], sy[0], sx[i - 1], sy[i - 1], sx[i], sy[i],
                 (uint32_t)depth, color);
}

/* Block-face corner tables, unit cube at origin, Q8 offsets. */
static const int8_t face_corner[6][4][3] = {
    { {0,1,0}, {0,1,1}, {1,1,1}, {1,1,0} },  /* +Y */
    { {0,0,0}, {1,0,0}, {1,0,1}, {0,0,1} },  /* -Y */
    { {1,0,0}, {1,1,0}, {1,1,1}, {1,0,1} },  /* +X */
    { {0,0,0}, {0,0,1}, {0,1,1}, {0,1,0} },  /* -X */
    { {0,0,1}, {1,0,1}, {1,1,1}, {0,1,1} },  /* +Z */
    { {0,0,0}, {0,1,0}, {1,1,0}, {1,0,0} }   /* -Z */
};
static const int8_t face_dir[6][3] = {
    {0,1,0}, {0,-1,0}, {1,0,0}, {-1,0,0}, {0,0,1}, {0,0,-1}
};

static void block_face_quad(int32_t x, int32_t y, int32_t z, int32_t f,
                            v3 *quad)
{
    int32_t i;

    for (i = 0; i < 4; ++i) {
        quad[i].x = (x + face_corner[f][i][0]) << 8;
        quad[i].y = (y + face_corner[f][i][1]) << 8;
        quad[i].z = (z + face_corner[f][i][2]) << 8;
    }
}

/* Face visible only from its outside half-space (backface culling). */
static int32_t face_visible(int32_t x, int32_t y, int32_t z, int32_t f)
{
    switch (f) {
    case 0: return eye_y > ((y + 1) << 8);
    case 1: return eye_y < (y << 8);
    case 2: return eye_x > ((x + 1) << 8);
    case 3: return eye_x < (x << 8);
    case 4: return eye_z > ((z + 1) << 8);
    default: return eye_z < (z << 8);
    }
}

static v3 lerp_v3(v3 a, v3 b, int32_t num, int32_t den)
{
    v3 r;
    int32_t shift = den == 8 ? 3 : (den == 4 ? 2 : (den == 2 ? 1 : 0));
    int32_t dx = (b.x - a.x) * num;
    int32_t dy = (b.y - a.y) * num;
    int32_t dz = (b.z - a.z) * num;

    /* Texture grids use n={1,2,4,8}. Preserve C truncation toward zero
     * for negative deltas instead of relying on signed right-shift floor. */
    if (shift) {
        r.x = a.x + (dx < 0 ? -((-dx) >> shift) : (dx >> shift));
        r.y = a.y + (dy < 0 ? -((-dy) >> shift) : (dy >> shift));
        r.z = a.z + (dz < 0 ? -((-dz) >> shift) : (dz >> shift));
    } else {
        r.x = a.x + dx;
        r.y = a.y + dy;
        r.z = a.z + dz;
    }
    return r;
}

/*
 * Material-specific procedural texel. Each returned color covers one
 * sub-quad, giving the flat-color rasterizer a recognizable Minecraft-like
 * atlas without adding a texture sampler to the already timing-tight PL.
 */
static uint16_t material_texel(uint8_t material, int32_t face,
                               uint16_t base, int32_t i, int32_t j,
                               int32_t n, uint32_t seed)
{
    uint32_t light = 29u + (seed & 5u);

    switch (material) {
    case M_GRASS:
        if (face == 0) {
            /* Bright top with sparse dark blades. */
            light = ((seed >> 4) & 7u) == 0u ? 23u : 29u + (seed & 6u);
        } else if (face >= 2) {
            /* Irregular green fringe above the dirt-colored side. */
            int32_t fringe = n > 2 ? n - 2 - (int32_t)((seed >> 7) & 1u)
                                   : n - 1;
            if (((face == 2 || face == 5) ? i : j) >= fringe)
                return shade565(0x3ce8u, 29u + (seed & 3u), 32u);
        }
        break;
    case M_DIRT:
        light = ((seed >> 3) & 3u) == 0u ? 24u : 28u + (seed & 5u);
        break;
    case M_STONE:
        light = ((seed >> 5) & 7u) == 0u ? 21u : 27u + (seed & 7u);
        break;
    case M_WOOD:
        if (face <= 1)
            light = ((i + j) & 1) ? 23u : 32u; /* end-grain rings */
        else
            light = (i & 1) ? 25u : 33u;       /* long bark stripes */
        break;
    case M_LEAF:
        light = ((i ^ j ^ (int32_t)seed) & 1) ? 24u : 34u;
        break;
    case M_PLANK:
        light = (j == 0 || ((i + (j >> 1)) & 3) == 0) ? 23u
                                                       : 30u + (seed & 3u);
        break;
    case M_BRICK:
        /* Alternating brick courses with dark mortar cells. */
        if (j == 0 || ((i + ((j & 1) ? 1 : 0)) & 3) == 0)
            light = 19u;
        else
            light = 29u + (seed & 3u);
        break;
    case M_SAND:
        light = ((seed >> 2) & 7u) == 0u ? 25u : 30u + (seed & 3u);
        break;
    case M_LAMP:
        light = ((i == 0 || j == 0 || i == n - 1 || j == n - 1)
                 ? 27u : 36u);
        break;
    case M_WATER:
        light = ((i + j + (int32_t)(frame >> 3)) & 1) ? 30u : 32u;
        break;
    default:
        break;
    }
    return shade565(base, light, 32u);
}

/*
 * Emit one block face as an n x n grid of sub-quads with a per-cell hash
 * shade so flat surfaces read as textured, then fog toward the horizon
 * with distance.  n scales down with distance to bound triangle count.
 */
static void emit_textured_face(int32_t x, int32_t y, int32_t z, int32_t f,
                               uint8_t material, uint16_t color,
                               int32_t dist2)
{
    v3 quad[4], cell[4];
    int32_t n, i, j;
    uint32_t cell_seed;
    uint16_t fogged = color;

    /* Original-like distant haze: retain material color in the playable
     * foreground and blend by at most one half near the view limit. */
    if (dist2 > FOG_START2) {
        int32_t fog = dist2 - FOG_START2;
        int32_t span = VIEW_RADIUS * VIEW_RADIUS - FOG_START2;
        if (fog > span) fog = span;
        fogged = blend565(color, FOG_COLOR, (uint32_t)(fog * 4),
                          (uint32_t)(span * 8));
    }

    n = (dist2 < 12) ? 8 : (dist2 < 48 ? 4 :
                            (dist2 < 120 ? 2 : 1));
    block_face_quad(x, y, z, f, quad);

    for (j = 0; j < n; ++j)
        for (i = 0; i < n; ++i) {
            v3 top_l = lerp_v3(quad[0], quad[1], i, n);
            v3 top_r = lerp_v3(quad[0], quad[1], i + 1, n);
            v3 bot_l = lerp_v3(quad[3], quad[2], i, n);
            v3 bot_r = lerp_v3(quad[3], quad[2], i + 1, n);
            uint16_t c;

            cell[0] = lerp_v3(top_l, bot_l, j, n);
            cell[1] = lerp_v3(top_r, bot_r, j, n);
            cell[2] = lerp_v3(top_r, bot_r, j + 1, n);
            cell[3] = lerp_v3(top_l, bot_l, j + 1, n);

            cell_seed = hash2(widx(x, y, z) * 6 + f, i * 5 + j);
            c = material_texel(material, f, fogged, i, j, n, cell_seed);
            emit_world_quad(cell, c, 0);
        }
}

static void render_world(void)
{
    int32_t pcx = px >> 8, pcz = pz >> 8;
    int32_t x0 = pcx - VIEW_RADIUS, x1 = pcx + VIEW_RADIUS;
    int32_t z0 = pcz - VIEW_RADIUS, z1 = pcz + VIEW_RADIUS;
    int32_t x, y, z, f;

    if (x0 < 0) x0 = 0;
    if (z0 < 0) z0 = 0;
    if (x1 >= WX) x1 = WX - 1;
    if (z1 >= WZ) z1 = WZ - 1;

    for (z = z0; z <= z1; ++z)
        for (x = x0; x <= x1; ++x) {
            int32_t ddx = x - pcx, ddz = z - pcz;
            int32_t dist2 = ddx * ddx + ddz * ddz;

            if (dist2 > VIEW_RADIUS * VIEW_RADIUS)
                continue;
            for (y = 0; y < WY; ++y) {
                uint8_t m = world[widx(x, y, z)];

                if (m == M_AIR)
                    continue;
                for (f = 0; f < 6; ++f) {
                    if (!face_visible(x, y, z, f))
                        continue;
                    if (block_at(x + face_dir[f][0], y + face_dir[f][1],
                                 z + face_dir[f][2]) != M_AIR)
                        continue;
                    emit_textured_face(x, y, z, f, m,
                                       face_color[m][f], dist2);
                }
            }
        }
}

/* Screen row of the horizon for the current pitch (clamped). */
static int32_t horizon_row(void)
{
    int32_t horizon = 240 + sdiv32(sin_pitch * FOCAL, cos_pitch);

    if (horizon < -400) horizon = -400;
    if (horizon > 880) horizon = 880;
    return horizon;
}

/* Sky background color for a screen row: zenith blue fading into the
 * horizon haze over the 300 rows above the horizon. */
static uint16_t sky_row_color(int32_t row)
{
    int32_t d = row - (horizon_row() - 300);

    if (d < 0) d = 0;
    if (d > 300) d = 300;
    return blend565(SKY_TOP, SKY_HORIZON, (uint32_t)d, 300u);
}

/* Sky gradient bands, sun disc and drifting flat clouds.  All of it sits
 * at far depth so the world always wins the Z test. */
static void render_sky(void)
{
    int32_t horizon = horizon_row();
    int32_t band, sun_delta, sun_x, sun_y;
    int32_t cx0, cz0, cx, cz, drift_q8, cell_shift;
    v3 quad[4];

    /* Twelve narrow bands hide the coarse posterization visible in the
     * first 640x480 preview while remaining cheap (24 triangles total).
     * They hang from the horizon so they track pitch. Rows outside the bands
     * are covered by the per-tile clear color from sky_row_color(). */
    for (band = 0; band < 12; ++band) {
        int32_t top = horizon - 300 + band * 25;
        uint16_t c = blend565(SKY_TOP, SKY_HORIZON,
                              (uint32_t)band, 12u);

        if (top + 24 < 0 || top > SCREEN_H - 1)
            continue;
        list_rect(0, top, SCREEN_W - 1, top + 24, 0x7ffd, c);
    }
    /* Below-horizon haze so looking down never shows raw clear color. */
    if (horizon <= SCREEN_H - 1)
        list_rect(0, horizon < 0 ? 0 : horizon, SCREEN_W - 1, SCREEN_H - 1,
                  0x7ffd, SKY_HORIZON);

    /* Sun: fixed azimuth at yaw 32, elevation ~35 degrees. */
    sun_delta = (32 - yaw) & 255;
    if (sun_delta > 127)
        sun_delta -= 256;
    if (sun_delta > -50 && sun_delta < 50) {
        sun_x = 320 + sun_delta * 11;
        sun_y = horizon - 260;
        list_rect(sun_x - 26, sun_y - 26, sun_x + 26, sun_y + 26,
                  0x7ffb, SUN_COLOR);
        list_rect(sun_x - 34, sun_y - 18, sun_x + 34, sun_y + 18,
                  0x7ffb, SUN_COLOR);
    }

    /* Clouds: flat quads on an 8-block grid at y = 22 drifting +X with
     * the frame counter.  The hash cell index shifts by one exactly when
     * the fractional drift wraps, so motion is continuous. */
    drift_q8 = (int32_t)((frame * 2u) & 2047u);
    cell_shift = (int32_t)(frame >> 10);
    cx0 = (px >> 8) - CLOUD_RADIUS;
    cz0 = (pz >> 8) - CLOUD_RADIUS;
    for (cz = cz0 & ~7; cz <= cz0 + 2 * CLOUD_RADIUS; cz += 8)
        for (cx = cx0 & ~7; cx <= cx0 + 2 * CLOUD_RADIUS; cx += 8) {
            int32_t gx = (cx >> 3) - cell_shift, gz = cz >> 3;

            if ((hash2(gx, gz) & 7u) > 2u)
                continue;
            quad[0].x = (cx << 8) + drift_q8;
            quad[0].y = 22 << 8;
            quad[0].z = cz << 8;
            quad[1] = quad[0]; quad[1].x += 6 << 8;
            quad[2] = quad[1]; quad[2].z += 5 << 8;
            quad[3] = quad[0]; quad[3].z += 5 << 8;
            emit_world_quad(quad, CLOUD_COLOR, -2);
        }
}

/* Outline the selected face with four thin dark quads, depth-biased so
 * they always win the Z test against the face they decorate. */
static void render_selection(void)
{
    v3 quad[4], edge[4];
    int32_t e, i;

    if (!sel_valid)
        return;
    block_face_quad(sel_x, sel_y, sel_z, sel_face, quad);
    for (e = 0; e < 4; ++e) {
        v3 a = quad[e], b = quad[(e + 1) & 3];
        v3 center;

        center.x = (quad[0].x + quad[1].x + quad[2].x + quad[3].x) / 4;
        center.y = (quad[0].y + quad[1].y + quad[2].y + quad[3].y) / 4;
        center.z = (quad[0].z + quad[1].z + quad[2].z + quad[3].z) / 4;
        edge[0] = a;
        edge[1] = b;
        edge[2].x = b.x + ((center.x - b.x) >> 5);
        edge[2].y = b.y + ((center.y - b.y) >> 5);
        edge[2].z = b.z + ((center.z - b.z) >> 5);
        edge[3].x = a.x + ((center.x - a.x) >> 5);
        edge[3].y = a.y + ((center.y - a.y) >> 5);
        edge[3].z = a.z + ((center.z - a.z) >> 5);
        for (i = 0; i < 4; ++i) {
            /* nudge outline off the face plane toward the camera side */
            edge[i].x += face_dir[sel_face][0] * 2;
            edge[i].y += face_dir[sel_face][1] * 2;
            edge[i].z += face_dir[sel_face][2] * 2;
        }
        emit_world_quad(edge, 0x18e3, -220);
    }
}

static void render_hud(void)
{
    int32_t i;

    /* Crosshair with a dark outline for contrast. */
    list_rect(310, 237, 330, 243, 2, 0x2104);
    list_rect(317, 230, 323, 250, 2, 0x2104);
    list_rect(312, 239, 328, 241, 1, 0xffff);
    list_rect(319, 232, 321, 248, 1, 0xffff);

    /* Ten full block-hearts. There is no damage system yet, but the HUD
     * now has the familiar Classic survival-game silhouette and a stable
     * place for later health state. */
    for (i = 0; i < 10; ++i) {
        int32_t hx = 142 + i * 18;

        list_rect(hx + 2, 407, hx + 6, 411, 2, 0xffff);
        list_rect(hx + 10, 407, hx + 14, 411, 2, 0xffff);
        list_rect(hx, 411, hx + 16, 417, 2, 0xf800);
        list_rect(hx + 3, 418, hx + 13, 421, 2, 0xe800);
        list_rect(hx + 6, 422, hx + 10, 424, 2, 0xc800);
    }

    /* 9-slot hotbar, 40 px per slot. */
    for (i = 0; i < HOTBAR_LEN; ++i) {
        int32_t bx = 140 + i * 40;
        uint16_t border = (i == hotbar_sel) ? 0xffff : 0x39e7;

        list_rect(bx, 432, bx + 39, 475, 4, border);
        list_rect(bx + 3, 435, bx + 36, 472, 3,
                  shade565(face_color[hotbar_item[i]][0], 7, 8));
        /* small highlight strip gives the tile a beveled look */
        list_rect(bx + 3, 435, bx + 36, 441, 3,
                  face_color[hotbar_item[i]][0]);
    }
}

/* ------------------------------------------------------------------ */
/* Frame build and tiled submission                                   */
/* ------------------------------------------------------------------ */

static void build_frame(void)
{
    tri_count = 0;
    update_camera();
    render_sky();
    render_world();
    render_selection();
    render_hud();
}

static void submit_tiles(uint32_t fb_addr)
{
    int32_t ty, tx, i;

    for (ty = 0; ty < SCREEN_H / TILE_H; ++ty)
        for (tx = 0; tx < SCREEN_W / TILE_W; ++tx) {
            int32_t ox = tx * TILE_W, oy = ty * TILE_H;

            emit_clear(sky_row_color(oy + TILE_H / 2));
            for (i = 0; i < tri_count; ++i) {
                const tri_t *t = &tris[i];
                int32_t minx = t->x0, maxx = t->x0;
                int32_t miny = t->y0, maxy = t->y0;

                if (t->x1 < minx) minx = t->x1;
                if (t->x1 > maxx) maxx = t->x1;
                if (t->x2 < minx) minx = t->x2;
                if (t->x2 > maxx) maxx = t->x2;
                if (t->y1 < miny) miny = t->y1;
                if (t->y1 > maxy) maxy = t->y1;
                if (t->y2 < miny) miny = t->y2;
                if (t->y2 > maxy) maxy = t->y2;
                if (maxx < ox || minx > ox + TILE_W - 1 ||
                    maxy < oy || miny > oy + TILE_H - 1)
                    continue;
                emit_ring_tri(t->x0 - ox, t->y0 - oy,
                              t->x1 - ox, t->y1 - oy,
                              t->x2 - ox, t->y2 - oy,
                              t->depth, t->color);
            }
            emit_flush(fb_addr + (uint32_t)(oy * FB_STRIDE + ox * 2),
                       FB_STRIDE);
        }
}

/* ------------------------------------------------------------------ */
/* Physics and interaction                                            */
/* ------------------------------------------------------------------ */

static int32_t aabb_hits_world(int32_t cx, int32_t cy, int32_t cz)
{
    int32_t bx0 = (cx - PLAYER_HALF) >> 8, bx1 = (cx + PLAYER_HALF) >> 8;
    int32_t by0 = cy >> 8, by1 = (cy + PLAYER_HEIGHT - 1) >> 8;
    int32_t bz0 = (cz - PLAYER_HALF) >> 8, bz1 = (cz + PLAYER_HALF) >> 8;
    int32_t x, y, z;

    for (y = by0; y <= by1; ++y)
        for (z = bz0; z <= bz1; ++z)
            for (x = bx0; x <= bx1; ++x)
                if (solid_at(x, y, z))
                    return 1;
    return 0;
}

static void move_player(void)
{
    int32_t n;

    n = px + vx;
    if (aabb_hits_world(n, py, pz))
        vx = 0;
    else
        px = n;

    n = pz + vz;
    if (aabb_hits_world(px, py, n))
        vz = 0;
    else
        pz = n;

    n = py + vy;
    if (aabb_hits_world(px, n, pz)) {
        if (vy < 0) {
            /* Land flush on the highest colliding cell top. */
            py = ((n >> 8) + 1) << 8;
            grounded = 1;
        }
        vy = 0;
    } else {
        py = n;
        grounded = aabb_hits_world(px, py - 4, pz);
    }
}

static void update_raycast(void)
{
    int32_t fx = (sin_yaw * cos_pitch) >> 14;   /* Q14 */
    int32_t fy = sin_pitch;
    int32_t fz = (cos_yaw * cos_pitch) >> 14;
    int32_t t, lx = -1000, ly = -1000, lz = -1000;

    sel_valid = 0;
    for (t = 16; t <= REACH_Q8; t += 16) {
        /* |f| <= 16384 and t <= 1280, so fx*t < 2^25: 32-bit safe. */
        int32_t wx = eye_x + ((fx * t) >> 14);
        int32_t wy = eye_y + ((fy * t) >> 14);
        int32_t wz = eye_z + ((fz * t) >> 14);
        int32_t bx = wx >> 8, by = wy >> 8, bz = wz >> 8;

        if (bx == lx && by == ly && bz == lz)
            continue;
        if (in_world(bx, by, bz) &&
            world[widx(bx, by, bz)] != M_AIR &&
            world[widx(bx, by, bz)] != M_WATER) {
            int32_t ddx = bx - lx, ddy = by - ly, ddz = bz - lz;

            sel_valid = 1;
            sel_x = bx; sel_y = by; sel_z = bz;
            /* Entry face from the previous traversed cell. */
            if (ddy == -1 && !ddx && !ddz)      sel_face = 0;
            else if (ddy == 1 && !ddx && !ddz)  sel_face = 1;
            else if (ddx == -1 && !ddy && !ddz) sel_face = 2;
            else if (ddx == 1 && !ddy && !ddz)  sel_face = 3;
            else if (ddz == -1 && !ddx && !ddy) sel_face = 4;
            else if (ddz == 1 && !ddx && !ddy)  sel_face = 5;
            else                                sel_face = 0;
            return;
        }
        lx = bx; ly = by; lz = bz;
    }
}

static void try_break(void)
{
    if (!sel_valid || sel_y == 0)   /* keep a bedrock floor */
        return;
    world[widx(sel_x, sel_y, sel_z)] = M_AIR;
}

static void try_place(void)
{
    int32_t nx, ny, nz;

    if (!sel_valid)
        return;
    nx = sel_x + face_dir[sel_face][0];
    ny = sel_y + face_dir[sel_face][1];
    nz = sel_z + face_dir[sel_face][2];
    if (!in_world(nx, ny, nz) || world[widx(nx, ny, nz)] != M_AIR)
        return;
    world[widx(nx, ny, nz)] = hotbar_item[hotbar_sel];
    if (aabb_hits_world(px, py, pz)) {
        world[widx(nx, ny, nz)] = M_AIR;  /* would trap the player */
        return;
    }
}

static void update_game(uint32_t in)
{
    uint32_t pressed = in & ~prev_input;
    int32_t speed = WALK_SPEED;
    int32_t mx = 0, mz = 0;

    /* Look. */
    if (in & IN_TURN_LEFT)  yaw -= TURN_SPEED;
    if (in & IN_TURN_RIGHT) yaw += TURN_SPEED;
    yaw &= 255;

    /* Walk in the yaw plane. */
    if (in & IN_FORWARD) {
        mx += sin_q14(yaw);
        mz += cos_q14(yaw);
    }
    if (in & IN_BACKWARD) {
        mx -= sin_q14(yaw);
        mz -= cos_q14(yaw);
    }
    vx = (mx * speed) >> 14;
    vz = (mz * speed) >> 14;
    if (mx || mz)
        bob_phase = (bob_phase + 16) & 255;

    /* Gravity and jumping. */
    vy -= GRAVITY;
    if (vy < -TERMINAL_FALL)
        vy = -TERMINAL_FALL;
    move_player();
    update_camera();
    update_raycast();

    /* Break/place: act on press, then autorepeat while held. */
    if (in & IN_FIRE) {
        if ((pressed & IN_FIRE) || ++break_held >= ACT_REPEAT) {
            try_break();
            break_held = 0;
        }
    } else {
        break_held = ACT_REPEAT;
    }
    if (in & IN_USE) {
        if ((pressed & IN_USE) || ++place_held >= ACT_REPEAT) {
            try_place();
            place_held = 0;
        }
    } else {
        place_held = ACT_REPEAT;
    }

    prev_input = in;
}

static void spawn_player(void)
{
    int32_t sx = 5, sz = 14;
    int32_t h = 4; /* spawn path surface is deliberately flattened at y=4 */

    /* Fixed open-meadow spawn facing +X along the path toward the house.
     * yaw=64 is +X in the Q8 angle convention. */
    px = (sx << 8) + 128;
    pz = (sz << 8) + 128;
    py = (h + 1) << 8;
    vx = vy = vz = 0;
    yaw = 64;
    pitch = 0;
    grounded = 1;
    bob_phase = 0;
    hotbar_sel = 0;
    prev_input = 0;
    break_held = ACT_REPEAT;
    place_held = ACT_REPEAT;
}

/* ------------------------------------------------------------------ */
/* Main loops                                                         */
/* ------------------------------------------------------------------ */

#ifndef HOST_PREVIEW
static void wait_gpu_idle(void)
{
    uint32_t spin = 0;

    while ((csr[REG_RING_HEAD] != tail ||
            (csr[REG_STATUS] & STATUS_FLUSH_BUSY)) &&
           csr[REG_FAULT] == 0) {
        if (++spin == 0xffffffffu)
            break;
    }
}

/*
 * FRONT_BUFFER is sampled by the scanout only when it starts fetching a new
 * frame at vblank. Wait for that latch before reusing the old front buffer;
 * otherwise a fast game frame can overwrite pixels that VGA is still
 * reading. This also makes the first frame deterministic: scanout remains
 * disabled until one complete framebuffer has been flushed.
 */
static int32_t present_buffer(uint32_t address, int32_t *scanout_armed)
{
    uint32_t before = csr[REG_FRAME_COUNT];
    uint32_t spin = 0;

    csr[REG_FRONT_BUF] = address;
    if (!*scanout_armed) {
        csr[REG_CONTROL] = 2u;
        *scanout_armed = 1;
    }
    while (csr[REG_FRAME_COUNT] == before && csr[REG_FAULT] == 0) {
        if (++spin == PRESENT_TIMEOUT)
            return 0;
    }
    return csr[REG_FAULT] == 0;
}

void stage1_main(void)
{
    uint32_t fb[2] = { FB0_ADDR, FB1_ADDR };
    uint32_t back = 1;
    uint32_t last_underruns;
    uint32_t runtime_fault = 0;
    int32_t scanout_armed = 0;

    enable_cached_identity_map();
    frame_timer_start();
    init_projection_reciprocals();

    tail = csr[REG_RING_HEAD] & (RING_BYTES - 1u);
    csr[REG_RING_SIZE] = RING_BYTES;
    /* Stage0's gate may have armed scanout for its frame-counter test.
     * Disarm it while the first complete game frame is built in FB1. */
    csr[REG_CONTROL] = 4u;
    last_underruns = csr[REG_SCAN_UNDERRUN];
    mailbox[0] = 0x56585431u; /* VXT1 */
    mailbox[1] = 0;
    mailbox[2] = 0;
    profile[0] = 0x56585032u; /* VXP2 */
    profile[1] = 0;
    profile[2] = 0;
    profile[3] = 0;
    profile[4] = 0;
    profile[5] = 0;
    profile[6] = 0;
    profile[7] = 0;

    init_world();
    init_materials();
    spawn_player();

    for (;;) {
        uint32_t c0, c1, c2, c3, c4;
        uint32_t frame_tail;

        c0 = frame_timer_cycles();
        update_game(csr[REG_INPUT_STATE]);
        build_frame();
        c1 = frame_timer_cycles();
        frame_tail = tail;
        submit_tiles(fb[back]);
        c2 = frame_timer_cycles();
        /* The ring is Normal Non-cacheable, so drain buffered command
         * stores before publishing the tail and ringing the device doorbell. */
        dsb();
        csr[REG_RING_TAIL] = tail;
        csr[REG_DOORBELL] = 1;
        wait_gpu_idle();
        c3 = frame_timer_cycles();
        if (!present_buffer(fb[back], &scanout_armed)) {
            runtime_fault = csr[REG_FAULT] != 0 ? csr[REG_FAULT]
                                                : 0xe0040001u;
            mailbox[2] = runtime_fault;
            continue;
        }
        c4 = frame_timer_cycles();
        back ^= 1u;
        mailbox[1] = ++frame;
        profile[1] = frame;
        profile[2] = (uint32_t)tri_count;
        profile[3] = (tail - frame_tail) & (RING_BYTES - 1u);
        profile[4] = c1 - c0; /* update + camera + scene build */
        profile[5] = c2 - c1; /* tile binning + uncached ring writes */
        profile[6] = c3 - c2; /* PL command fetch/raster/flush */
        profile[7] = c4 - c3; /* vblank presentation wait */
        if (csr[REG_SCAN_UNDERRUN] != last_underruns) {
            last_underruns = csr[REG_SCAN_UNDERRUN];
            runtime_fault = 0xe0040002u;
        }
        mailbox[2] = csr[REG_FAULT] | runtime_fault;
    }
}
#endif

#ifdef HOST_PREVIEW
static int host_control_selftest(void)
{
    int32_t x0, yaw0;

    init_world();
    init_materials();

    spawn_player(); x0 = px; update_game(IN_FORWARD);
    if (px <= x0) return 10;
    spawn_player(); x0 = px; update_game(IN_BACKWARD);
    if (px >= x0) return 11;
    spawn_player(); yaw0 = yaw; update_game(IN_TURN_LEFT);
    if (yaw >= yaw0) return 14;
    spawn_player(); yaw0 = yaw; update_game(IN_TURN_RIGHT);
    if (yaw <= yaw0) return 15;

    fprintf(stderr, "STAGE1_CONTROL_SELFTEST_PASS "
                    "buttons=4 chords=2 fov_h_deg=90\n");
    return 0;
}

/*
 * Host harness: stage1_host <out.bin> [input_hex:ticks ...]
 * Runs the exact update_game()/build_frame()/submit_tiles() code with a
 * scripted input sequence, then writes the final frame's command stream
 * (CLEAR + TRIANGLE + FLUSH per tile).
 */
int main(int argc, char **argv)
{
    FILE *output;
    int32_t arg;

    if (argc < 2) {
        fprintf(stderr,
                "usage: %s <out.bin> [input_hex:ticks ...]\n", argv[0]);
        return 2;
    }
    if (strcmp(argv[1], "--selftest") == 0)
        return host_control_selftest();

    init_world();
    init_materials();
    init_projection_reciprocals();
    spawn_player();

    for (arg = 2; arg < argc; ++arg) {
        uint32_t value = 0;
        int32_t ticks = 0, t;

        if (sscanf(argv[arg], "%x:%d", &value, &ticks) != 2) {
            fprintf(stderr, "bad step '%s'\n", argv[arg]);
            return 2;
        }
        for (t = 0; t < ticks; ++t) {
            host_input = value;
            update_game(host_input);
        }
    }

    tail = 0;
    frame = 240;   /* nonzero so the clouds have drifted a little */
    build_frame();
    submit_tiles(FB0_ADDR);

    output = fopen(argv[1], "wb");
    if (!output)
        return 3;
    if (fwrite((const void *)host_ring, 1, tail, output) != tail) {
        fclose(output);
        return 4;
    }
    fclose(output);
    fprintf(stderr,
            "player x=%.3f y=%.3f z=%.3f yaw=%d pitch=%d grounded=%d\n",
            px / 256.0, py / 256.0, pz / 256.0, (int)yaw, (int)pitch,
            (int)grounded);
    fprintf(stderr,
            "sel valid=%d block=(%d,%d,%d) face=%d hotbar=%d tris=%d "
            "command_bytes=%u\n",
            (int)sel_valid, (int)sel_x, (int)sel_y, (int)sel_z,
            (int)sel_face, (int)hotbar_sel, (int)tri_count, tail);
    return 0;
}
#endif
