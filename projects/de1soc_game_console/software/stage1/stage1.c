/*
 * Stage1: bare-metal Minecraft-Classic-style voxel game for the DE1-SoC
 * voxel GPU, rendering natively at 640x480 through the DDR framebuffer.
 *
 * The PL now exposes a tiled pipeline: the on-chip 320x240 buffer is a
 * render tile.  Each frame the CPU builds one screen-space triangle list
 * at 640x480, then per tile emits CLEAR + the intersecting TRIANGLEs
 * (tile-relative coordinates) + FLUSH into the DDR back buffer, waits for
 * completion and flips FRONT_BUFFER.  Scanout reads the front buffer.
 *
 * World faces use the VGX3 four-lane hardware pixel shader: perspective
 * correct 16x16 material sampling, directional/dynamic light, alpha
 * test/blend and distance fog.  A block face is two textured triangles,
 * replacing the old CPU-generated grids of up to 128 flat triangles.
 *
 * Commands (AI_HANDOFF_MANUAL section 7 + FLUSH):
 *   CLEAR    0x03  16 B   color+depth fill of the tile
 *   TRIANGLE 0x20  32 B   constant-depth screen triangle
 *   FLUSH    0x30  16 B   copy tile -> DDR (base, stride)
 *   SHADER   0x40  16 B   texture, alpha, light and fog state
 *   TEX_TRI  0x41  64 B   perspective attribute planes
 *
 * HOST_PREVIEW builds this file as a native program that simulates input
 * and exports one frame's exact command stream for
 * tools/rasterize_commands.py (which understands the tile flushes).
 */
#include <stdint.h>
#include "../common/usb_hid.h"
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

/* Exact raw-button chords.  Single buttons retain walking and turning. */
#define CHORD_BREAK       0x3u /* KEY0 + KEY1 */
#define CHORD_LOOK_UP     0x5u /* KEY0 + KEY2 */
#define CHORD_NEXT_BLOCK  0x6u /* KEY1 + KEY2 */
#define CHORD_JUMP        0x9u /* KEY0 + KEY3 */
#define CHORD_LOOK_DOWN   0xau /* KEY1 + KEY3 */
#define CHORD_PLACE       0xcu /* KEY2 + KEY3 */
#define CHORD_EXIT        0xfu /* hold all four */
#define EXIT_HOLD_FRAMES  12

/* Screen and tile geometry. */
#define SCREEN_W 640
#define SCREEN_H 480
#define TILE_W   320
#define TILE_H   240
#define TILE_COLS (SCREEN_W / TILE_W)
#define TILE_ROWS (SCREEN_H / TILE_H)
#define TILE_COUNT (TILE_COLS * TILE_ROWS)

/* A compact but explorable world.  The 64x24x64 map occupies only 96 KiB
 * of HPS DDR while providing four times the old horizontal area. */
#define WX 64
#define WY 24
#define WZ 64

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
#define VIEW_RADIUS   20      /* horizontal cull radius, blocks  */
#define FOG_START2   225      /* distance-squared: 15 blocks    */
#define CLOUD_RADIUS  30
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
#define M_COBBLE 11
#define M_GLASS  12
#define M_SNOW   13
#define M_COAL   14
#define M_BEDROCK 15
#define M_COUNT 16
#define SEA_LEVEL 6

/* Classic voxel-survival daylight palette: nearly flat blue sky, matching
 * distance fog, slightly shaded clouds and a square warm-white sun. */
#define SKY_TOP     0x7d5fu
#define SKY_HORIZON 0x7d5fu
#define FOG_COLOR   0x8d9fu
#define CLOUD_COLOR 0xef7du
#define SUN_COLOR   0xffd9u

#define HOTBAR_LEN  9
#define MAX_TRIS   12288
#define MAX_TEX_TRIS 4096
#define CHUNK_SHIFT 2
#define CHUNK_SIZE  (1 << CHUNK_SHIFT)
#define CHUNKS_X    (WX / CHUNK_SIZE)
#define CHUNKS_Z    (WZ / CHUNK_SIZE)
#define CHUNK_COUNT (CHUNKS_X * CHUNKS_Z)
#define MAX_CACHED_FACES 32768

#define SHADER_ALPHA_TEST (1u << 0)
#define SHADER_ALPHA_BLEND (1u << 1)
#define SHADER_FOG         (1u << 2)

typedef struct { int32_t x, y, z; } v3;

typedef struct {
    int16_t x0, y0, x1, y1, x2, y2;
    uint16_t depth;
    uint16_t color;
} tri_t;

typedef struct {
    int16_t x0, y0, x1, y1, x2, y2;
    int32_t depth_o, depth_dx, depth_dy;
    int32_t uow_o, uow_dx, uow_dy;
    int32_t vow_o, vow_dx, vow_dy;
    int32_t invw_o, invw_dx, invw_dy;
    int16_t light_dx, light_dy;
    uint16_t fog_color;
    uint8_t texture, flags, alpha_ref, base_light, fog_amount;
} tex_tri_t;

typedef struct {
    uint8_t x, y, z, face, material, shadowed;
} cached_face_t;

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
static cached_face_t cached_faces[MAX_CACHED_FACES];
static uint32_t chunk_face_start[CHUNK_COUNT + 1];
static uint32_t cached_face_count;
#ifndef HOST_PREVIEW
static uint32_t build_breakdown[5];
#endif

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
        if (i == 0x03fu)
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
static tex_tri_t tex_tris[MAX_TEX_TRIS];
static int32_t tex_tri_count;
/*
 * Ordered per-tile bins remove the old 20 x full-list scan in
 * submit_tiles().  A triangle index is appended while the triangle is
 * created, so painter/order semantics remain identical within the flat and
 * textured passes.  The deliberately generous fixed capacities make an
 * overflow impossible while keeping the hot submit path branch-light.
 */
