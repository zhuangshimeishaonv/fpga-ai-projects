# Bare-metal GPU ABI v2

The Cortex-A9 writes commands into HPS DDR and the FPGA consumes them through
the 128-bit F2SDRAM port. Control/status uses the lightweight HPS-to-FPGA
bridge. VGA output remains native 640 x 480 RGB565.

## Implemented architecture

- 640 x 480 RGB565 front/back buffers in HPS DDR
- 160 x 96 on-chip render tile, stitched as 4 x 5 tiles per frame
- four interleaved color banks and four interleaved Z16 banks
- four candidate pixels evaluated in parallel
- four-stage primitive group pipeline: coordinate products, edge/depth
  resolve, synchronous Z read, conditional write
- four-pixel-per-clock color/depth clear
- two four-pixel groups read per 128-bit DDR flush beat
- triangle, filled rectangle, vertical column and horizontal span commands
- four debounced board pushbuttons; no PS/2 and no switch input

The smaller working tile does not reduce display resolution. It cuts tile
color/depth storage from 320 x 240 to 160 x 96 and releases block RAM for
future texture/palette caches.

## Fixed addresses

| Region | HPS physical address | Purpose |
|---|---:|---|
| PL control aperture | `0xFF200000` | LWH2F GPU registers |
| ARM stage1 | `0x01000000` | bare-metal game/runtime |
| Command ring | `0x02000000` | 16-byte aligned commands |
| Front framebuffer | `0x20000000` | 640 x 480 RGB565 |
| Back framebuffer | `0x20100000` | 640 x 480 RGB565 |

All addresses are physical and little-endian. DDR transactions are 16-byte
aligned.

## Control registers

Offsets are relative to `0xFF200000`.

| Offset | Name | Access | Meaning |
|---:|---|---|---|
| `0x000` | `HW_ID` | R | `0x56475832` (`VGX2`) |
| `0x004` | `ABI_VERSION` | R | `0x00020000` |
| `0x008` | `CAPS` | R | `0x0000007F` |
| `0x00C` | `STATUS` | R | ready, DMA/fault/flush/scanout state |
| `0x010` | `CONTROL` | W | fault reset and scanout control |
| `0x014` | `FAULT_CODE` | R | latched fault class |
| `0x018` | `FAULT_ADDRESS` | R | offending address |
| `0x020` | `RING_BASE` | RW | command-ring physical base |
| `0x024` | `RING_SIZE` | RW | power-of-two byte size |
| `0x028` | `RING_HEAD` | R | FPGA consumer byte offset |
| `0x02C` | `RING_TAIL` | RW | ARM producer byte offset |
| `0x030` | `DOORBELL` | W | wake command fetch |
| `0x040` | `FRONT_BUFFER` | RW | scanout base |
| `0x04C` | `FRAME_COUNTER` | R | presented frame count |
| `0x0C0` | `DEBUG_PIXEL_ADDRESS` | RW | tile linear pixel index |
| `0x0C4` | `DEBUG_PIXEL_COLOR` | R | RGB565 probe |
| `0x0C8` | `DEBUG_PIXEL_DEPTH` | R | Z16 probe |
| `0x0CC` | `RASTER_PIXELS_WRITTEN` | R | last draw write count |
| `0x0D0` | `INPUT_STATE` | R | button state described below |
| `0x0D4` | `INPUT_LAST_EVENT` | R | bit 7 release, bits 1:0 KEY index |
| `0x0D8` | `INPUT_EVENTS` | R | debounced transition count |
| `0x0DC` | `INPUT_ERRORS` | R | always zero in pushbutton ABI |
| `0x0E0` | `SCAN_UNDERRUN` | R | DDR scanout FIFO underruns |
| `0x0E4` | `FLUSH_BEATS` | R | completed tile DDR beats |
| `0x0E8` | `TILE_GEOMETRY` | R | `{height16,width16}` = `0x006000A0` |

`CAPS` bits 0..6 advertise DMA, ring fetch, triangle raster, DDR framebuffer,
four-lane storage, Doom primitives and pushbutton-only input respectively.
The tile height keeps each 3840-entry bank below the Cyclone V M10K
4096-entry aspect-ratio boundary.

## Input mapping

| Bit | Physical input | Action |
|---:|---|---|
| 0 | KEY0 | forward |
| 1 | KEY1 | backward |
| 2 | KEY2 | turn left |
| 3 | KEY3 | turn right |
| 4 | KEY0 + KEY1 | fire |
| 5 | KEY2 + KEY3 | use/open |

KEY pins are active low at the board boundary and active high in
`INPUT_STATE`. Bits 31:6 are reserved and read as zero.

## Command header

Word 0 bits 7:0 are the opcode. Bits 31:16 are the length in 16-byte beats.
Commands never exceed two beats in ABI v2.

### `CLEAR` (`0x03`, 16 bytes)

| Word | Value |
|---:|---|
| 0 | `0x00010003` |
| 1 | `{depth16, RGB565}` |
| 2..3 | reserved |

Clears four pixels per fabric clock.

### `TRIANGLE` (`0x20`, 32 bytes)

Words 1..3 contain three `{signed_y16,signed_x16}` tile-relative vertices.
Words 4..6 contain signed 16.16 depth origin, dZ/dX and dZ/dY. Word 7 bits
15:0 contain RGB565. The four lanes apply identical edge and unsigned Z16
tests. Because the interpolator input is signed, software must keep the
integer part of every nonnegative depth in `0x0000..0x7FFE`; values with bit
31 set are negative and clamp to Z=0. The reference Stage1 uses `0x7FFD` for
sky and clamps projected geometry to `0x7FFE`.

### `RECT`, `COLUMN`, `SPAN` (`0x21`..`0x23`, 16 bytes)

| Word | Value |
|---:|---|
| 0 | `0x00010021`, `0x00010022` or `0x00010023` |
| 1 | `{signed_y0,signed_x0}` |
| 2 | `{signed_y1,signed_x1}` |
| 3 | `{depth16,RGB565}` |

Bounds are inclusive and clipped to the tile. `COLUMN` ignores x1 and draws
x0 from y0 through y1. `SPAN` ignores y1 and draws y0 from x0 through x1.
These match Doom's wall-column and floor/ceiling-span loops, so software emits
one 16-byte command instead of generating two triangles per strip.

### `FLUSH_TILE` (`0x30`, 16 bytes)

Word 1 is the 16-byte-aligned DDR destination of the tile top-left. Word 2 is
the framebuffer stride in bytes (`1280` for 640 x 480 RGB565). The engine
copies 160 x 96 pixels into DDR.

## Software helper

[`doom_gpu_v2.h`](../software/common/doom_gpu_v2.h) provides inline
`doom_gpu_draw_column`, `doom_gpu_draw_span` and `doom_gpu_fill_rect`
functions. The caller publishes the returned cursor through `RING_TAIL` and
rings the doorbell after completing a batch.
