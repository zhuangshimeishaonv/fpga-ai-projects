#include <math.h>
#include <stdint.h>
#include <stdio.h>

#include "channel_model_port.h"
#include "random_streams_generated.h"

static int run_window(int seconds, int rate, uint32_t expected_snapshots)
{
    struct channel_model_config config = {
        3, seconds, rate, 1, 5, 4, 80, 20, 250000000
    };
    struct channel_model_output output;
    uint32_t snapshot;
    uint32_t valid = 0u;
    int status;

    channel_random_streams_init();
    status = channel_model_generate_vitis(&config, &output);
    if (status != 0 || output.snapshots != expected_snapshots ||
        output.paths < 80u) {
        fprintf(stderr,
                "REALTIME_WINDOW_META_FAIL seconds=%d rate=%d status=%d "
                "snapshots=%u expected=%u paths=%u stride=%u\n",
                seconds, rate, status, output.snapshots, expected_snapshots,
                output.paths, output.row_stride);
        return 1;
    }
    for (snapshot = 0u; snapshot < output.snapshots; ++snapshot) {
        uint32_t path;
        uint32_t row = snapshot * output.row_stride;
        uint32_t row_valid = 0u;
        for (path = 0u; path < output.paths; ++path) {
            struct channel_complex_f32 h = output.h[row + path];
            float d = output.delay_seconds[row + path];
            if (!isfinite(h.real) || !isfinite(h.imag) || !isfinite(d))
                return 2;
            if ((h.real != 0.0f || h.imag != 0.0f) && d > 0.0f && d < 1.0f)
                ++row_valid;
        }
        if (row_valid == 0u && snapshot + 1u != output.snapshots) {
            fprintf(stderr,
                    "REALTIME_WINDOW_EMPTY_ROW seconds=%d rate=%d snapshot=%u\n",
                    seconds, rate, snapshot);
            return 3;
        }
        valid += row_valid;
    }
    printf("REALTIME_WINDOW_PASS seconds=%d rate=%d snapshots=%u valid=%u\n",
           seconds, rate, output.snapshots, valid);
    return 0;
}

int main(void)
{
    int status = run_window(5, 2, 11u);
    if (status != 0)
        return status;
    status = run_window(10, 4, 41u);
    return status;
}