static uint16_t tile_flat_indices[TILE_COUNT][MAX_TRIS];
static uint16_t tile_tex_indices[TILE_COUNT][MAX_TEX_TRIS];
static uint16_t tile_flat_count[TILE_COUNT];
static uint16_t tile_tex_count[TILE_COUNT];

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
static int32_t exit_held, exit_requested;
static int32_t sel_valid, sel_x, sel_y, sel_z, sel_face;
static int32_t hotbar_sel;
static const uint8_t hotbar_item[HOTBAR_LEN] = {
    M_GRASS, M_DIRT, M_STONE, M_WOOD, M_LEAF,
    M_PLANK, M_COBBLE, M_SAND, M_GLASS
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

static void emit_nop(void)
{
    write_word(tail + 0, 0x00010000u);
    write_word(tail + 4, 0);
    write_word(tail + 8, 0);
    write_word(tail + 12, 0);
    tail = (tail + 16u) & (RING_BYTES - 1u);
}

static void align_published_tail(void)
{
    while ((tail & 63u) != 0)
        emit_nop();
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

static void emit_shader_state(uint8_t texture, uint8_t flags,
                              uint8_t alpha_ref, uint8_t base_light,
                              uint16_t fog_color, uint8_t fog_amount,
                              int16_t light_dx, int16_t light_dy)
{
    write_word(tail + 0, 0x00010040u);
    write_word(tail + 4, (uint32_t)texture |
                ((uint32_t)flags << 8) |
                ((uint32_t)alpha_ref << 16) |
                ((uint32_t)base_light << 24));
    write_word(tail + 8, (uint32_t)fog_color |
                ((uint32_t)fog_amount << 16));
    write_word(tail + 12, (uint16_t)light_dx |
                ((uint32_t)(uint16_t)light_dy << 16));
    tail = (tail + 16u) & (RING_BYTES - 1u);
}

static void emit_ring_tex_tri(const tex_tri_t *t, int32_t ox, int32_t oy)
{
    int32_t depth_o = t->depth_o + ox * t->depth_dx + oy * t->depth_dy;
    int32_t uow_o = t->uow_o + ox * t->uow_dx + oy * t->uow_dy;
    int32_t vow_o = t->vow_o + ox * t->vow_dx + oy * t->vow_dy;
    int32_t invw_o = t->invw_o + ox * t->invw_dx + oy * t->invw_dy;

    write_word(tail + 0, 0x00040041u);
    write_word(tail + 4, pack_xy(t->x0 - ox, t->y0 - oy));
    write_word(tail + 8, pack_xy(t->x1 - ox, t->y1 - oy));
    write_word(tail + 12, pack_xy(t->x2 - ox, t->y2 - oy));
    write_word(tail + 16, (uint32_t)depth_o);
    write_word(tail + 20, (uint32_t)t->depth_dx);
    write_word(tail + 24, (uint32_t)t->depth_dy);
    write_word(tail + 28, (uint32_t)uow_o);
    write_word(tail + 32, (uint32_t)t->uow_dx);
    write_word(tail + 36, (uint32_t)t->uow_dy);
    write_word(tail + 40, (uint32_t)vow_o);
    write_word(tail + 44, (uint32_t)t->vow_dx);
    write_word(tail + 48, (uint32_t)t->vow_dy);
    write_word(tail + 52, (uint32_t)invw_o);
    write_word(tail + 56, (uint32_t)t->invw_dx);
    write_word(tail + 60, (uint32_t)t->invw_dy);
    tail = (tail + 64u) & (RING_BYTES - 1u);
}

/* ------------------------------------------------------------------ */
/* Screen-space triangle list                                         */
/* ------------------------------------------------------------------ */

static void bin_screen_triangle(int32_t x0, int32_t y0,
                                int32_t x1, int32_t y1,
                                int32_t x2, int32_t y2,
                                uint16_t index, int32_t textured)
{
    int32_t minx = x0, maxx = x0, miny = y0, maxy = y0;
    int32_t tx0, tx1, ty0, ty1, tx, ty;

    if (x1 < minx) minx = x1;
    if (x1 > maxx) maxx = x1;
    if (x2 < minx) minx = x2;
    if (x2 > maxx) maxx = x2;
    if (y1 < miny) miny = y1;
    if (y1 > maxy) maxy = y1;
    if (y2 < miny) miny = y2;
    if (y2 > maxy) maxy = y2;

    if (maxx < 0 || minx >= SCREEN_W || maxy < 0 || miny >= SCREEN_H)
        return;
    if (minx < 0) minx = 0;
    if (miny < 0) miny = 0;
    if (maxx >= SCREEN_W) maxx = SCREEN_W - 1;
    if (maxy >= SCREEN_H) maxy = SCREEN_H - 1;
    tx0 = minx / TILE_W; tx1 = maxx / TILE_W;
    ty0 = miny / TILE_H; ty1 = maxy / TILE_H;

    for (ty = ty0; ty <= ty1; ++ty)
        for (tx = tx0; tx <= tx1; ++tx) {
            int32_t tile = ty * TILE_COLS + tx;
            if (textured)
                tile_tex_indices[tile][tile_tex_count[tile]++] = index;
            else
                tile_flat_indices[tile][tile_flat_count[tile]++] = index;
        }
}

static void list_tri(int32_t x0, int32_t y0, int32_t x1, int32_t y1,
                     int32_t x2, int32_t y2, uint32_t depth, uint16_t color)
{
    tri_t *t;
    uint16_t index;
    int32_t area = (x1 - x0) * (y2 - y0) - (y1 - y0) * (x2 - x0);

    if (area == 0 || tri_count >= MAX_TRIS)
        return;
    index = (uint16_t)tri_count;
    t = &tris[tri_count++];
    t->x0 = (int16_t)x0; t->y0 = (int16_t)y0;
    t->x1 = (int16_t)x1; t->y1 = (int16_t)y1;
    t->x2 = (int16_t)x2; t->y2 = (int16_t)y2;
    t->depth = (uint16_t)depth;
    t->color = color;
    bin_screen_triangle(x0, y0, x1, y1, x2, y2, index, 0);
}

static void list_rect(int32_t x0, int32_t y0, int32_t x1, int32_t y1,
                      uint32_t depth, uint16_t color)
{
    if (x1 < x0 || y1 < y0)
        return;
    list_tri(x0, y0, x1, y0, x1, y1, depth, color);
    list_tri(x0, y0, x1, y1, x0, y1, depth, color);
}

/*
 * Plane setup is the ideal Cortex-A9 VFPv3 workload: only eight divisions
 * per triangle, but each old integer division entered a long libgcc helper.
 * Single precision retains over 20 useful bits across this screen/attribute
 * range and maps to native VMUL/VSUB/VDIV/VCVT instructions.  Pixel
 * interpolation and sampling remain deterministic fixed point in the PL.
 */
static int32_t plane_delta_vfp(int32_t a0, int32_t a1, int32_t a2,
                               int32_t p0, int32_t p1, int32_t p2,
                               int32_t q0, int32_t q1, int32_t q2)
{
    float numerator =
        (float)(a1 - a0) * (float)(q2 - q0) -
        (float)(a2 - a0) * (float)(q1 - q0);
    float denominator =
        (float)(p1 - p0) * (float)(q2 - q0) -
        (float)(p2 - p0) * (float)(q1 - q0);

    if (denominator == 0.0f)
        return 0;
    return (int32_t)(numerator / denominator);
}

static void list_tex_tri(const int32_t *sx, const int32_t *sy,
                         const int32_t *depth, const int32_t *uow,
                         const int32_t *vow, const int32_t *invw,
                         int32_t i0, int32_t i1, int32_t i2,
                         uint8_t texture, uint8_t flags,
                         uint8_t alpha_ref, uint8_t base_light,
                         uint8_t fog_amount)
{
    tex_tri_t *t;
    uint16_t index;
    int32_t area = (sx[i1] - sx[i0]) * (sy[i2] - sy[i0]) -
                   (sy[i1] - sy[i0]) * (sx[i2] - sx[i0]);

    if (area == 0 || tex_tri_count >= MAX_TEX_TRIS)
        return;
    index = (uint16_t)tex_tri_count;
    t = &tex_tris[tex_tri_count++];
    t->x0 = (int16_t)sx[i0]; t->y0 = (int16_t)sy[i0];
    t->x1 = (int16_t)sx[i1]; t->y1 = (int16_t)sy[i1];
    t->x2 = (int16_t)sx[i2]; t->y2 = (int16_t)sy[i2];

#define SET_PLANE(prefix, values) do {                                      \
    t->prefix##_dx = plane_delta_vfp(                                       \
                                  (values)[i0], (values)[i1], (values)[i2], \
                                  sx[i0], sx[i1], sx[i2],                    \
                                  sy[i0], sy[i1], sy[i2]);                   \
    t->prefix##_dy = plane_delta_vfp(                                       \
                                  (values)[i0], (values)[i1], (values)[i2], \
                                  sy[i0], sy[i1], sy[i2],                    \
                                  sx[i0], sx[i1], sx[i2]);                   \
    t->prefix##_o = (values)[i0] - sx[i0] * t->prefix##_dx -               \
                    sy[i0] * t->prefix##_dy;                                \
} while (0)
    SET_PLANE(depth, depth);
    SET_PLANE(uow, uow);
    SET_PLANE(vow, vow);
    SET_PLANE(invw, invw);
