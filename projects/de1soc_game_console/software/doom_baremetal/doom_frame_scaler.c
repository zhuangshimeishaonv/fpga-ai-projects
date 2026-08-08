#include <stdint.h>

#include "doom_frame_scaler.h"

static void expand_two_rows(uint16_t *dst, const uint8_t *src,
                            const uint16_t palette[256])
{
    uint32_t *out0 = (uint32_t *)dst;
    uint32_t *out1 = out0 + DOOM_SOURCE_WIDTH;
    uint32_t x;

    for (x = 0; x < DOOM_SOURCE_WIDTH; ++x)
    {
        uint32_t pixel = palette[src[x]];
        uint32_t pair = pixel | (pixel << 16);

        out0[x] = pair;
        out1[x] = pair;
    }
}

static void expand_three_rows(uint16_t *dst, const uint8_t *src,
                              const uint16_t palette[256])
{
    uint32_t *out0 = (uint32_t *)dst;
    uint32_t *out1 = out0 + DOOM_SOURCE_WIDTH;
    uint32_t *out2 = out1 + DOOM_SOURCE_WIDTH;
    uint32_t x;

    for (x = 0; x < DOOM_SOURCE_WIDTH; ++x)
    {
        uint32_t pixel = palette[src[x]];
        uint32_t pair = pixel | (pixel << 16);

        out0[x] = pair;
        out1[x] = pair;
        out2[x] = pair;
    }
}

void doom_scale_320x200_to_640x480(
    uint16_t *dst, const uint8_t *src, const uint16_t palette[256])
{
    static const uint8_t repeats[5] = {3u, 2u, 3u, 2u, 2u};
    uint32_t source_y;

    /*
     * Expand to the complete 640x480 scanout while preserving Doom's
     * intended 4:3 aspect ratio.  The 3/2/3/2/2 pattern is the exact
     * nearest-neighbour distribution for each five source rows.  It is
     * deliberately sharp: RGB interpolation blurred Doom's pixel art and
     * consumed most of the frame time on the Cortex-A9.
     */
    for (source_y = 0; source_y < DOOM_SOURCE_HEIGHT; ++source_y)
    {
        uint32_t count = repeats[source_y % 5u];

        /*
         * Write all repeated rows from the palette lookup directly.  This
         * avoids reading the first expanded row back through the cache just
         * to copy it, cutting nearly 180 KiB of read traffic per frame.
         */
        if (count == 3u)
            expand_three_rows(dst, src, palette);
        else
            expand_two_rows(dst, src, palette);
        dst += count * DOOM_OUTPUT_WIDTH;
        src += DOOM_SOURCE_WIDTH;
    }
}
