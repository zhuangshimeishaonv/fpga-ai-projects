#include <math.h>
#include <stdint.h>
#include <stdio.h>

#include "channel_model_port.h"
#if defined(CHANNEL_MODEL_GENERATED_RANDOM) || defined(CHANNEL_MODEL_FROZEN_RANDOM)
#include "random_streams_generated.h"
#endif

extern int randn_gen_count;
extern int rand_gen_count;

#ifdef CHANNEL_MODEL_POISON_STACK
__attribute__((noinline)) static void poison_model_stack(void)
{
    volatile uint32_t words[65536];
    uint32_t index;
    for (index = 0u; index < 65536u; ++index)
        words[index] = 0x3f800000u ^ index;
    __asm__ volatile("" : : "r"(words) : "memory");
}
#endif

int main(void)
{
    static const struct channel_model_config config = {
        3, 20, 2, 1, 5, 4, 80, 20, 250000000
    };
    struct channel_model_output output;
    uint32_t snapshot;
    uint32_t path;
    uint32_t invalid = 0u;
    FILE *h_file;
    FILE *d_file;
    int status;

#if defined(CHANNEL_MODEL_GENERATED_RANDOM) || defined(CHANNEL_MODEL_FROZEN_RANDOM)
    channel_random_streams_init();
#endif
#ifdef CHANNEL_MODEL_POISON_STACK
    poison_model_stack();
#endif
    status = channel_model_generate_vitis(&config, &output);

    if (status != 0) {
        fprintf(stderr, "model status=%d\n", status);
        return 1;
    }

#if defined(CHANNEL_MODEL_FROZEN_RANDOM) && defined(CHANNEL_MODEL_PL_REFERENCE)
    h_file = fopen("build/native/frozen_mpl2_h.bin", "wb");
    d_file = fopen("build/native/frozen_mpl2_d.bin", "wb");
#elif defined(CHANNEL_MODEL_FROZEN_RANDOM)
    h_file = fopen("build/native/frozen_float_h.bin", "wb");
    d_file = fopen("build/native/frozen_float_d.bin", "wb");
#elif defined(CHANNEL_MODEL_PL_REFERENCE)
    h_file = fopen("build/native/generated_mpl2_h.bin", "wb");
    d_file = fopen("build/native/generated_mpl2_d.bin", "wb");
#elif defined(CHANNEL_MODEL_GENERATED_RANDOM)
    h_file = fopen("build/native/generated_h.bin", "wb");
    d_file = fopen("build/native/generated_d.bin", "wb");
#else
    h_file = fopen("build/native/exact_h.bin", "wb");
    d_file = fopen("build/native/exact_d.bin", "wb");
#endif
    if (h_file == NULL || d_file == NULL) {
        fprintf(stderr, "unable to open native dump files\n");
        return 3;
    }

    for (snapshot = 0u; snapshot < output.snapshots; ++snapshot) {
        uint32_t row_invalid = 0u;
        uint32_t row = snapshot * output.row_stride;
        for (path = 0u; path < output.paths; ++path) {
            struct channel_complex_f32 h = output.h[row + path];
            float d = output.delay_seconds[row + path];
            fwrite(&h, sizeof(h), 1u, h_file);
            fwrite(&d, sizeof(d), 1u, d_file);
            if (!isfinite(h.real) || !isfinite(h.imag) || !isfinite(d)) {
                ++invalid;
                ++row_invalid;
            }
        }
        if (row_invalid != 0u)
            printf("snapshot=%u invalid=%u\n", snapshot, row_invalid);
    }
    fclose(h_file);
    fclose(d_file);

    printf("snapshots=%u paths=%u invalid=%u randn_used=%d rand_used=%d\n",
           output.snapshots, output.paths, invalid,
           randn_gen_count, rand_gen_count);
    return invalid == 0u ? 0 : 2;
}