#undef SET_PLANE

    t->texture = texture;
    t->flags = flags;
    t->alpha_ref = alpha_ref;
    t->base_light = base_light;
    t->fog_color = FOG_COLOR;
    t->fog_amount = fog_amount;
    /* Subtle screen-space light ramp adds form without another texture read. */
    t->light_dx = -5;
    t->light_dy = 7;
    bin_screen_triangle(sx[i0], sy[i0], sx[i1], sy[i1],
                        sx[i2], sy[i2], index, 1);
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

static int32_t noise_corner(int32_t cx, int32_t cz, int32_t amplitude,
                            uint32_t salt)
{
    uint32_t range = (uint32_t)(amplitude * 2 + 1);
    return (int32_t)((hash2(cx ^ (int32_t)salt,
                            cz + (int32_t)(salt >> 8)) >> 8) % range)
           - amplitude;
}

static int32_t value_noise(int32_t x, int32_t z, int32_t shift,
                           int32_t amplitude, uint32_t salt)
{
    int32_t cell = 1 << shift;
    int32_t mask = cell - 1;
    int32_t cx = x >> shift, cz = z >> shift;
    int32_t fx = x & mask, fz = z & mask;
    int32_t a = noise_corner(cx, cz, amplitude, salt);
    int32_t b = noise_corner(cx + 1, cz, amplitude, salt);
    int32_t c = noise_corner(cx, cz + 1, amplitude, salt);
    int32_t d = noise_corner(cx + 1, cz + 1, amplitude, salt);
    int32_t ab = a * (cell - fx) + b * fx;
    int32_t cd = c * (cell - fx) + d * fx;

    return (ab * (cell - fz) + cd * fz +
            (1 << (shift * 2 - 1))) >> (shift * 2);
}

