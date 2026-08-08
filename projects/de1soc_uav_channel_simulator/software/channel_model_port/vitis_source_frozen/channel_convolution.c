#include "channel_convolution.h"

#include <math.h>
#include <stddef.h>

static int is_valid_path(ch_complex_t h, float delay_seconds)
{
    return isfinite(h.real) &&
           isfinite(h.imag) &&
           isfinite(delay_seconds) &&
           (h.real != 0.0f || h.imag != 0.0f) &&
           delay_seconds >= 0.0f &&
           delay_seconds < 1.0f;
}

int channel_prepare_delays(const float *delay_seconds,
                           int num_paths,
                           float fs_signal_hz,
                           int *delay_samples,
                           int max_paths)
{
    int max_delay = 0;

    if (delay_seconds == NULL || delay_samples == NULL ||
        num_paths <= 0 || max_paths <= 0 || fs_signal_hz <= 0.0f) {
        return -1;
    }

    if (num_paths > max_paths) {
        num_paths = max_paths;
    }

    for (int i = 0; i < num_paths; i++) {
        if (isfinite(delay_seconds[i]) && delay_seconds[i] >= 0.0f && delay_seconds[i] < 1.0f) {
            int d = (int)floorf(delay_seconds[i] * fs_signal_hz + 0.5f);
            if (d < 0) {
                d = 0;
            }
            delay_samples[i] = d;
            if (d > max_delay) {
                max_delay = d;
            }
        } else {
            delay_samples[i] = -1;
        }
    }

    return max_delay;
}

int channel_convolve_snapshot_real_input(const float *x,
                                         int x_len,
                                         const ch_complex_t *h,
                                         const int *delay_samples,
                                         int num_paths,
                                         ch_complex_t *y,
                                         int y_len,
                                         ch_conv_info_t *info)
{
    int max_delay = 0;
    int used_paths = 0;

    if (x == NULL || h == NULL || delay_samples == NULL || y == NULL ||
        x_len <= 0 || y_len <= 0 || num_paths <= 0) {
        return -1;
    }

    for (int l = 0; l < num_paths; l++) {
        int d = delay_samples[l];
        if (d < 0 || (h[l].real == 0.0f && h[l].imag == 0.0f)) {
            continue;
        }

        used_paths++;
        if (d > max_delay) {
            max_delay = d;
        }

        for (int n = 0; n < x_len; n++) {
            int out_idx = n + d;
            if (out_idx >= y_len) {
                break;
            }
            y[out_idx].real += h[l].real * x[n];
            y[out_idx].imag += h[l].imag * x[n];
        }
    }

    if (info != NULL) {
        info->max_delay_samples = max_delay;
        info->used_paths = used_paths;
    }

    return 0;
}

int channel_convolve_segmented_real_input(const float *x,
                                          int x_len,
                                          int samples_per_snapshot,
                                          const ch_complex_t *h,
                                          const float *delay_seconds,
                                          int num_snapshots,
                                          int num_paths,
                                          float fs_signal_hz,
                                          ch_complex_t *y,
                                          int y_len,
                                          ch_conv_info_t *info)
{
    int total_used_paths = 0;
    int global_max_delay = 0;

    if (x == NULL || h == NULL || delay_seconds == NULL || y == NULL ||
        x_len <= 0 || y_len <= 0 || samples_per_snapshot <= 0 ||
        num_snapshots <= 0 || num_paths <= 0 || fs_signal_hz <= 0.0f) {
        return -1;
    }

    for (int t = 0; t < num_snapshots; t++) {
        int seg_start = t * samples_per_snapshot;
        int seg_len = samples_per_snapshot;

        if (seg_start >= x_len) {
            break;
        }
        if (seg_start + seg_len > x_len) {
            seg_len = x_len - seg_start;
        }

        for (int l = 0; l < num_paths; l++) {
            int path_idx = t * num_paths + l;
            ch_complex_t h_l = h[path_idx];
            float d_seconds = delay_seconds[path_idx];

            if (!is_valid_path(h_l, d_seconds)) {
                continue;
            }

            int d = (int)floorf(d_seconds * fs_signal_hz + 0.5f);
            if (d < 0) {
                d = 0;
            }
            if (d > global_max_delay) {
                global_max_delay = d;
            }
            total_used_paths++;

            for (int n = 0; n < seg_len; n++) {
                int out_idx = seg_start + n + d;
                if (out_idx >= y_len) {
                    break;
                }
                y[out_idx].real += h_l.real * x[seg_start + n];
                y[out_idx].imag += h_l.imag * x[seg_start + n];
            }
        }
    }

    if (info != NULL) {
        info->max_delay_samples = global_max_delay;
        info->used_paths = total_used_paths;
    }

    return 0;
}
