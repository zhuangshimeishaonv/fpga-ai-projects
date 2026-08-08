#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "doom_frame_scaler.h"

#define GUARD_WORDS 32u
#define GUARD_VALUE 0xa55au

int main(void)
{
    uint8_t *src = calloc(DOOM_SOURCE_WIDTH * DOOM_SOURCE_HEIGHT, 1u);
    uint16_t palette[256];
    uint16_t *allocation;
    uint16_t *dst;
    uint32_t i;

    if (src == NULL)
        return 1;
    allocation = malloc((DOOM_OUTPUT_WIDTH * DOOM_OUTPUT_HEIGHT
                       + GUARD_WORDS * 2u) * sizeof(*allocation));
    if (allocation == NULL)
        return 2;
    for (i = 0; i < 256u; ++i)
        palette[i] = (uint16_t)((i << 8) ^ i);
    for (i = 0; i < DOOM_SOURCE_WIDTH * DOOM_SOURCE_HEIGHT; ++i)
        src[i] = (uint8_t)((i / DOOM_SOURCE_WIDTH) % 200u);
    for (i = 0; i < GUARD_WORDS; ++i)
    {
        allocation[i] = GUARD_VALUE;
        allocation[GUARD_WORDS + DOOM_OUTPUT_WIDTH * DOOM_OUTPUT_HEIGHT + i]
            = GUARD_VALUE;
    }
    dst = allocation + GUARD_WORDS;
    doom_scale_320x200_to_640x480(dst, src, palette);

    for (i = 0; i < GUARD_WORDS; ++i)
    {
        if (allocation[i] != GUARD_VALUE
            || allocation[GUARD_WORDS
                        + DOOM_OUTPUT_WIDTH * DOOM_OUTPUT_HEIGHT + i]
               != GUARD_VALUE)
            return 3;
    }
    if (dst[0] != palette[0] || dst[1] != palette[0]
        || dst[DOOM_OUTPUT_WIDTH] != palette[0])
        return 4;
    if (dst[2u * DOOM_OUTPUT_WIDTH] != palette[0])
        return 5;
    if (dst[3u * DOOM_OUTPUT_WIDTH] != palette[1]
        || dst[4u * DOOM_OUTPUT_WIDTH] != palette[1]
        || dst[5u * DOOM_OUTPUT_WIDTH] != palette[2])
        return 6;
    if (dst[(DOOM_OUTPUT_HEIGHT - 1u) * DOOM_OUTPUT_WIDTH]
        != palette[199])
        return 7;

    printf("DOOM_FRAME_SCALER_SELFTEST_PASS source=320x200 output=640x480\n");
    free(allocation);
    free(src);
    return 0;
}
