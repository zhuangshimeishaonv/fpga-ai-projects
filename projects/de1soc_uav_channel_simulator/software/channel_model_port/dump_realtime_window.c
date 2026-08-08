#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#include "channel_model_port.h"
#include "random_streams_generated.h"

int main(int argc, char **argv)
{
    struct channel_model_config config = {3, 4, 2, 1, 5, 4,
                                          80, 20, 250000000};
    struct channel_model_output output;
    FILE *stream;
    uint32_t snapshot;

    if (argc != 2 && argc != 11) {
        fprintf(stderr,
                "usage: %s output.bin [rx_type duration rate rx_speed "
                "tx_speed tx_type paths clusters carrier_hz]\n", argv[0]);
        return 2;
    }
    if (argc == 11) {
        config.receiver_track_type = atoi(argv[2]);
        config.track_length = atoi(argv[3]);
        config.sample_rate = atoi(argv[4]);
        config.receiver_speed = atoi(argv[5]);
        config.transmitter_speed = atoi(argv[6]);
        config.transmitter_track_type = atoi(argv[7]);
        config.output_paths = atoi(argv[8]);
        config.initial_clusters = atoi(argv[9]);
        config.carrier_frequency_hz = atoi(argv[10]);
    }
    channel_random_streams_init();
    de1soc_model_set_hw_cordic(1);
    de1soc_model_set_pl_pipeline(1);
    if (channel_model_generate_vitis(&config, &output) != 0 ||
        output.snapshots !=
            (uint32_t)(config.track_length * config.sample_rate + 1)) {
        fprintf(stderr, "parameterized model failed\n");
        return 3;
    }
    stream = fopen(argv[1], "wb");
    if (stream == NULL)
        return 4;
    /* The ninth output row is the model's terminal sentinel. Match the
     * runtime pair-wise compaction for the eight physical channel states. */
    for (snapshot = 0u; snapshot + 1u < output.snapshots; ++snapshot) {
        uint32_t source_path;
        uint32_t compact_path = 0u;
        uint32_t row = snapshot * output.row_stride;
        for (source_path = 0u; source_path < output.paths &&
                              compact_path < 80u; ++source_path) {
            struct channel_complex_f32 h = output.h[row + source_path];
            float delay = output.delay_seconds[row + source_path];
            float triple[3];
            if (!isfinite(h.real) || !isfinite(h.imag) || !isfinite(delay) ||
                (h.real == 0.0f && h.imag == 0.0f) ||
                delay <= 0.0f || delay >= 1.0f)
                continue;
            if ((uint32_t)(delay * 100000000.0f + 0.5f) >= 1024u)
                continue;
            triple[0] = h.real;
            triple[1] = h.imag;
            triple[2] = delay;
            if (fwrite(triple, sizeof(triple), 1u, stream) != 1u)
                return 5;
            ++compact_path;
        }
        while (compact_path++ < 80u) {
            const float zero[3] = {0.0f, 0.0f, 0.0f};
            if (fwrite(zero, sizeof(zero), 1u, stream) != 1u)
                return 6;
        }
    }
    fclose(stream);
    printf("REALTIME_WINDOW_DUMP_PASS snapshots=%u paths=80\n",
           output.snapshots - 1u);
    return 0;
}
