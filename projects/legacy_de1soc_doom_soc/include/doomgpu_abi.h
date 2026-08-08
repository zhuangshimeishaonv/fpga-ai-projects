#ifndef DOOMGPU_ABI_H
#define DOOMGPU_ABI_H

#ifdef __KERNEL__
#include <linux/types.h>
typedef __u16 doomgpu_u16;
typedef __u32 doomgpu_u32;
typedef __s32 doomgpu_s32;
#else
#include <stdint.h>
typedef uint16_t doomgpu_u16;
typedef uint32_t doomgpu_u32;
typedef int32_t  doomgpu_s32;
#endif

#define DOOMGPU_DEVICE_ID          0x44475055u /* "DGPU" */
#define DOOMGPU_ABI_VERSION        0x00010000u
#define DOOMGPU_COMMAND_BYTES      64u
#define DOOMGPU_COMMAND_WORDS      16u
#define DOOMGPU_FRAME_WIDTH        320u
#define DOOMGPU_FRAME_HEIGHT       200u
#define DOOMGPU_FRAME_BYTES        (DOOMGPU_FRAME_WIDTH * DOOMGPU_FRAME_HEIGHT)

/* opcode_flags word layout. The enum values below are unshifted flags. */
#define DOOMGPU_CMD_OPCODE_MASK       0x000000ffu
#define DOOMGPU_CMD_FLAGS_SHIFT       8u
#define DOOMGPU_CMD_FLAGS_MASK        0x0000ff00u
#define DOOMGPU_CMD_RESERVED_MASK     0xffff0000u

enum doomgpu_opcode {
    DOOMGPU_OP_NOP                    = 0x00,
    DOOMGPU_OP_CLEAR                  = 0x01,
    DOOMGPU_OP_FILL_RECT              = 0x02,
    DOOMGPU_OP_COPY_RECT              = 0x03,
    DOOMGPU_OP_DRAW_COLUMN            = 0x04,
    DOOMGPU_OP_DRAW_COLUMN_TRANSLATED = 0x05,
    DOOMGPU_OP_DRAW_COLUMN_FUZZ       = 0x06,
    DOOMGPU_OP_DRAW_SPAN              = 0x07,
    DOOMGPU_OP_SET_PALETTE            = 0x08,
    DOOMGPU_OP_FENCE                  = 0x09,
    DOOMGPU_OP_END_FRAME              = 0x0a
};

enum doomgpu_command_flags {
    DOOMGPU_CMD_FLAG_DST_BACK_BUFFER  = 1u << 0,
    DOOMGPU_CMD_FLAG_TRANSPARENT_ZERO = 1u << 1,
    DOOMGPU_CMD_FLAG_IRQ_ON_COMPLETE  = 1u << 2
};

#define DOOMGPU_CMD_KNOWN_FLAGS \
    (DOOMGPU_CMD_FLAG_DST_BACK_BUFFER | \
     DOOMGPU_CMD_FLAG_TRANSPARENT_ZERO | \
     DOOMGPU_CMD_FLAG_IRQ_ON_COMPLETE)

#define DOOMGPU_CMD_FLAGS_NOP \
    (DOOMGPU_CMD_FLAG_IRQ_ON_COMPLETE)
#define DOOMGPU_CMD_FLAGS_CLEAR \
    (DOOMGPU_CMD_FLAG_DST_BACK_BUFFER | \
     DOOMGPU_CMD_FLAG_IRQ_ON_COMPLETE)
#define DOOMGPU_CMD_FLAGS_FILL_RECT DOOMGPU_CMD_FLAGS_CLEAR
#define DOOMGPU_CMD_FLAGS_COPY_RECT DOOMGPU_CMD_FLAGS_CLEAR
#define DOOMGPU_CMD_FLAGS_DRAW_COLUMN DOOMGPU_CMD_KNOWN_FLAGS
#define DOOMGPU_CMD_FLAGS_DRAW_COLUMN_TRANSLATED DOOMGPU_CMD_KNOWN_FLAGS
#define DOOMGPU_CMD_FLAGS_DRAW_COLUMN_FUZZ \
    (DOOMGPU_CMD_FLAG_DST_BACK_BUFFER | \
     DOOMGPU_CMD_FLAG_IRQ_ON_COMPLETE)
