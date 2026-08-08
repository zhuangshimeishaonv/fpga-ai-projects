#include "pl_channel_convolution.h"

#include <math.h>
#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <stdio.h>

#include "xaxidma.h"
#include "xil_cache.h"
#include "xil_io.h"
#include "xparameters.h"
#include "xstatus.h"

#define PL_CONV_MAX_X_LEN 2048
#define PL_CONV_MAX_Y_LEN 6144
#define PL_CONV_MAX_SNAPSHOTS 4
#define PL_CONV_MAX_PATHS 80
#define PL_CONV_Q15 32767.0f
#define PL_CONV_Q15_INV (1.0f / 32768.0f)
#define PL_CONV_INVALID_DELAY 0xffffu
#define PL_CONV_DMA_TIMEOUT 10000000u

#define PL_CONV_REG_CTRL 0x00u
#define PL_CONV_REG_X_LEN 0x10u
#define PL_CONV_REG_Y_LEN 0x14u
#define PL_CONV_REG_SAMPLES_PER_SNAPSHOT 0x18u
#define PL_CONV_REG_NUM_SNAPSHOTS 0x1cu
#define PL_CONV_REG_NUM_PATHS 0x20u

#if defined(XPAR_PL_CHANNEL_CONVOLVER_AXI_LITE_0_S_AXI_BASEADDR)
#define PL_CONV_BASEADDR XPAR_PL_CHANNEL_CONVOLVER_AXI_LITE_0_S_AXI_BASEADDR
#elif defined(XPAR_PL_CHANNEL_CONVOLVER_AXI_LITE_0_BASEADDR)
#define PL_CONV_BASEADDR XPAR_PL_CHANNEL_CONVOLVER_AXI_LITE_0_BASEADDR
#elif defined(XPAR_PL_CHANNEL_CONVOLVER_0_S_AXI_REG0_BASEADDR)
#define PL_CONV_BASEADDR XPAR_PL_CHANNEL_CONVOLVER_0_S_AXI_REG0_BASEADDR
#elif defined(XPAR_PL_CHANNEL_CONVOLVER_0_S_AXI_BASEADDR)
#define PL_CONV_BASEADDR XPAR_PL_CHANNEL_CONVOLVER_0_S_AXI_BASEADDR
#elif defined(XPAR_PL_CHANNEL_CONVOLVER_0_BASEADDR)
#define PL_CONV_BASEADDR XPAR_PL_CHANNEL_CONVOLVER_0_BASEADDR
#endif

#if defined(XPAR_AXIDMA_1_DEVICE_ID) || \
    defined(XPAR_AXI_DMA_CONV_DEVICE_ID) || \
    defined(XPAR_AXI_DMA_CONV_0_DEVICE_ID)
#define PL_CONV_HAS_DEDICATED_DMA 1
extern XAxiDma PlAxiDma;
#endif

#if defined(XPAR_AXI_DMA_CONV_SG_LENGTH_WIDTH)
#define PL_CONV_DMA_LENGTH_WIDTH XPAR_AXI_DMA_CONV_SG_LENGTH_WIDTH
#elif defined(XPAR_AXIDMA_1_c_sg_length_width)
#define PL_CONV_DMA_LENGTH_WIDTH XPAR_AXIDMA_1_c_sg_length_width
#else
#define PL_CONV_DMA_LENGTH_WIDTH 14
#endif

#define PL_CONV_DMA_MAX_BYTES ((1u << PL_CONV_DMA_LENGTH_WIDTH) - 1u)

static uint32_t tx_words[PL_CONV_MAX_X_LEN +
                         PL_CONV_MAX_SNAPSHOTS * PL_CONV_MAX_PATHS * 2]
                         __attribute__((aligned(64)));
static int32_t rx_words[PL_CONV_MAX_Y_LEN * 2] __attribute__((aligned(64)));

