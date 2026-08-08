# Doom texture-operation ABI

This document freezes the version 1.0 command semantics for the four
Doom-specific texture operations. `include/doomgpu_abi.h` defines the shared
C layout and numeric constants; this document defines arithmetic, memory
ordering, clipping, and golden behavior.

## Common rules

- Every pointer is a 32-bit byte offset relative to `ARENA_BASE`.
- The destination is a 320x200 INDEX8 surface. `DST_BACK_BUFFER` selects
  `BACK_OFFSET`; otherwise `FRONT_OFFSET` is used. Address `(x,y)` is
  `selected_offset + y*STRIDE + x`.
- `xy={y[15:0],x[15:0]}` and `wh={height[15:0],width[15:0]}`.
- Texture accumulators use signed 16.16 inputs but wrap on every 32-bit add.
  Arithmetic shift by 16 means mathematical floor division by 65536, including
  negative values. When a positive texture height is supplied, modulo is
  floor-modulo and therefore always produces `0..H-1`.
- `TRANSPARENT_ZERO` tests the raw source byte before translation or colormap
  lookup. A skipped pixel still advances coordinates and phase but is not
  included in `completion_pixels`.
- A colormap, translation table, or fuzz map is exactly 256 bytes and 256-byte
  aligned. A flat is exactly 4096 bytes and 64-byte aligned. Column texels are
  byte aligned.
- All source, lookup, neighbor, and destination requests pass through the arena
  guard. Offset/length overflow, physical overflow, bad alignment, or a range
  beyond `ARENA_SIZE` is `DOOMGPU_ERR_DMA_BOUNDS`.
- A static or dry-run validation failure performs zero memory requests and zero
  writes. A bus fault discovered during execution stops before the failing
  access, reports the already committed pixel count, completes with the command
  fence ID, raises the error IRQ (not the fence IRQ), and enters HALTED.

Error priority is: reserved opcode bits, unsupported opcode, bad flags,
reserved/unused fields, bad dimensions, then DMA/configuration bounds.

## `DRAW_COLUMN` (`0x04`)

Used-word mask is `0x5abb`; words 0,1,3,4,5,7,9,11,12,14 are meaningful.

| Field | Contract |
|---|---|
| flags | `DST_BACK_BUFFER`, `TRANSPARENT_ZERO`, `IRQ_ON_COMPLETE` |
| `src_offset` | Texture byte corresponding to coordinate zero |
| `xy` | `{y0,x}` |
| `wh` | `{height,1}` |
| `src_stride` | Exactly 1 |
| `v_start`, `v_step` | Signed 16.16 phase and increment |
| `aux0` | 256-byte colormap offset |
| `aux2[15:0]` | Texture height `H`; zero disables wrapping |

`height>0`, `x<320`, and `y0<200`; only the bottom is clipped. For output
pixel `i`, let `q=ASR16(wrap32(v_start+i*v_step))`. With `H>0`, read
`src_offset+floor_mod(q,H)` after validating the complete `H`-byte object.
With `H=0`, use signed `src_offset+q` and dry-run every clipped sample address
before the first write. A nontransparent raw byte is mapped through `aux0`.

## `DRAW_COLUMN_TRANSLATED` (`0x05`)

Used-word mask is `0x7abb`; this is `DRAW_COLUMN` plus word 13 (`aux1`), which
names a 256-byte translation table. Output is
`colormap[translation[raw]]`. Transparent zero is checked on `raw` first.

## `DRAW_COLUMN_FUZZ` (`0x06`)

Used-word mask is `0x103b`; words 0,1,3,4,5,12 are meaningful.

| Field | Contract |
|---|---|
| flags | `DST_BACK_BUFFER`, `IRQ_ON_COMPLETE`; transparent zero is invalid |
| `src_offset` | 256-byte fuzz-colormap offset |
| `xy` | `{y0,x}` |
| `wh` | `{height,1}` |
| `aux0[5:0]` | Explicit starting fuzz position, less than 50 |

All other bits/words are zero. Intersect the requested range with safe
framebuffer rows 1 through 198, then process strictly top-to-bottom. The fixed
50-entry direction ROM is:

```text
+ - + - + + - + + - + + + - + + + - - - - + - - +
+ + + - + - + + - - + + - - - - + + + + - + + - +
```

For committed pixel `i`, phase is `(start_fuzzpos+i)%50`; read the same x from
the adjacent row selected by that phase, apply the fuzz colormap, then write
the current row. A negative direction must observe a preceding write from the
same command, so requests may not be reordered and the implementation needs
write completion or forwarding. Hardware has no hidden fuzz phase; software
advances its global value by the actual committed count.

## `DRAW_SPAN` (`0x07`)

Used-word mask is `0x5fbb`; words 0,1,3,4,5,7,8,9,10,11,12,14 are meaningful.

