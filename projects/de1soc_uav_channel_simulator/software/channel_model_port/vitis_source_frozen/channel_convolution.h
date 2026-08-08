#ifndef CHANNEL_CONVOLUTION_H
#define CHANNEL_CONVOLUTION_H

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    float real;
    float imag;
} ch_complex_t;

typedef struct {
    int max_delay_samples;
    int used_paths;
} ch_conv_info_t;

int channel_prepare_delays(const float *delay_seconds,
                           int num_paths,
                           float fs_signal_hz,
                           int *delay_samples,
                           int max_paths);

int channel_convolve_snapshot_real_input(const float *x,
                                         int x_len,
                                         const ch_complex_t *h,
                                         const int *delay_samples,
                                         int num_paths,
                                         ch_complex_t *y,
                                         int y_len,
                                         ch_conv_info_t *info);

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
                                          ch_conv_info_t *info);

#ifdef __cplusplus
}
#endif

#endif