static int16_t float_to_q15(float v)
{
    if (!isfinite(v)) {
        return 0;
    }
    if (v > 0.9999695f) {
        v = 0.9999695f;
    } else if (v < -1.0f) {
        v = -1.0f;
    }
    return (int16_t)(v * PL_CONV_Q15 + (v >= 0.0f ? 0.5f : -0.5f));
}

static int is_valid_path(ch_complex_t h, float delay_seconds)
{
    return isfinite(h.real) &&
           isfinite(h.imag) &&
           isfinite(delay_seconds) &&
           (h.real != 0.0f || h.imag != 0.0f) &&
           delay_seconds > 0.0f &&
           delay_seconds < 1.0f;
}

static int wait_dma_done(int direction)
{
#ifdef PL_CONV_HAS_DEDICATED_DMA
    uint32_t guard = 0;
    while (XAxiDma_Busy(&PlAxiDma, direction)) {
        guard++;
        if (guard > PL_CONV_DMA_TIMEOUT) {
            return -1;
        }
    }
    return 0;
#else
    (void)direction;
    return -21;
#endif
}

static int reset_pl_dma(void)
{
#ifdef PL_CONV_HAS_DEDICATED_DMA
    uint32_t guard = 0;
    XAxiDma_Reset(&PlAxiDma);
    while (!XAxiDma_ResetIsDone(&PlAxiDma)) {
        guard++;
        if (guard > PL_CONV_DMA_TIMEOUT) {
            return -1;
        }
    }
    return 0;
#else
    return -21;
#endif
}

static int wait_core_done(void)
{
#ifdef PL_CONV_BASEADDR
    uint32_t guard = 0;
    while (guard++ < PL_CONV_DMA_TIMEOUT) {
        uint32_t status = Xil_In32(PL_CONV_BASEADDR + PL_CONV_REG_CTRL);
        if (status & 0x8u) {
            return -2;
        }
        if ((status & 0x2u) || ((status & 0x4u) == 0u)) {
            return 0;
        }
    }
    return -1;
#else
    return -20;
#endif
}