#define DOOMGPU_CMD_FLAGS_DRAW_SPAN DOOMGPU_CMD_KNOWN_FLAGS
#define DOOMGPU_CMD_FLAGS_FENCE \
    (DOOMGPU_CMD_FLAG_IRQ_ON_COMPLETE)

/* Bit i identifies command word i as meaningful for the opcode. */
#define DOOMGPU_USED_WORDS_COPY_RECT              0x00fbu
#define DOOMGPU_USED_WORDS_DRAW_COLUMN            0x5abbu
#define DOOMGPU_USED_WORDS_DRAW_COLUMN_TRANSLATED 0x7abbu
#define DOOMGPU_USED_WORDS_DRAW_COLUMN_FUZZ       0x103bu
#define DOOMGPU_USED_WORDS_DRAW_SPAN              0x5fbbu

#define DOOMGPU_LUT_BYTES             256u
#define DOOMGPU_LUT_ALIGNMENT         256u
#define DOOMGPU_FLAT_BYTES            4096u
#define DOOMGPU_FLAT_ALIGNMENT        64u
#define DOOMGPU_FUZZ_PERIOD           50u
#define DOOMGPU_SPAN_MODE_FIXED_16_16 0u
#define DOOMGPU_SPAN_MODE_PACKED_6_10 1u

enum doomgpu_error {
    DOOMGPU_ERR_NONE          = 0x00,
    DOOMGPU_ERR_BAD_OPCODE    = 0x01,
    DOOMGPU_ERR_BAD_RESERVED  = 0x02,
    DOOMGPU_ERR_BAD_DIMENSION = 0x03,
    DOOMGPU_ERR_DMA_BOUNDS    = 0x04,
    DOOMGPU_ERR_RING_STATE    = 0x05,
    DOOMGPU_ERR_UNDERFLOW     = 0x06,
    DOOMGPU_ERR_BAD_FLAGS     = 0x07
};

