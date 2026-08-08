#include <stdint.h>

#include "channel_model_port.h"
#include "random_streams_generated.h"

#define MODEL_MAILBOX_ADDRESS 0x067ff000u
#define H_PACKED_ADDRESS      0x03000000u
#define D_PACKED_ADDRESS      0x03100000u

#define MODEL_MAGIC           0x4d4d5241u /* "ARMM" */
#define MODEL_STATE_START     1u
#define MODEL_STATE_DONE      2u
#define MODEL_STATE_ERROR     0x80000000u

static volatile uint32_t *const model_mailbox =
    (volatile uint32_t *)MODEL_MAILBOX_ADDRESS;

static uint32_t float_word(float value)
{
    union {
        float f;
        uint32_t u;
    } bits;
    bits.f = value;
    return bits.u;
}

static int finite_float(float value)
{
    return (float_word(value) & 0x7f800000u) != 0x7f800000u;
}

static uint32_t fnv1a_word(uint32_t hash, uint32_t word)
{
    uint32_t byte_index;
    for (byte_index = 0u; byte_index < 4u; ++byte_index) {
        hash ^= (word >> (byte_index * 8u)) & 0xffu;
        hash *= 16777619u;
    }
    return hash;
}

void stage1_main(void)
{
    static const struct channel_model_config config = {
        3,          /* receiver_track_type */
        20,         /* track_length */
        2,          /* sample_rate */
        1,          /* receiver_speed */
        5,          /* transmitter_speed */
        4,          /* transmitter_track_type */
        80,         /* output_paths */
        20,         /* initial_clusters */
        250000000   /* carrier_frequency_hz */
    };
    struct channel_model_output output;
    struct channel_complex_f32 *packed_h =
        (struct channel_complex_f32 *)H_PACKED_ADDRESS;
    float *packed_d = (float *)D_PACKED_ADDRESS;
    uint32_t snapshot;
    uint32_t path;
    uint32_t packed_index = 0u;
    uint32_t hash = 2166136261u;
    uint32_t invalid = 0u;
    int status;

    model_mailbox[0] = MODEL_MAGIC;
    model_mailbox[1] = MODEL_STATE_START;
    model_mailbox[2] = 0u;
    model_mailbox[3] = 0u;
    model_mailbox[4] = 0u;
    model_mailbox[5] = 0u;
    model_mailbox[6] = 0u;
    model_mailbox[7] = 0u;

    channel_random_streams_init();
    model_mailbox[1] = MODEL_STATE_START | 0x100u;
    status = channel_model_generate_vitis(&config, &output);
    if (status != 0 ||
        output.source != CHANNEL_MODEL_SOURCE_ARM) {
        model_mailbox[1] = MODEL_STATE_ERROR;
        model_mailbox[2] = (uint32_t)status;
        return;
    }

    for (snapshot = 0u; snapshot < output.snapshots; ++snapshot) {
        uint32_t row = snapshot * output.row_stride;
        for (path = 0u; path < output.paths; ++path) {
            struct channel_complex_f32 coefficient =
                output.h[row + path];
            float delay = output.delay_seconds[row + path];

            packed_h[packed_index] = coefficient;
            packed_d[packed_index] = delay;
            if (!finite_float(coefficient.real) ||
                !finite_float(coefficient.imag) ||
                !finite_float(delay))
                ++invalid;
            hash = fnv1a_word(hash, float_word(coefficient.real));
            hash = fnv1a_word(hash, float_word(coefficient.imag));
            hash = fnv1a_word(hash, float_word(delay));
            ++packed_index;
        }
    }

    model_mailbox[2] = output.snapshots;
    model_mailbox[3] = output.paths;
    model_mailbox[4] = output.row_stride;
    model_mailbox[5] = hash;
    model_mailbox[6] = invalid;
    model_mailbox[7] = packed_index;
    __asm__ volatile("dsb sy" ::: "memory");
    model_mailbox[1] =
        invalid == 0u ? MODEL_STATE_DONE : MODEL_STATE_ERROR | 1u;
}