int pl_channel_convolve_segmented_q15(const float *x,
                                      const ch_complex_t *h,
                                      const float *delay_seconds,
                                      int num_snapshots,
                                      int num_paths,
                                      int samples_per_snapshot,
                                      float fs_signal_hz,
                                      ch_complex_t *y_pl,
                                      int y_len,
                                      pl_conv_stats_t *stats)
{
#ifndef PL_CONV_BASEADDR
    (void)x;
    (void)h;
    (void)delay_seconds;
    (void)num_snapshots;
    (void)num_paths;
    (void)samples_per_snapshot;
    (void)fs_signal_hz;
    (void)y_pl;
    (void)y_len;
    if (stats != NULL) {
        memset(stats, 0, sizeof(*stats));
    }
    return -20;
#elif !defined(PL_CONV_HAS_DEDICATED_DMA)
    (void)x;
    (void)h;
    (void)delay_seconds;
    (void)num_snapshots;
    (void)num_paths;
    (void)samples_per_snapshot;
    (void)fs_signal_hz;
    (void)y_pl;
    (void)y_len;
    if (stats != NULL) {
        memset(stats, 0, sizeof(*stats));
    }
    return -21;
#else
    int x_len;
    int total_paths;
    int tx_count;
    int used_paths = 0;
    int invalid_paths = 0;
    int clipped_delay_paths = 0;
    int max_delay_samples = 0;
    float h_abs_max = 0.0f;
    float h_scale = 1.0f;

    if (x == NULL || h == NULL || delay_seconds == NULL || y_pl == NULL ||
        num_snapshots <= 0 || num_paths <= 0 || samples_per_snapshot <= 0 ||
        fs_signal_hz <= 0.0f || y_len <= 0) {
        return -1;
    }
    if (num_snapshots > PL_CONV_MAX_SNAPSHOTS ||
        num_paths > PL_CONV_MAX_PATHS) {
        return -2;
    }

    x_len = num_snapshots * samples_per_snapshot;
    total_paths = num_snapshots * num_paths;
    if (x_len > PL_CONV_MAX_X_LEN || y_len > PL_CONV_MAX_Y_LEN) {
        return -3;
    }

    memset(tx_words, 0, sizeof(tx_words));
    memset(rx_words, 0, sizeof(rx_words));
    for (int i = 0; i < y_len; i++) {
        y_pl[i].real = 0.0f;
        y_pl[i].imag = 0.0f;
    }

    for (int i = 0; i < x_len; i++) {
        int16_t xq = float_to_q15(x[i]);
        tx_words[i] = (uint16_t)xq;
    }

    for (int i = 0; i < total_paths; i++) {
        float ar = fabsf(h[i].real);
        float ai = fabsf(h[i].imag);
        if (isfinite(ar) && ar > h_abs_max) {
            h_abs_max = ar;
        }
        if (isfinite(ai) && ai > h_abs_max) {
            h_abs_max = ai;
        }
    }
    if (h_abs_max > 0.95f) {
        h_scale = h_abs_max / 0.95f;
    }

    for (int i = 0; i < total_paths; i++) {
        int16_t hr = float_to_q15(h[i].real / h_scale);
        int16_t hi = float_to_q15(h[i].imag / h_scale);
        tx_words[x_len + i] = ((uint32_t)(uint16_t)hi << 16) | (uint16_t)hr;
    }

    for (int t = 0; t < num_snapshots; t++) {
        float min_delay = 1.0f;
        int has_valid_delay = 0;
        for (int l = 0; l < num_paths; l++) {
            int idx = t * num_paths + l;
            if (is_valid_path(h[idx], delay_seconds[idx])) {
                if (!has_valid_delay || delay_seconds[idx] < min_delay) {
                    min_delay = delay_seconds[idx];
                    has_valid_delay = 1;
                }
            }
        }

        for (int l = 0; l < num_paths; l++) {
            int idx = t * num_paths + l;
            uint16_t dq = PL_CONV_INVALID_DELAY;
            if (has_valid_delay && is_valid_path(h[idx], delay_seconds[idx])) {
                float relative_delay = delay_seconds[idx] - min_delay;
                int ds = (int)floorf(relative_delay * fs_signal_hz + 0.5f);
                if (ds >= 0 && ds < (int)PL_CONV_INVALID_DELAY) {
                    dq = (uint16_t)ds;
                    used_paths++;
                    if (ds > max_delay_samples) {
                        max_delay_samples = ds;
                    }
                } else {
                    clipped_delay_paths++;
                }
            } else {
                invalid_paths++;
            }
            tx_words[x_len + total_paths + idx] = dq;
        }
    }

    tx_count = x_len + total_paths + total_paths;
    {
        uint32_t tx_bytes = (uint32_t)tx_count * (uint32_t)sizeof(tx_words[0]);
        uint32_t rx_bytes = (uint32_t)y_len * 2u * (uint32_t)sizeof(rx_words[0]);
        if (tx_bytes > PL_CONV_DMA_MAX_BYTES || rx_bytes > PL_CONV_DMA_MAX_BYTES) {
            printf("PL_CONV_DMA_LIMIT tx_bytes=%lu rx_bytes=%lu max_bytes=%lu length_width=%d\n",
                   (unsigned long)tx_bytes,
                   (unsigned long)rx_bytes,
                   (unsigned long)PL_CONV_DMA_MAX_BYTES,
                   PL_CONV_DMA_LENGTH_WIDTH);
            return -22;
        }
    }

    printf("PL_CONV_TX x0_7=%08lx,%08lx,%08lx,%08lx,%08lx,%08lx,%08lx,%08lx h0_3=%08lx,%08lx,%08lx,%08lx d0_3=%08lx,%08lx,%08lx,%08lx tx_count=%d\n",
           (unsigned long)tx_words[0],
           (unsigned long)tx_words[1],
           (unsigned long)tx_words[2],
           (unsigned long)tx_words[3],
           (unsigned long)tx_words[4],
           (unsigned long)tx_words[5],
           (unsigned long)tx_words[6],
           (unsigned long)tx_words[7],
           (unsigned long)tx_words[x_len + 0],
           (unsigned long)((total_paths > 1) ? tx_words[x_len + 1] : 0),
           (unsigned long)((total_paths > 2) ? tx_words[x_len + 2] : 0),
           (unsigned long)((total_paths > 3) ? tx_words[x_len + 3] : 0),
           (unsigned long)tx_words[x_len + total_paths + 0],
           (unsigned long)((total_paths > 1) ? tx_words[x_len + total_paths + 1] : 0),
           (unsigned long)((total_paths > 2) ? tx_words[x_len + total_paths + 2] : 0),
           (unsigned long)((total_paths > 3) ? tx_words[x_len + total_paths + 3] : 0),
           tx_count);
    fflush(stdout);

    Xil_DCacheFlushRange((UINTPTR)tx_words, tx_count * sizeof(tx_words[0]));
    Xil_DCacheFlushRange((UINTPTR)rx_words, y_len * 2 * sizeof(rx_words[0]));
    Xil_DCacheInvalidateRange((UINTPTR)rx_words, y_len * 2 * sizeof(rx_words[0]));

    Xil_Out32(PL_CONV_BASEADDR + PL_CONV_REG_X_LEN, (uint32_t)x_len);
    Xil_Out32(PL_CONV_BASEADDR + PL_CONV_REG_Y_LEN, (uint32_t)y_len);
    Xil_Out32(PL_CONV_BASEADDR + PL_CONV_REG_SAMPLES_PER_SNAPSHOT,
              (uint32_t)samples_per_snapshot);
    Xil_Out32(PL_CONV_BASEADDR + PL_CONV_REG_NUM_SNAPSHOTS,
              (uint32_t)num_snapshots);
    Xil_Out32(PL_CONV_BASEADDR + PL_CONV_REG_NUM_PATHS, (uint32_t)num_paths);

    printf("PL_CONV_REGS x_len=%lu y_len=%lu sps=%lu snaps=%lu paths=%lu ctrl=0x%08lx\n",
           (unsigned long)Xil_In32(PL_CONV_BASEADDR + PL_CONV_REG_X_LEN),
           (unsigned long)Xil_In32(PL_CONV_BASEADDR + PL_CONV_REG_Y_LEN),
           (unsigned long)Xil_In32(PL_CONV_BASEADDR + PL_CONV_REG_SAMPLES_PER_SNAPSHOT),
           (unsigned long)Xil_In32(PL_CONV_BASEADDR + PL_CONV_REG_NUM_SNAPSHOTS),
           (unsigned long)Xil_In32(PL_CONV_BASEADDR + PL_CONV_REG_NUM_PATHS),
           (unsigned long)Xil_In32(PL_CONV_BASEADDR + PL_CONV_REG_CTRL));
    fflush(stdout);

    if (reset_pl_dma() != 0) {
        return -23;
    }

    if (XAxiDma_SimpleTransfer(&PlAxiDma, (UINTPTR)rx_words,
                               y_len * 2 * sizeof(rx_words[0]),
                               XAXIDMA_DEVICE_TO_DMA) != XST_SUCCESS) {
        return -4;
    }

    Xil_Out32(PL_CONV_BASEADDR + PL_CONV_REG_CTRL, 1u);

    if (XAxiDma_SimpleTransfer(&PlAxiDma, (UINTPTR)tx_words,
                               tx_count * sizeof(tx_words[0]),
                               XAXIDMA_DMA_TO_DEVICE) != XST_SUCCESS) {
        return -5;
    }

    if (wait_dma_done(XAXIDMA_DMA_TO_DEVICE) != 0) {
        return -6;
    }
    if (wait_dma_done(XAXIDMA_DEVICE_TO_DMA) != 0) {
        return -7;
    }
    if (wait_core_done() != 0) {
        return -8;
    }

    Xil_DCacheInvalidateRange((UINTPTR)rx_words, y_len * 2 * sizeof(rx_words[0]));
    {
        int32_t raw_min = rx_words[0];
        int32_t raw_max = rx_words[0];
        for (int i = 1; i < y_len * 2; i++) {
            if (rx_words[i] < raw_min) {
                raw_min = rx_words[i];
            }
            if (rx_words[i] > raw_max) {
                raw_max = rx_words[i];
            }
        }
        printf("PL_CONV_RAW min=%ld max=%ld first8=%ld,%ld,%ld,%ld,%ld,%ld,%ld,%ld\n",
               (long)raw_min, (long)raw_max,
               (long)rx_words[0], (long)rx_words[1],
               (long)rx_words[2], (long)rx_words[3],
               (long)rx_words[4], (long)rx_words[5],
               (long)rx_words[6], (long)rx_words[7]);
        fflush(stdout);
    }
    for (int i = 0; i < y_len; i++) {
        y_pl[i].real = ((float)rx_words[2 * i]) * PL_CONV_Q15_INV * h_scale;
        y_pl[i].imag = ((float)rx_words[2 * i + 1]) * PL_CONV_Q15_INV * h_scale;
    }

    if (stats != NULL) {
        memset(stats, 0, sizeof(*stats));
        stats->used_paths = used_paths;
        stats->invalid_paths = invalid_paths;
        stats->clipped_delay_paths = clipped_delay_paths;
        stats->max_delay_samples = max_delay_samples;
        stats->h_scale = h_scale;
    }

    return 0;
#endif
}