/*
 * All pointers are byte offsets inside the privileged DMA arena. Coordinates
 * are unsigned 16-bit values packed as x in the low half and y in the high
 * half. Fixed-point texture values are signed 16.16. Every field that an
 * opcode does not assign below MUST be zero; otherwise the command completes
 * with DOOMGPU_ERR_BAD_RESERVED and the engine enters HALTED state.
 *
 * Common completion rule:
 *   fence_id is copied to COMPLETED_FENCE when the command completes. Setting
 *   IRQ_ON_COMPLETE additionally raises DOOMGPU_IRQ_FENCE. An unsupported
 *   known flag, or any undefined flag bit, produces DOOMGPU_ERR_BAD_FLAGS.
 *
 * Exact contract for the currently implemented commands:
 *
 * NOP:
 *   Allowed flags: DOOMGPU_CMD_FLAGS_NOP. fence_id is meaningful. Words
 *   dst_offset through reserved are zero. It has no rendering side effect.
 *
 * CLEAR:
 *   Allowed flags: DOOMGPU_CMD_FLAGS_CLEAR. DST_BACK_BUFFER selects the
 *   programmed BACK_OFFSET; otherwise FRONT_OFFSET is selected. aux0[7:0]
 *   is the palette index and aux0[31:8] is zero. fence_id is meaningful; all
 *   other words are zero. Exactly FRAME_WIDTH*FRAME_HEIGHT pixels are written.
 *
 * FILL_RECT:
 *   Allowed flags: DOOMGPU_CMD_FLAGS_FILL_RECT. Destination selection is the
 *   same as CLEAR. xy={y,x}, wh={height,width}, and aux0[7:0] is the palette
 *   index. width and height are nonzero and x/y must start inside the frame;
 *   the right and bottom edges are clipped to the frame. fence_id is
 *   meaningful; dst_offset, src_offset, src_xy, src_stride, u/v values,
 *   aux1, aux2, reserved, and aux0[31:8] are zero.
 *
 * COPY_RECT:
 *   Allowed flags: DOOMGPU_CMD_FLAGS_COPY_RECT. Destination selection is the
 *   same as CLEAR. src_offset is an arena-relative image base, src_xy is its
 *   source origin, and src_stride is its row stride in bytes. xy is the
 *   destination origin and wh={height,width}; the right and bottom edges are
 *   clipped to the fixed 320x200 frame. Source coordinates advance by the
 *   same clipped extent and every accessed source byte must be in the arena.
 *   Source and selected destination ranges must not overlap. dst_offset,
 *   u/v values, aux0..aux2, and reserved are zero.
 *
 * DRAW_COLUMN:
 *   Allowed flags: DOOMGPU_CMD_FLAGS_DRAW_COLUMN. src_offset is the byte at
 *   texture coordinate zero; xy={y0,x}; wh={height,1}; src_stride is one;
 *   v_start/v_step are signed 16.16; aux0 is a 256-byte-aligned colormap;
 *   aux2[15:0] is texture height H and aux2[31:16] is zero. u_start/u_step,
 *   dst_offset, src_xy, aux1 and reserved are zero. height is nonzero and the
 *   start is in frame; only the bottom is clipped. For pixel i, q is the
 *   arithmetic floor of wrap32(v_start+i*v_step)/65536. H>0 selects
 *   floor_mod(q,H); H=0 uses signed src_offset+q without wrapping. The raw
 *   texel is tested for transparent zero before colormap lookup.
 *
 * DRAW_COLUMN_TRANSLATED:
 *   Same as DRAW_COLUMN, with aux1 naming a second 256-byte-aligned translation
 *   table. Nontransparent output is colormap[translation[raw]]. Transparency
 *   is tested on raw before translation.
 *
 * DRAW_COLUMN_FUZZ:
 *   Allowed flags: DOOMGPU_CMD_FLAGS_DRAW_COLUMN_FUZZ; transparent zero is
 *   invalid. src_offset names a 256-byte-aligned fuzz colormap; xy={y0,x};
 *   wh={height,1}; aux0[5:0] is start_fuzzpos (<50), aux0[31:6] is zero; all
 *   other words are zero. Rendering intersects the requested y range with
 *   [1,198], processes top-to-bottom, and uses the fixed 50-entry Doom fuzz
 *   direction ROM. Each pixel reads the selected framebuffer at y+direction,
 *   maps through the fuzz colormap, then writes y. RAW ordering is strict.
 *
 * DRAW_SPAN:
 *   Allowed flags: DOOMGPU_CMD_FLAGS_DRAW_SPAN. src_offset names a 4096-byte,
 *   64-byte-aligned flat; xy={y,x0}; wh={1,width}; src_stride is 64;
 *   u/v start and step are raw signed 16.16; aux0 is a 256-byte-aligned
 *   colormap; aux2 is exactly DOOMGPU_SPAN_MODE_FIXED_16_16 or
 *   DOOMGPU_SPAN_MODE_PACKED_6_10. dst_offset, src_xy, aux1 and reserved are
 *   zero. Width is nonzero; only the right edge is clipped. Fixed mode samples
 *   ((v>>16)&63)*64+((u>>16)&63). Packed mode performs Chocolate Doom's full
 *   32-bit packed 6.10 addition, including carry from the low halfword.
 *
 * All table, texture, flat, neighbor and destination ranges are arena-relative
 * and must pass overflow/alignment/bounds validation before any statically
 * predictable write. Failure produces DOOMGPU_ERR_DMA_BOUNDS. For every four
 * Doom texture opcodes, completion_pixels counts only committed framebuffer
 * writes; transparent skips do not count.
 *
 * FENCE:
 *   Allowed flags: DOOMGPU_CMD_FLAGS_FENCE. It completes only after every
 *   older command is globally visible to scanout. fence_id is meaningful;
 *   all remaining words are zero.
 */
