#ifndef PL_CHANNEL_CONVOLUTION_H
#define PL_CHANNEL_CONVOLUTION_H

#include "channel_convolution.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    int used_paths;
    int invalid_paths;
    int clipped_delay_paths;
    int max_delay_samples;
    float h_scale;
    float max_abs_err;
    float rmse;
    float nmse_db;
} pl_conv_stats_t;

int pl_channel_convolve_segmented_q15(const float *x,
                                      const ch_complex_t *h,
                                      const float *delay_seconds,
                                      int num_snapshots,
                                      int num_paths,
                                      int samples_per_snapshot,
                                      float fs_signal_hz,
                                      ch_complex_t *y_pl,
                                      int y_len,
                                      pl_conv_stats_t *stats);

void pl_channel_compare_outputs(const ch_complex_t *ref,
                                const ch_complex_t *test,
                                int len,
                                pl_conv_stats_t *stats);

int pl_channel_convolution_selftest(void);

#ifdef __cplusplus
}
#endif

#endif
