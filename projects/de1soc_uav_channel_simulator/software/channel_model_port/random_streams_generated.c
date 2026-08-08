#include "random_streams_generated.h"

#include <math.h>
#include <stdint.h>

#define CHANNEL_NORMAL_COUNT  1600000u
#define CHANNEL_UNIFORM_COUNT 160000u

float randn_gen_number[CHANNEL_NORMAL_COUNT];
float rand_gen_number[CHANNEL_UNIFORM_COUNT];

static uint32_t xorshift32(uint32_t *state)
{
    uint32_t value = *state;
    value ^= value << 13;
    value ^= value >> 17;
    value ^= value << 5;
    *state = value;
    return value;
}

static float uniform_open(uint32_t *state)
{
    /*
     * Use the high 24 bits, centered inside each quantization interval, so
     * log(u) never sees zero or one.
     */
    uint32_t fraction = xorshift32(state) >> 8;
    return ((float)fraction + 0.5f) * (1.0f / 16777216.0f);
}

void channel_random_streams_init(void)
{
    uint32_t uniform_state = 0x9e3779e9u ^ 48u;
    uint32_t normal_state = 0x243f6a88u ^ 48u;
    uint32_t index;

    for (index = 0u; index < CHANNEL_UNIFORM_COUNT; ++index)
        rand_gen_number[index] = uniform_open(&uniform_state);

    for (index = 0u; index < CHANNEL_NORMAL_COUNT; index += 2u) {
        float u1 = uniform_open(&normal_state);
        float u2 = uniform_open(&normal_state);
        float magnitude = sqrtf(-2.0f * logf(u1));
        float angle = 6.2831853071795864769f * u2;
        randn_gen_number[index] = magnitude * cosf(angle);
        if (index + 1u < CHANNEL_NORMAL_COUNT)
            randn_gen_number[index + 1u] =
                magnitude * sinf(angle);
    }
}