struct doomgpu_command {
    doomgpu_u32 opcode_flags; /* [7:0] opcode, [15:8] flags, [31:16] zero */
    doomgpu_u32 fence_id;
    doomgpu_u32 dst_offset;
    doomgpu_u32 src_offset;
    doomgpu_u32 xy;
    doomgpu_u32 wh;
    doomgpu_u32 src_xy;
    doomgpu_u32 src_stride;
    doomgpu_s32 u_start;
    doomgpu_s32 v_start;
    doomgpu_s32 u_step;
    doomgpu_s32 v_step;
    doomgpu_u32 aux0;
    doomgpu_u32 aux1;
    doomgpu_u32 aux2;
    doomgpu_u32 reserved;
};

/* Works in pre-C11 kernel builds as well as C11/C++ userspace. */
typedef char doomgpu_command_must_be_64_bytes[
    sizeof(struct doomgpu_command) == DOOMGPU_COMMAND_BYTES ? 1 : -1];

static inline doomgpu_u32 doomgpu_pack_opcode_flags(
    enum doomgpu_opcode opcode, doomgpu_u32 flags)
{
    return ((doomgpu_u32)opcode & DOOMGPU_CMD_OPCODE_MASK) |
           ((flags << DOOMGPU_CMD_FLAGS_SHIFT) & DOOMGPU_CMD_FLAGS_MASK);
}

static inline doomgpu_u32 doomgpu_pack_xy(doomgpu_u16 x, doomgpu_u16 y)
{
    return (doomgpu_u32)x | ((doomgpu_u32)y << 16);
}

static inline doomgpu_u32 doomgpu_pack_wh(
    doomgpu_u16 width, doomgpu_u16 height)
{
    return (doomgpu_u32)width | ((doomgpu_u32)height << 16);
}

/* CSR byte offsets in the 4 KiB lightweight-bridge window. */
enum doomgpu_register {
    DOOMGPU_REG_ID              = 0x000,
    DOOMGPU_REG_VERSION         = 0x004,
    DOOMGPU_REG_FEATURES        = 0x008,
    DOOMGPU_REG_STATUS          = 0x00c,
    DOOMGPU_REG_CONTROL         = 0x010,
    DOOMGPU_REG_IRQ_STATUS      = 0x014,
    DOOMGPU_REG_IRQ_ENABLE      = 0x018,
    DOOMGPU_REG_ERROR           = 0x01c,
    DOOMGPU_REG_ARENA_BASE      = 0x020,
    DOOMGPU_REG_ARENA_SIZE      = 0x024,
    DOOMGPU_REG_RING_OFFSET     = 0x028,
    DOOMGPU_REG_RING_SIZE       = 0x02c,
    DOOMGPU_REG_RING_TAIL       = 0x030,
    DOOMGPU_REG_RING_HEAD       = 0x034,
    DOOMGPU_REG_FRONT_OFFSET    = 0x038,
    DOOMGPU_REG_BACK_OFFSET     = 0x03c,
    DOOMGPU_REG_STRIDE          = 0x040,
    DOOMGPU_REG_SCAN_FORMAT     = 0x044,
    DOOMGPU_REG_VBLANK_COUNT    = 0x048,
    DOOMGPU_REG_UNDERFLOW_COUNT = 0x04c,
    DOOMGPU_REG_COMPLETED_FENCE = 0x050,
    DOOMGPU_REG_COMMAND_COUNT   = 0x054,
    DOOMGPU_REG_PIXEL_COUNT     = 0x058,
    DOOMGPU_REG_BUILD_ID        = 0x05c,
    DOOMGPU_REG_PALETTE_INDEX   = 0x060,
    DOOMGPU_REG_PALETTE_DATA    = 0x064,
    DOOMGPU_REG_DIRECT_CMD      = 0x068
};

