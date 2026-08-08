#ifndef DOOM_FRAME_SCALER_H
#define DOOM_FRAME_SCALER_H

#include <stdint.h>

#define DOOM_SOURCE_WIDTH 320u
#define DOOM_SOURCE_HEIGHT 200u
#define DOOM_OUTPUT_WIDTH 640u
#define DOOM_OUTPUT_HEIGHT 480u

void doom_scale_320x200_to_640x480(
    uint16_t *dst, const uint8_t *src, const uint16_t palette[256]);

#endif