static int32_t ground_height(int32_t x, int32_t z)
{
    int32_t broad = value_noise(x, z, 4, 5, 0x41u);
    int32_t medium = value_noise(x, z, 3, 3, 0x9du);
    int32_t detail = value_noise(x, z, 2, 1, 0xe7u);
    int32_t h = 8 + broad + medium + detail;

    if (h < 3) h = 3;
    if (h > WY - 7) h = WY - 7;
    return h;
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

static void set_block_safe(int32_t x, int32_t y, int32_t z, uint8_t material)
{
    if (in_world(x, y, z))
        world[widx(x, y, z)] = material;
}

static void fill_box(int32_t x0, int32_t y0, int32_t z0,
                     int32_t x1, int32_t y1, int32_t z1,
                     uint8_t material)
{
    int32_t x, y, z;

    for (y = y0; y <= y1; ++y)
        for (z = z0; z <= z1; ++z)
            for (x = x0; x <= x1; ++x)
                set_block_safe(x, y, z, material);
}

static void flatten_lot(int32_t x0, int32_t z0, int32_t x1, int32_t z1,
                        int32_t surface, uint8_t top)
{
    int32_t x, y, z;

    for (z = z0; z <= z1; ++z)
        for (x = x0; x <= x1; ++x) {
            for (y = 0; y < surface; ++y)
                set_block_safe(x, y, z, y == 0 ? M_BEDROCK : M_DIRT);
            set_block_safe(x, surface, z, top);
            for (y = surface + 1; y < WY; ++y)
                set_block_safe(x, y, z, M_AIR);
        }
}

static void build_house(int32_t x0, int32_t z0, int32_t floor_y,
                        int32_t width, int32_t depth)
{
    int32_t x, y, z;
    int32_t x1 = x0 + width - 1, z1 = z0 + depth - 1;
    int32_t door_x = x0 + width / 2;

    fill_box(x0, floor_y, z0, x1, floor_y, z1, M_COBBLE);
    for (y = floor_y + 1; y <= floor_y + 4; ++y)
        for (z = z0; z <= z1; ++z)
            for (x = x0; x <= x1; ++x) {
                int32_t edge = x == x0 || x == x1 || z == z0 || z == z1;
                int32_t post = (x == x0 || x == x1) &&
                               (z == z0 || z == z1);

                if (edge)
                    set_block_safe(x, y, z, post ? M_WOOD : M_PLANK);
            }

    /* Front door and glazed windows. */
    set_block_safe(door_x, floor_y + 1, z0, M_AIR);
    set_block_safe(door_x, floor_y + 2, z0, M_AIR);
    set_block_safe(x0 + 1, floor_y + 2, z0, M_GLASS);
    set_block_safe(x1 - 1, floor_y + 2, z0, M_GLASS);
    set_block_safe(x0, floor_y + 2, z0 + depth / 2, M_GLASS);
    set_block_safe(x1, floor_y + 2, z0 + depth / 2, M_GLASS);
    set_block_safe(x0 + 1, floor_y + 2, z1, M_GLASS);
    set_block_safe(x1 - 1, floor_y + 2, z1, M_GLASS);

    /* Minecraft-like stepped gable roof with eaves. */
    fill_box(x0 - 1, floor_y + 5, z0 - 1,
             x1 + 1, floor_y + 5, z1 + 1, M_BRICK);
    fill_box(x0, floor_y + 6, z0,
             x1, floor_y + 6, z1, M_BRICK);
    fill_box(x0 + 1, floor_y + 7, z0 + 1,
             x1 - 1, floor_y + 7, z1 - 1, M_BRICK);
    set_block_safe(x1 - 1, floor_y + 3, z1 - 1, M_LAMP);
}

static void build_authentic_spawn(void)
{
    int32_t x, z;
    const int32_t surface = 8;

    /* An open village green, two buildings, paths, a well and a small
     * irrigated farm make the first frame read as a game world rather than
     * a single geometry demonstration. */
    flatten_lot(14, 20, 48, 44, surface, M_GRASS);
    build_house(37, 25, surface, 9, 8);
    build_house(25, 34, surface, 8, 7);

    for (x = 14; x <= 40; ++x) {
        set_block_safe(x, surface, 31, M_COBBLE);
        set_block_safe(x, surface, 32, M_COBBLE);
    }
    for (z = 31; z <= 40; ++z) {
        set_block_safe(29, surface, z, M_COBBLE);
        set_block_safe(30, surface, z, M_COBBLE);
    }

    /* Well with water, corner posts and a small roof. */
    fill_box(33, surface, 36, 37, surface, 40, M_COBBLE);
    fill_box(34, surface, 37, 36, surface, 39, M_WATER);
    set_block_safe(33, surface + 1, 36, M_WOOD);
    set_block_safe(37, surface + 1, 36, M_WOOD);
    set_block_safe(33, surface + 1, 40, M_WOOD);
    set_block_safe(37, surface + 1, 40, M_WOOD);
    set_block_safe(33, surface + 2, 36, M_WOOD);
    set_block_safe(37, surface + 2, 36, M_WOOD);
    set_block_safe(33, surface + 2, 40, M_WOOD);
    set_block_safe(37, surface + 2, 40, M_WOOD);
    fill_box(32, surface + 3, 35, 38, surface + 3, 41, M_PLANK);

    /* Alternating crop rows represented by leafy blocks around water. */
    for (z = 22; z <= 28; ++z)
        for (x = 22; x <= 31; ++x) {
            set_block_safe(x, surface, z,
                           (x == 26 || x == 27) ? M_WATER : M_DIRT);
            if (x != 26 && x != 27 && ((x + z) & 1) == 0)
                set_block_safe(x, surface + 1, z, M_LEAF);
        }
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
                if (y == 0)
                    m = M_BEDROCK;
                else if (y == h)
                    m = h <= SEA_LEVEL + 1 ? M_SAND :
                        (h >= WY - 8 ? M_SNOW : M_GRASS);
                else if (y >= h - 2)
                    m = M_DIRT;
                else if (y > 3 && (hash2(x * 17 + y, z * 13) & 31u) == 0u)
                    m = M_COAL;
                world[widx(x, y, z)] = m;
            }
            /* Shallow lakes make low terrain read as a coherent world
             * rather than isolated green columns. Water is opaque in the
             * current fixed-function GPU, but remains non-solid to player
             * collision and is not selected by the ray cast. */
            for (y = h + 1; y <= SEA_LEVEL && y < WY; ++y)
                world[widx(x, y, z)] = M_WATER;
        }

    /*
     * Keep the initial world a natural survival seed.  The old forced
     * village occupied almost the whole first view and read like a custom
     * tech demo, not a fresh Minecraft world.
     */

    /* Deterministic oak and birch-like trees across the natural terrain. */
    for (i = 0; i < 42; ++i) {
        int32_t tx = 2 + (int32_t)(hash2(i, 101) % (WX - 4));
        int32_t tz = 2 + (int32_t)(hash2(i, 211) % (WZ - 4));
        int32_t h = ground_height(tx, tz);
        int32_t ty, lx, lz;

        if (h > WY - 5)
            h = WY - 5;
        /* Keep only a small safe clearing around the player. */
        if (tx >= 28 && tx <= 36 && tz >= 28 && tz <= 36)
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
        0x2d7f, /* water blue       */
        0x6b4d, /* cobblestone      */
        0xbebf, /* glass blue-white */
        0xf7be, /* snow              */
        0x3186, /* coal ore         */
        0x2104  /* bedrock          */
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
    face_color[M_GLASS][0] = 0xdfffu;
    face_color[M_GLASS][1] = 0x8ddfu;
    face_color[M_SNOW][0] = 0xffffu;
    face_color[M_SNOW][1] = 0xbdf7u;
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

/*
 * Build a compact, chunk-ordered surface mesh only when world data changes.
 * The previous renderer rescanned all 64x24x64 cells and six neighbours
 * every frame even though almost the entire world is static.
 */
static void rebuild_face_cache(void)
{
    int32_t cx, cz, x, y, z, f;
    uint32_t chunk = 0;

    cached_face_count = 0;
    for (cz = 0; cz < CHUNKS_Z; ++cz)
        for (cx = 0; cx < CHUNKS_X; ++cx) {
            chunk_face_start[chunk++] = cached_face_count;
            for (z = cz * CHUNK_SIZE; z < (cz + 1) * CHUNK_SIZE; ++z)
                for (x = cx * CHUNK_SIZE; x < (cx + 1) * CHUNK_SIZE; ++x)
                    for (y = 0; y < WY; ++y) {
                        uint8_t material = world[widx(x, y, z)];

                        if (material == M_AIR)
                            continue;
                        for (f = 0; f < 6; ++f) {
                            cached_face_t *face;

                            if (block_at(x + face_dir[f][0],
                                         y + face_dir[f][1],
                                         z + face_dir[f][2]) != M_AIR)
                                continue;
                            if (cached_face_count >= MAX_CACHED_FACES)
                                continue;
                            face = &cached_faces[cached_face_count++];
                            face->x = (uint8_t)x;
                            face->y = (uint8_t)y;
                            face->z = (uint8_t)z;
                            face->face = (uint8_t)f;
                            face->material = material;
                            face->shadowed = 0;
                            {
                                int32_t yy;

                                for (yy = y + 1; yy < WY; ++yy) {
                                    uint8_t above = block_at(x, yy, z);

                                    if (above != M_AIR && above != M_GLASS &&
                                        above != M_WATER &&
                                        above != M_LEAF) {
                                        face->shadowed = 1;
                                        break;
                                    }
                                }
                            }
                        }
                    }
        }
    chunk_face_start[CHUNK_COUNT] = cached_face_count;
}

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
    case M_COBBLE:
        /* Irregular high-contrast stones with dark grout. */
        if (((i + (j & 1)) & 3) == 0 || j == 0)
            light = 18u;
        else
            light = 25u + ((seed >> 3) & 7u);
        break;
    case M_GLASS:
        /* Opaque classic-style glass: bright frame, cool inner panes. */
        light = (i == 0 || j == 0 || i == n - 1 || j == n - 1)
                ? 35u : 25u + (seed & 3u);
        break;
    case M_SNOW:
        light = ((seed >> 4) & 7u) == 0u ? 27u : 32u;
        break;
    case M_COAL:
        light = ((seed >> 2) & 3u) == 0u ? 10u : 24u;
        break;
    case M_BEDROCK:
        light = 12u + (seed & 15u);
        break;
    default:
        break;
    }
    return shade565(base, light, 32u);
}

