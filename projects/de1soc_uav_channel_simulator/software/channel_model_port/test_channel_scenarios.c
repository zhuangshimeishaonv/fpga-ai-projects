#include <math.h>
#include <stdint.h>
#include <stdio.h>

#include "channel_model_port.h"
#include "random_streams_generated.h"

static const struct channel_model_config scenarios[] = {
    {3, 20, 2, 1, 5, 4, 80, 20, 250000000},
    {0, 20, 2, 2, 4, 1, 80, 16, 250000000},
    {1, 20, 2, 3, 6, 2, 80, 12, 250000000},
    {2, 20, 2, 4, 8, 3, 80, 20, 250000000}
};

static uint32_t hash_word(uint32_t hash, uint32_t word)
{
    unsigned byte;
    for (byte = 0; byte < 4; ++byte) {
        hash ^= (word >> (byte * 8)) & 0xffu;
        hash *= 16777619u;
    }
    return hash;
}

static uint32_t float_word(float value)
{
    union { float f; uint32_t u; } bits;
    bits.f = value;
    return bits.u;
}

int main(void)
{
    uint32_t hashes[sizeof(scenarios) / sizeof(scenarios[0])] = {0};
    unsigned scenario;
    for (scenario = 0; scenario < sizeof(scenarios) / sizeof(scenarios[0]);
         ++scenario) {
        struct channel_model_output output;
        uint32_t hash = 2166136261u;
        uint32_t valid = 0u;
        uint32_t snapshot;
        int status;
        channel_random_streams_init();
        status = channel_model_generate_vitis(&scenarios[scenario], &output);
        if (status != 0 || output.snapshots != 41u || output.paths < 80u ||
            output.source != CHANNEL_MODEL_SOURCE_ARM) {
            fprintf(stderr, "scenario %u metadata failure status=%d\n",
                    scenario, status);
            return 1;
        }
        for (snapshot = 0; snapshot < 41u; ++snapshot) {
            uint32_t path;
            uint32_t row = snapshot * output.row_stride;
            for (path = 0; path < 80u; ++path) {
                struct channel_complex_f32 h = output.h[row + path];
                float d = output.delay_seconds[row + path];
                if (!isfinite(h.real) || !isfinite(h.imag) || !isfinite(d)) {
                    fprintf(stderr, "scenario %u nonfinite at %u/%u\n",
                            scenario, snapshot, path);
                    return 2;
                }
                hash = hash_word(hash, float_word(h.real));
                hash = hash_word(hash, float_word(h.imag));
                hash = hash_word(hash, float_word(d));
                if ((h.real != 0.0f || h.imag != 0.0f) && d > 0.0f && d < 1.0f)
                    ++valid;
            }
        }
        if (valid < 41u) {
            fprintf(stderr, "scenario %u too few valid paths: %u\n",
                    scenario, valid);
            return 3;
        }
        hashes[scenario] = hash;
        printf("SCENARIO_%u PASS valid=%u hash=%08X scene=%u\n",
               scenario, valid, hash, output.cluster_scene_bytes);
    }
    for (scenario = 1; scenario < sizeof(hashes) / sizeof(hashes[0]); ++scenario)
        if (hashes[scenario] == hashes[scenario - 1u]) {
            fprintf(stderr, "adjacent scenarios unexpectedly identical\n");
            return 4;
        }
    puts("CHANNEL_SCENARIO_REGRESSION PASS");
    return 0;
}