| Field | Contract |
|---|---|
| flags | `DST_BACK_BUFFER`, `TRANSPARENT_ZERO`, `IRQ_ON_COMPLETE` |
| `src_offset` | 64-byte-aligned 4096-byte flat |
| `xy` | `{y,x0}` |
| `wh` | `{1,width}` |
| `src_stride` | Exactly 64 |
| `u/v start/step` | Raw signed 16.16 inputs |
| `aux0` | 256-byte colormap offset |
| `aux2` | 0 for independent 16.16; 1 for Chocolate packed 6.10 |

`width>0`, `x0<320`, and `y<200`; only the right edge is clipped. Mode 0 uses
`tx=(U>>16)&63`, `ty=(V>>16)&63`. Mode 1 constructs:

```text
P0 = ((u32(u_start)<<10)&ffff0000) | ((u32(v_start)>>6)&0000ffff)
PS = ((u32(u_step )<<10)&ffff0000) | ((u32(v_step )>>6)&0000ffff)
P  = wrap32(P0+i*PS)
tx = P[31:26]; ty = P[15:10]
```

The packed increment is one complete 32-bit addition; carry from the low
halfword into the high halfword is intentionally preserved. Read flat byte
`src_offset+ty*64+tx`, apply transparent-zero handling, then the colormap.

## Golden command vectors

The following vectors are 16 little-endian 32-bit words. Shared configuration:

```text
FRONT=00040000 BACK=00050000 STRIDE=00000140
COLORMAP=00070000 TRANSLATION=00070100 FUZZMAP=00070200
FLAT=00081000
```

### Column: 128-byte wrap

```text
00000004 00000011 00000000 00080000
0014000a 00030001 00000000 00000001
00000000 007f8000 00000000 00010000
00070000 00000000 00000080 00000000
```

Samples `0x8007f,0x80000,0x80001`. With values `11,22,33` and an identity
colormap, writes are `0x4190a=11,0x41a4a=22,0x41b8a=33`; count is 3.

### Column: negative phase and bottom clip

```text
00000104 00000012 00000000 00080000
00c6013f 00040001 00000000 00000001
00000000 ffff8000 00000000 00010000
00070000 00000000 00000003 00000000
```

`ASR16(-0.5)=-1`, so floor-modulo 3 starts at texel 2. Only y=198,199 are
written at `0x5f8bf,0x5f9ff`; count is 2.

### Translated column: raw transparency

```text
00000305 00000021 00000000 00080080
00050004 00030001 00000000 00000001
00000000 00000000 00000000 00010000
00070000 00070100 00000000 00000000
```

For source `00,70,71`, the first destination is unchanged even if
`translation[0]` is nonzero. The next two pixels use translated colormap values;
count is 2.

### Translated column: signed no-wrap address

```text
00000005 00000022 00000000 00080002
00080007 00020001 00000000 00000001
00000000 ffff0000 00000000 00010000
00070000 00070100 00000000 00000000
```

Samples `0x80001,0x80002` and writes y=8,9 at x=7; count is 2.

### Fuzz: top clip and same-command RAW

```text
00000006 00000031 00000000 00070200
00000064 00040001 00000000 00000000
00000000 00000000 00000000 00000000
00000000 00000000 00000000 00000000
```

y=0 is discarded. With old neighbor values 02 and 04 and a map adding 0x10,
the strict sequence writes y1=12, y2=22 (reading new y1), y3=14; count is 3.

### Fuzz: bottom clip and phase wrap

```text
00000106 00000032 00000000 00070200
00c50032 00030001 00000000 00000000
00000000 00000000 00000000 00000000
00000030 00000000 00000000 00000000
```

Only rows 197 and 198 are written; phase 48 is negative and 49 positive. The
next software phase is zero; count is 2.

### Span: independent 16.16

```text
00000007 00000041 00000000 00081000
00030002 00010003 00000000 00000040
003f8000 003e0000 00010000 00010000
00070000 00000000 00000000 00000000
```

Samples flat bytes `0x81fbf,0x81fc0,0x81001` and writes three adjacent pixels.

### Span: packed 6.10 carry

```text
00000007 00000042 00000000 00081000
00000000 00010002 00000000 00000040
0000ffc0 003fffc0 00000000 00000040
00070000 00000000 00000001 00000000
```

`P0=03ffffff`, `PS=1`, so the second packed coordinate is `04000000` and
samples `0x81001`. Splitting the packed increment into two halfword additions
would incorrectly sample `0x81000`; this vector detects that defect.

## Source correspondence

- id Doom column/span and fuzz renderer:
  <https://github.com/id-Software/DOOM/blob/a77dfb96cb91780ca334d0d4cfd86957558007e0/linuxdoom-1.10/r_draw.c>
- Chocolate Doom packed span:
  <https://github.com/chocolate-doom/chocolate-doom/blob/353cf5001dfd5777c13327010fa58acb57b913b2/src/doom/r_draw.c>
- PrBoom+ column and span state:
  <https://github.com/coelckers/prboom-plus/tree/969515162c5aebea4ad7a125ee178dcad3d576ad/prboom2/src>