static uint8_t material_texture(uint8_t material, int32_t face)
{
    switch (material) {
    case M_GRASS:   return face == 0 ? 0 : (face == 1 ? 1 : 15);
    case M_DIRT:    return 1;
    case M_STONE:   return 2;
    case M_SAND:    return 3;
    case M_PLANK:   return 4;
    case M_WOOD:    return 5;
    case M_LEAF:    return 6;
    case M_WATER:   return 7;
    case M_SNOW:    return face == 0 ? 8 : 1;
    case M_COAL:    return 9;
    case M_COBBLE:  return 10;
    case M_GLASS:   return 11;
    case M_BRICK:   return 12;
    case M_BEDROCK: return 13;
    case M_LAMP:    return 14;
    default:        return 2;
    }
}

static uint8_t face_light_level(int32_t face, uint8_t material,
                                uint8_t shadowed)
{
    static const uint8_t directional[6] = {255, 118, 205, 174, 226, 190};
    int32_t level = directional[face];
    int32_t daylight = 218 + ((sin_q14((int32_t)(frame >> 2)) + 16384) >> 10);

    if (material == M_LAMP)
        return 255;
    level = (level * daylight) >> 8;

    if (shadowed)
        level -= 48;
    if (level < 72) level = 72;
    if (level > 255) level = 255;
    return (uint8_t)level;
}

/*
 * Emit one face as a clipped polygon carrying UV, 1/w and depth at every
 * vertex. The HPS only calculates four screen-space planes; all per-pixel
 * perspective reconstruction, material lookup, lighting, alpha and fog run
 * in the four-lane PL shader.
 */
static void emit_textured_face(int32_t x, int32_t y, int32_t z, int32_t f,
                               uint8_t material, uint16_t color,
                               int32_t dist2, uint8_t shadowed)
{
    v3 quad[4];
    int32_t cx[4], cy[4], cz[4], uvx[4] = {0, 15 << 8, 15 << 8, 0};
    int32_t uvy[4] = {0, 0, 15 << 8, 15 << 8};
    int32_t kx[8], ky[8], kz[8], ku[8], kv[8];
    int32_t sx[8], sy[8], depth[8], uow[8], vow[8], invw[8];
    int32_t i, n = 0, fog = 0, span;
    int32_t min_sx, max_sx, min_sy, max_sy;
    uint8_t texture = material_texture(material, f);
    uint8_t flags = SHADER_FOG;
    uint8_t alpha_ref = 96;
    uint8_t light = face_light_level(f, material, shadowed);

    (void)color;
    if (material == M_LEAF)
        flags |= SHADER_ALPHA_TEST;
    if (material == M_WATER || material == M_GLASS)
        flags |= SHADER_ALPHA_BLEND;

    span = VIEW_RADIUS * VIEW_RADIUS - FOG_START2;
    if (dist2 > FOG_START2 && span > 0) {
        fog = dist2 - FOG_START2;
        if (fog > span) fog = span;
        fog = (fog * 176) / span;
    }

    block_face_quad(x, y, z, f, quad);

    for (i = 0; i < 4; ++i)
        to_camera(quad[i].x, quad[i].y, quad[i].z,
                  &cx[i], &cy[i], &cz[i]);

    for (i = 0; i < 4; ++i) {
        int32_t j = (i + 1) & 3;
        int32_t in_i = cz[i] >= NEAR_Z;
        int32_t in_j = cz[j] >= NEAR_Z;

        if (in_i) {
            kx[n] = cx[i]; ky[n] = cy[i]; kz[n] = cz[i];
            ku[n] = uvx[i]; kv[n] = uvy[i]; ++n;
        }
        if (in_i != in_j) {
            int32_t dz = cz[j] - cz[i];
            int32_t num = NEAR_Z - cz[i];
            kx[n] = cx[i] + sdiv32((cx[j] - cx[i]) * num, dz);
            ky[n] = cy[i] + sdiv32((cy[j] - cy[i]) * num, dz);
            kz[n] = NEAR_Z;
            ku[n] = uvx[i] + sdiv32((uvx[j] - uvx[i]) * num, dz);
            kv[n] = uvy[i] + sdiv32((uvy[j] - uvy[i]) * num, dz);
            ++n;
        }
    }
    if (n < 3)
        return;

    for (i = 0; i < n; ++i) {
        int32_t d;

        sx[i] = 320 + project_divide(kx[i] * FOCAL, kz[i]);
        sy[i] = 240 - project_divide(ky[i] * FOCAL, kz[i]);
        if (sx[i] < -6000) sx[i] = -6000;
        if (sx[i] > 6000) sx[i] = 6000;
        if (sy[i] < -6000) sy[i] = -6000;
        if (sy[i] > 6000) sy[i] = 6000;

        d = kz[i] * 5;
        if (d < 8) d = 8;
        if (d > 0x7ffe) d = 0x7ffe;
        depth[i] = d << 16;
        /* The ratio, not the absolute reciprocal scale, determines UV. */
        invw[i] = (int32_t)udiv32(1u << 20, (uint32_t)kz[i]);
        if (invw[i] < 1) invw[i] = 1;
        uow[i] = (ku[i] * invw[i]) >> 8;
        vow[i] = (kv[i] * invw[i]) >> 8;
    }

    min_sx = max_sx = sx[0];
    min_sy = max_sy = sy[0];
    for (i = 1; i < n; ++i) {
        if (sx[i] < min_sx) min_sx = sx[i];
        if (sx[i] > max_sx) max_sx = sx[i];
        if (sy[i] < min_sy) min_sy = sy[i];
        if (sy[i] > max_sy) max_sy = sy[i];
    }
    if (max_sx < 0 || min_sx >= SCREEN_W ||
        max_sy < 0 || min_sy >= SCREEN_H)
        return;

    for (i = 2; i < n; ++i)
        list_tex_tri(sx, sy, depth, uow, vow, invw,
                     0, i - 1, i, texture, flags, alpha_ref,
                     light, (uint8_t)fog);
}