enum doomgpu_status_bits {
    DOOMGPU_STATUS_BUSY         = 1u << 0,
    DOOMGPU_STATUS_HALTED       = 1u << 1,
    DOOMGPU_STATUS_FLIP_PENDING = 1u << 2,
    DOOMGPU_STATUS_VBLANK       = 1u << 3
};

/*
 * FEATURES is a capability mask, not a requested mode. Software MUST test the
 * corresponding bit before submitting an optional command or using DMA/IRQ.
 * NOP is mandatory whenever the ABI version is accepted.
 */
enum doomgpu_feature_bits {
    DOOMGPU_FEATURE_COMMAND_RING       = 1u << 0,
    DOOMGPU_FEATURE_CLEAR              = 1u << 1,
    DOOMGPU_FEATURE_FILL_RECT          = 1u << 2,
    DOOMGPU_FEATURE_FENCE              = 1u << 3,
    DOOMGPU_FEATURE_COPY_RECT          = 1u << 4,
    DOOMGPU_FEATURE_DRAW_COLUMN        = 1u << 5,
    DOOMGPU_FEATURE_TRANSLATED_COLUMN  = 1u << 6,
    DOOMGPU_FEATURE_FUZZ_COLUMN        = 1u << 7,
    DOOMGPU_FEATURE_DRAW_SPAN          = 1u << 8,
    DOOMGPU_FEATURE_PALETTE            = 1u << 9,
    DOOMGPU_FEATURE_VBLANK_SWAP        = 1u << 10,
    DOOMGPU_FEATURE_IRQ                = 1u << 11,
    DOOMGPU_FEATURE_DDR_DMA            = 1u << 12,
    DOOMGPU_FEATURE_DIRECT_COMMAND     = 1u << 13
};

/*
 * CONTROL.RUN is a retained level. The other bits are write-one pulses and
 * always read as zero. SOFT_RESET returns the engine to disabled/idle, clears
 * partial commands and errors, and preserves programmed arena/frame offsets.
 * CLEAR_ERROR releases HALTED only after software has corrected the cause.
 * DOORBELL asks an enabled command-ring engine to re-read RING_TAIL.
 * RUN cannot be set while HALTED. CLEAR_ERROR/SOFT_RESET and a subsequent RUN
 * must be separate writes; an atomic RUN|CLEAR_ERROR attempt is rejected and
 * leaves the fail-stop latch set.
 *
 * ARENA_BASE/SIZE, RING_OFFSET/SIZE, FRONT/BACK_OFFSET, STRIDE, and
 * SCAN_FORMAT are writable only while RUN=0 and the engine is idle. RING_TAIL
 * requires one complete 32-bit write. PALETTE_DATA requires all low three byte
 * enables together; it writes the pre-increment PALETTE_INDEX, then increments
 * the index. Partial palette or direct-command writes are rejected.
 */
enum doomgpu_control_bits {
    DOOMGPU_CONTROL_RUN         = 1u << 0,
    DOOMGPU_CONTROL_SOFT_RESET  = 1u << 1,
    DOOMGPU_CONTROL_CLEAR_ERROR = 1u << 2,
    DOOMGPU_CONTROL_DOORBELL    = 1u << 3
};

#define DOOMGPU_CONTROL_LEVEL_MASK (DOOMGPU_CONTROL_RUN)
#define DOOMGPU_CONTROL_PULSE_MASK \
    (DOOMGPU_CONTROL_SOFT_RESET | DOOMGPU_CONTROL_CLEAR_ERROR | \
     DOOMGPU_CONTROL_DOORBELL)

enum doomgpu_irq_bits {
    DOOMGPU_IRQ_FENCE     = 1u << 0,
    DOOMGPU_IRQ_VBLANK    = 1u << 1,
    DOOMGPU_IRQ_ERROR     = 1u << 2,
    DOOMGPU_IRQ_UNDERFLOW = 1u << 3
};

#endif