int pl_channel_convolution_selftest(void)
{
#ifndef PL_CONV_BASEADDR
    printf("PL_SELFTEST_ERROR no_baseaddr\n");
    return -20;
#elif !defined(PL_CONV_HAS_DEDICATED_DMA)
    printf("PL_SELFTEST_ERROR no_dma\n");
    return -21;
#else
    enum {
        SELF_X_LEN = 32,
        SELF_Y_LEN = 40,
        SELF_MAX_SNAPSHOTS = 2,
        SELF_MAX_PATHS = 2,
        SELF_SPS = 32
    };
    static float x[SELF_X_LEN];
    static ch_complex_t h[SELF_MAX_SNAPSHOTS * SELF_MAX_PATHS];
    static float d[SELF_MAX_SNAPSHOTS * SELF_MAX_PATHS];
    static ch_complex_t y[SELF_Y_LEN];
    pl_conv_stats_t stats;
    float max_err_all = 0.0f;
    int fail_count = 0;

    printf("PL_SELFTEST_START\n");
    for (int test = 0; test < 3; test++) {
        int snapshots = 1;
        int paths = (test == 2) ? 2 : 1;
        float max_err = 0.0f;

        for (int i = 0; i < SELF_X_LEN; i++) {
            x[i] = (i & 1) ? 1.0f : 0.0f;
        }
        for (int i = 0; i < SELF_MAX_SNAPSHOTS * SELF_MAX_PATHS; i++) {
            h[i].real = 0.0f;
            h[i].imag = 0.0f;
            d[i] = 2.0f;
        }
        for (int i = 0; i < SELF_Y_LEN; i++) {
            y[i].real = 0.0f;
            y[i].imag = 0.0f;
        }

        if (test == 0) {
            h[0].real = 0.5f;
            h[0].imag = 0.0f;
            d[0] = 1.0e-9f;
        } else if (test == 1) {
            h[0].real = 0.5f;
            h[0].imag = 0.0f;
            d[0] = 5.0e-9f; // relative delay rounds to 0 after min-delay removal.
        } else {
            h[0].real = 0.5f;
            h[0].imag = 0.0f;
            d[0] = 1.0e-9f;
            h[1].real = 0.25f;
            h[1].imag = -0.125f;
            d[1] = 5.0e-9f; // 2 samples after min-delay removal at 500 MHz.
        }

        int rc = pl_channel_convolve_segmented_q15(x, h, d,
                                                   snapshots, paths,
                                                   SELF_SPS, 500000000.0f,
                                                   y, SELF_Y_LEN, &stats);
        if (rc != 0) {
            printf("PL_SELFTEST_ERROR test=%d rc=%d\n", test, rc);
            fail_count++;
            continue;
        }

        for (int i = 0; i < SELF_Y_LEN; i++) {
            float expected_r = 0.0f;
            float expected_i = 0.0f;
            if (test == 0 || test == 1) {
                expected_r = (i < SELF_X_LEN && (i & 1)) ? 0.5f : 0.0f;
            } else {
                if (i < SELF_X_LEN && (i & 1)) {
                    expected_r += 0.5f;
                }
                if (i >= 2 && i - 2 < SELF_X_LEN && ((i - 2) & 1)) {
                    expected_r += 0.25f;
                    expected_i += -0.125f;
                }
            }
            float er = fabsf(y[i].real - expected_r);
            float ei = fabsf(y[i].imag - expected_i);
            if (er > max_err) {
                max_err = er;
            }
            if (ei > max_err) {
                max_err = ei;
            }
        }

        if (max_err > max_err_all) {
            max_err_all = max_err;
        }
        if (max_err > 2.0e-3f) {
            fail_count++;
        }

        printf("PL_SELFTEST_STATS test=%d paths=%d used_paths=%d invalid_paths=%d max_delay=%d h_scale=%.9f max_err=%.9e\n",
               test, paths, stats.used_paths, stats.invalid_paths,
               stats.max_delay_samples, stats.h_scale, max_err);
        printf("PL_SELFTEST_Y_FIRST test=%d\n", test);
        for (int i = 0; i < 12 && i < SELF_Y_LEN; i++) {
            float expected_r = 0.0f;
            float expected_i = 0.0f;
            if (test == 0 || test == 1) {
                expected_r = (i < SELF_X_LEN && (i & 1)) ? 0.5f : 0.0f;
            } else {
                if (i < SELF_X_LEN && (i & 1)) {
                    expected_r += 0.5f;
                }
                if (i >= 2 && i - 2 < SELF_X_LEN && ((i - 2) & 1)) {
                    expected_r += 0.25f;
                    expected_i += -0.125f;
                }
            }
            printf("y[%d]=%.9f %.9f expected=%.3f %.3f\n",
                   i, y[i].real, y[i].imag, expected_r, expected_i);
        }
    }
    printf("PL_SELFTEST_END\n");
    fflush(stdout);
    return fail_count == 0 ? 0 : -30;
#endif
}

void pl_channel_compare_outputs(const ch_complex_t *ref,
                                const ch_complex_t *test,
                                int len,
                                pl_conv_stats_t *stats)
{
    double err2_sum = 0.0;
    double ref2_sum = 0.0;
    double max_abs_err = 0.0;

    if (ref == NULL || test == NULL || stats == NULL || len <= 0) {
        return;
    }

    for (int i = 0; i < len; i++) {
        double er = (double)test[i].real - (double)ref[i].real;
        double ei = (double)test[i].imag - (double)ref[i].imag;
        double rr = (double)ref[i].real;
        double ri = (double)ref[i].imag;
        double eabs = sqrt(er * er + ei * ei);
        err2_sum += er * er + ei * ei;
        ref2_sum += rr * rr + ri * ri;
        if (eabs > max_abs_err) {
            max_abs_err = eabs;
        }
    }

    stats->max_abs_err = (float)max_abs_err;
    stats->rmse = (float)sqrt(err2_sum / (double)len);
    stats->nmse_db = (float)(10.0 * log10((err2_sum + 1.0e-30) /
                                          (ref2_sum + 1.0e-30)));
}