static void render_world(void)
{
    int32_t pcx = px >> 8, pcz = pz >> 8;
    int32_t cx, cz;

    for (cz = 0; cz < CHUNKS_Z; ++cz)
        for (cx = 0; cx < CHUNKS_X; ++cx) {
            int32_t center_x = cx * CHUNK_SIZE + CHUNK_SIZE / 2;
            int32_t center_z = cz * CHUNK_SIZE + CHUNK_SIZE / 2;
            int32_t cdx = center_x - pcx;
            int32_t cdz = center_z - pcz;
            int32_t cqx = (center_x << 8) - eye_x;
            int32_t cqz = (center_z << 8) - eye_z;
            int32_t crx =
                (cqx * cos_yaw - cqz * sin_yaw) >> 14;
            int32_t crz =
                (cqx * sin_yaw + cqz * cos_yaw) >> 14;
            int32_t abs_crx = crx < 0 ? -crx : crx;
            uint32_t chunk = (uint32_t)(cz * CHUNKS_X + cx);
            uint32_t i;

            if (cdx * cdx + cdz * cdz >
                (VIEW_RADIUS + CHUNK_SIZE) *
                (VIEW_RADIUS + CHUNK_SIZE))
                continue;
            /*
             * Conservative chunk-level frustum test.  For a 4x4 chunk the
             * 2304-Q8 margin covers its rotated half-diagonal plus the
             * per-face margin below.
             */
            if (crz < -(CHUNK_SIZE << 8) ||
                abs_crx > crz + 2304)
                continue;
            for (i = chunk_face_start[chunk];
                 i < chunk_face_start[chunk + 1]; ++i) {
                const cached_face_t *face = &cached_faces[i];
                int32_t x = face->x, y = face->y, z = face->z;
                int32_t ddx = x - pcx, ddz = z - pcz;
                int32_t dist2 = ddx * ddx + ddz * ddz;
                int32_t qx = (x << 8) + 128 - eye_x;
                int32_t qz = (z << 8) + 128 - eye_z;
                int32_t rx = (qx * cos_yaw - qz * sin_yaw) >> 14;
                int32_t rz = (qx * sin_yaw + qz * cos_yaw) >> 14;
                int32_t abs_rx = rx < 0 ? -rx : rx;

                if (dist2 > VIEW_RADIUS * VIEW_RADIUS ||
                    rz < -384 || abs_rx > rz + 768 ||
                    !face_visible(x, y, z, face->face))
                    continue;
                emit_textured_face(x, y, z, face->face, face->material,
                                   face_color[face->material][face->face],
                                   dist2, face->shadowed);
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

/* Square sun and drifting flat clouds.  All of it sits
 * at far depth so the world always wins the Z test. */
static void render_sky(void)
{
    int32_t horizon = horizon_row();
    int32_t sun_delta, sun_x, sun_y;
    int32_t cx0, cz0, cx, cz, drift_q8, cell_shift;
    v3 quad[4];

    /* Sun: fixed azimuth at yaw 32, elevation ~35 degrees. */
    sun_delta = (32 - yaw) & 255;
    if (sun_delta > 127)
        sun_delta -= 256;
    if (sun_delta > -50 && sun_delta < 50) {
        sun_x = 320 + sun_delta * 11;
        sun_y = horizon - 260;
        list_rect(sun_x - 27, sun_y - 27, sun_x + 27, sun_y + 27,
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
    int32_t i, u, v;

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

    /* Ten food icons on the right, mirroring the survival HUD balance. */
    for (i = 0; i < 10; ++i) {
        int32_t fx = 482 - i * 18;

        list_rect(fx + 2, 408, fx + 7, 412, 2, 0x39e7);
        list_rect(fx + 8, 411, fx + 14, 417, 2, 0x8a24);
        list_rect(fx + 5, 416, fx + 12, 421, 2, 0xb326);
        list_rect(fx + 3, 420, fx + 7, 423, 2, 0xef7d);
        list_rect(fx + 9, 410, fx + 12, 413, 1, 0xe4a7);
    }

    /* Experience bar and 9-slot textured hotbar. */
    list_rect(157, 426, 482, 429, 4, 0x0841);
    list_rect(160, 427, 316 + (int32_t)(frame & 31u), 428, 3, 0x7fe0);
    for (i = 0; i < HOTBAR_LEN; ++i) {
        int32_t bx = 140 + i * 40;
        uint16_t border = (i == hotbar_sel) ? 0xffff : 0x39e7;
        uint8_t material = hotbar_item[i];

        list_rect(bx, 432, bx + 39, 475, 4, border);
        list_rect(bx + 3, 435, bx + 36, 472, 3, 0x1082);
        for (v = 0; v < 4; ++v)
            for (u = 0; u < 4; ++u) {
                uint32_t seed = hash2(i * 19 + u, v * 23);
                uint16_t c = material_texel(material, 0,
                    face_color[material][0], u, v, 4, seed);
                list_rect(bx + 7 + u * 7, 440 + v * 7,
                          bx + 13 + u * 7, 446 + v * 7, 2, c);
            }
    }

    /* First-person right arm: compact sleeve, skin top and shaded side,
     * matching the familiar lower-right survival-game silhouette. */
    list_tri(577, 398, 639, 418, 639, 479, 2, 0x2c8fu);
    list_tri(577, 398, 639, 479, 600, 479, 2, 0x246du);
    list_tri(526, 397, 600, 421, 600, 479, 1, 0xddabu);
    list_tri(526, 397, 600, 479, 548, 466, 1, 0xbcc7u);
    list_rect(532, 405, 545, 414, 0, 0xf6cbu);
    list_rect(554, 421, 565, 430, 0, 0xcce9u);
}

/* ------------------------------------------------------------------ */
/* Frame build and tiled submission                                   */
/* ------------------------------------------------------------------ */

static void build_frame(void)
{
    int32_t tile;
#ifndef HOST_PREVIEW
    uint32_t c0, c1, c2, c3, c4, c5;
#endif
    tri_count = 0;
    tex_tri_count = 0;
    for (tile = 0; tile < TILE_COUNT; ++tile) {
        tile_flat_count[tile] = 0;
        tile_tex_count[tile] = 0;
    }
#ifndef HOST_PREVIEW
    c0 = frame_timer_cycles();
#endif
    update_camera();
#ifndef HOST_PREVIEW
    c1 = frame_timer_cycles();
#endif
    render_sky();
#ifndef HOST_PREVIEW
    c2 = frame_timer_cycles();
#endif
    render_world();
#ifndef HOST_PREVIEW
    c3 = frame_timer_cycles();
#endif
    render_selection();
#ifndef HOST_PREVIEW
    c4 = frame_timer_cycles();
#endif
    render_hud();
#ifndef HOST_PREVIEW
    c5 = frame_timer_cycles();
    build_breakdown[0] = c1 - c0;
    build_breakdown[1] = c2 - c1;
    build_breakdown[2] = c3 - c2;
    build_breakdown[3] = c4 - c3;
    build_breakdown[4] = c5 - c4;
#endif
}

static void submit_tiles(uint32_t fb_addr)
{
    int32_t ty, tx, i;

    for (ty = 0; ty < TILE_ROWS; ++ty)
        for (tx = 0; tx < TILE_COLS; ++tx) {
            int32_t ox = tx * TILE_W, oy = ty * TILE_H;
            int32_t tile = ty * TILE_COLS + tx;
            int32_t shader_valid = 0;
            uint32_t shader_key0 = 0, shader_key1 = 0, shader_key2 = 0;

            emit_clear(sky_row_color(oy + TILE_H / 2));
            for (i = 0; i < tile_flat_count[tile]; ++i) {
                const tri_t *t =
                    &tris[tile_flat_indices[tile][i]];
                emit_ring_tri(t->x0 - ox, t->y0 - oy,
                              t->x1 - ox, t->y1 - oy,
                              t->x2 - ox, t->y2 - oy,
                              t->depth, t->color);
            }
            for (i = 0; i < tile_tex_count[tile]; ++i) {
                const tex_tri_t *t =
                    &tex_tris[tile_tex_indices[tile][i]];
                int32_t tile_light;

                tile_light = t->base_light +
                    ((ox * t->light_dx + oy * t->light_dy) >> 8);
                if (tile_light < 0) tile_light = 0;
                if (tile_light > 255) tile_light = 255;
                {
                    uint32_t key0 = (uint32_t)t->texture |
                        ((uint32_t)t->flags << 8) |
                        ((uint32_t)t->alpha_ref << 16) |
                        ((uint32_t)tile_light << 24);
                    uint32_t key1 = (uint32_t)t->fog_color |
                        ((uint32_t)t->fog_amount << 16);
                    uint32_t key2 = (uint16_t)t->light_dx |
                        ((uint32_t)(uint16_t)t->light_dy << 16);

                    if (!shader_valid || key0 != shader_key0 ||
                        key1 != shader_key1 || key2 != shader_key2) {
                        emit_shader_state(t->texture, t->flags,
                                          t->alpha_ref,
                                          (uint8_t)tile_light,
                                          t->fog_color, t->fog_amount,
                                          t->light_dx, t->light_dy);
                        shader_valid = 1;
                        shader_key0 = key0;
                        shader_key1 = key1;
                        shader_key2 = key2;
                    }
                }
                emit_ring_tex_tri(t, ox, oy);
            }
            emit_flush(fb_addr + (uint32_t)(oy * FB_STRIDE + ox * 2),
                       FB_STRIDE);
            /*
             * A published tile must end on a 64-byte boundary.  This keeps
             * CPU writes for the following tile out of every cache line the
             * FPGA consumer is allowed to read.  The DSB then makes the
             * completed batch globally visible before its tail is exposed.
             */
#ifndef HOST_PREVIEW
            align_published_tail();
            dsb();
            csr[REG_RING_TAIL] = tail;
            csr[REG_DOORBELL] = 1;
#endif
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
    rebuild_face_cache();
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
    rebuild_face_cache();
}

static void update_game(uint32_t in)
{
#ifndef HOST_PREVIEW
    volatile uint32_t *const input_inject =
        (volatile uint32_t *)(uintptr_t)0x03feb000u;

    if (input_inject[0] == 0x4a4e5049u) { /* "IPNJ" */
        in |= input_inject[1] & 0x0fu;
        if (input_inject[2] == 0x45534331u) { /* "ESC1" */
            input_inject[2] = 0u;
            exit_requested = 1;
        }
    }
#endif
    uint32_t pressed = in & ~prev_input;
    uint32_t raw = in & 0x0fu;
    uint32_t usb_keys = 0;
    uint32_t usb_pressed = 0;
    uint32_t usb_mouse_buttons = 0;
    uint32_t usb_mouse_pressed = 0;
    static uint32_t prev_usb_keys;
    static uint32_t prev_usb_mouse_buttons;
    int32_t speed = WALK_SPEED;
    int32_t mx = 0, mz = 0;
#ifndef HOST_PREVIEW
    int mouse_dx, mouse_dy, mouse_wheel;
    uint32_t mouse_buttons;
    usb_hid_poll();
    usb_keys = usb_hid_key_mask();
    usb_pressed = usb_keys & ~prev_usb_keys;
    usb_hid_take_mouse(&mouse_dx, &mouse_dy, &mouse_wheel, &mouse_buttons);
    usb_mouse_buttons = mouse_buttons;
    usb_mouse_pressed = mouse_buttons & ~prev_usb_mouse_buttons;
    yaw = (yaw + mouse_dx / 2) & 255;
    pitch -= mouse_dy / 3;
    if (mouse_wheel) {
        hotbar_sel = (hotbar_sel + (mouse_wheel < 0 ? 1 :
                      HOTBAR_LEN - 1)) % HOTBAR_LEN;
    }
#endif

    {
        int slot;
        for (slot = 0; slot < HOTBAR_LEN && slot < 9; ++slot)
            if (usb_pressed & (USB_KEY_SLOT1 << slot))
                hotbar_sel = slot;
    }
    if ((usb_mouse_pressed & 4u) && sel_valid) {
        uint8_t selected_material = world[widx(sel_x, sel_y, sel_z)];
        int slot;
        for (slot = 0; slot < HOTBAR_LEN; ++slot)
            if (hotbar_item[slot] == selected_material)
                hotbar_sel = slot;
    }

    if (raw == CHORD_EXIT || (usb_keys & USB_KEY_ESCAPE)) {
        if (++exit_held >= EXIT_HOLD_FRAMES)
            exit_requested = 1;
    } else {
        exit_held = 0;
    }
#ifndef HOST_PREVIEW
    if (*(volatile uint32_t *)(uintptr_t)0x03feb010u == 0x45584954u)
        exit_requested = 1;
#endif

    /* Exact two-button chords add the missing first-person actions without
     * sacrificing the responsive one-button movement controls. */
    if (raw == CHORD_LOOK_UP)
        pitch += 2;
    else if (raw == CHORD_LOOK_DOWN)
        pitch -= 2;
    if (pitch > PITCH_MAX) pitch = PITCH_MAX;
    if (pitch < -PITCH_MAX) pitch = -PITCH_MAX;
    if (raw == CHORD_NEXT_BLOCK && (pressed & 0x0fu))
        hotbar_sel = (hotbar_sel + 1) % HOTBAR_LEN;
    if (raw == CHORD_JUMP && (pressed & 0x0fu) && grounded)
        vy = JUMP_SPEED;
    if ((usb_pressed & USB_KEY_JUMP) && grounded)
        vy = JUMP_SPEED;

    /* Look and walk only for unchorded physical buttons. */
    if (raw == IN_TURN_LEFT)  yaw -= TURN_SPEED;
    if (raw == IN_TURN_RIGHT) yaw += TURN_SPEED;
    if (usb_keys & USB_KEY_LEFT)  yaw -= TURN_SPEED;
    if (usb_keys & USB_KEY_RIGHT) yaw += TURN_SPEED;
    yaw &= 255;

    /* Walk in the yaw plane. */
    if (raw == IN_FORWARD || (usb_keys & USB_KEY_UP)) {
        mx += sin_q14(yaw);
        mz += cos_q14(yaw);
    }
    if (raw == IN_BACKWARD || (usb_keys & USB_KEY_DOWN)) {
        mx -= sin_q14(yaw);
        mz -= cos_q14(yaw);
    }
    if (usb_keys & USB_KEY_STRAFE_L) {
        mx -= cos_q14(yaw);
        mz += sin_q14(yaw);
    }
    if (usb_keys & USB_KEY_STRAFE_R) {
        mx += cos_q14(yaw);
        mz -= sin_q14(yaw);
    }
    if (usb_keys & USB_KEY_SPRINT)
        speed += WALK_SPEED / 2;
    if (usb_keys & USB_KEY_CROUCH)
        speed /= 2;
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
    if (raw == CHORD_BREAK || (usb_keys & USB_KEY_FIRE) ||
        (usb_mouse_buttons & 1u)) {
        if ((pressed & 0x0fu) || (usb_pressed & USB_KEY_FIRE) ||
            (usb_mouse_pressed & 1u) ||
            ++break_held >= ACT_REPEAT) {
            try_break();
            break_held = 0;
        }
    } else {
        break_held = ACT_REPEAT;
    }
    if (raw == CHORD_PLACE || (usb_mouse_buttons & 2u)) {
        if ((pressed & 0x0fu) || (usb_mouse_pressed & 2u) ||
            ++place_held >= ACT_REPEAT) {
            try_place();
            place_held = 0;
        }
    } else {
        place_held = ACT_REPEAT;
    }

    prev_input = in;
    prev_usb_keys = usb_keys;
    prev_usb_mouse_buttons = usb_mouse_buttons;
}

static void spawn_player(void)
{
    int32_t sx = 32, sz = 32;
    int32_t h;

    /* Natural survival spawn in a small clearing. */
    for (h = WY - 2; h > 0; --h)
        if (solid_at(sx, h, sz))
            break;
    px = (sx << 8) + 128;
    pz = (sz << 8) + 128;
    py = (h + 1) << 8;
    vx = vy = vz = 0;
    yaw = 28;
    pitch = -3;
    grounded = 1;
    bob_phase = 0;
    hotbar_sel = 0;
    prev_input = 0;
    break_held = ACT_REPEAT;
    place_held = ACT_REPEAT;
    exit_held = 0;
    exit_requested = 0;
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

static __attribute__((noreturn)) void return_to_console(void)
{
    void (*entry)(void) = (void (*)(void))(uintptr_t)0x06000000u;
    uint32_t zero = 0;

    wait_gpu_idle();
    *(volatile uint32_t *)(uintptr_t)0x03feb010u = 0;
    mailbox[0] = 0x47435331u; /* GCS1: hand control back to console */
    dsb();
    __asm__ volatile(
        "mcr p15, 0, %0, c7, c5, 0\n"
        "mcr p15, 0, %0, c7, c5, 6\n"
        :: "r"(zero) : "memory");
    dsb();
    isb();
    entry();
    for (;;) {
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
    uint32_t pending_back = 1;
    uint32_t last_underruns;
    uint32_t runtime_fault = 0;
    int32_t scanout_armed = 0;

    enable_cached_identity_map();
    (void)usb_hid_init();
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
    rebuild_face_cache();
    spawn_player();

    /*
     * Prime one pending frame.  Thereafter the ARM builds frame N+1 while
     * the PL rasterizes frame N.  The old front buffer is not reused until
     * present_buffer observes the vblank at which scanout latched the new
     * front address, so two DDR framebuffers are sufficient.
     */
    update_game(csr[REG_INPUT_STATE]);
    build_frame();
    submit_tiles(fb[pending_back]);
    dsb();
    csr[REG_RING_TAIL] = tail;
    csr[REG_DOORBELL] = 1;

    for (;;) {
        uint32_t c0, c1, c2, c3, c4;
        uint32_t frame_tail;

        c0 = frame_timer_cycles();
        update_game(csr[REG_INPUT_STATE]);
        if (exit_requested) {
            wait_gpu_idle();
            return_to_console();
        }
        build_frame();
        c1 = frame_timer_cycles();
        wait_gpu_idle();
        c2 = frame_timer_cycles();
        if (!present_buffer(fb[pending_back], &scanout_armed)) {
            runtime_fault = csr[REG_FAULT] != 0 ? csr[REG_FAULT]
                                                : 0xe0040001u;
            mailbox[2] = runtime_fault;
            continue;
        }
        c3 = frame_timer_cycles();

        /* vblank has retired the former front buffer; it is now the next
         * safe render target. */
        pending_back ^= 1u;
        frame_tail = tail;
        submit_tiles(fb[pending_back]);
        c4 = frame_timer_cycles();
        dsb();
        csr[REG_RING_TAIL] = tail;
        csr[REG_DOORBELL] = 1;

        mailbox[1] = ++frame;
        profile[1] = frame;
        profile[2] = (uint32_t)tri_count;
        profile[3] = (tail - frame_tail) & (RING_BYTES - 1u);
        profile[4] = c1 - c0; /* update + camera + scene build */
        profile[5] = c4 - c3; /* tile binning + uncached ring writes */
        profile[6] = c2 - c1; /* residual wait after overlapped PL work */
        profile[7] = c3 - c2; /* vblank presentation wait */
        profile[8] = build_breakdown[0];  /* camera */
        profile[9] = build_breakdown[1];  /* sky */
        profile[10] = build_breakdown[2]; /* world */
        profile[11] = build_breakdown[3]; /* selection */
        profile[12] = build_breakdown[4]; /* HUD */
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
    int32_t x0, yaw0, pitch0, slot0, t;

    init_world();
    init_materials();
    rebuild_face_cache();

    spawn_player(); x0 = px; update_game(IN_FORWARD);
    if (px <= x0) return 10;
    spawn_player(); x0 = px; update_game(IN_BACKWARD);
    if (px >= x0) return 11;
    spawn_player(); yaw0 = yaw; update_game(IN_TURN_LEFT);
    if (yaw >= yaw0) return 14;
    spawn_player(); yaw0 = yaw; update_game(IN_TURN_RIGHT);
    if (yaw <= yaw0) return 15;
    spawn_player(); pitch0 = pitch; update_game(CHORD_LOOK_UP);
    if (pitch <= pitch0) return 16;
    spawn_player(); pitch0 = pitch; update_game(CHORD_LOOK_DOWN);
    if (pitch >= pitch0) return 17;
    spawn_player(); slot0 = hotbar_sel; update_game(CHORD_NEXT_BLOCK);
    if (hotbar_sel == slot0) return 18;
    spawn_player(); update_game(CHORD_JUMP);
    if (vy <= 0) return 19;
    spawn_player();
    for (t = 0; t < EXIT_HOLD_FRAMES; ++t)
        update_game(CHORD_EXIT);
    if (!exit_requested) return 20;

    fprintf(stderr, "STAGE1_CONTROL_SELFTEST_PASS "
                    "buttons=4 chords=7 fov_h_deg=90\n");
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
    rebuild_face_cache();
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
            "sel valid=%d block=(%d,%d,%d) face=%d hotbar=%d "
            "flat_tris=%d textured_tris=%d cached_faces=%u "
            "command_bytes=%u\n",
            (int)sel_valid, (int)sel_x, (int)sel_y, (int)sel_z,
            (int)sel_face, (int)hotbar_sel, (int)tri_count,
            (int)tex_tri_count, cached_face_count, tail);
    return 0;
}
#endif
