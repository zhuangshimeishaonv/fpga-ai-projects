#ifndef CHANNEL_MODEL_LSP_H
#define CHANNEL_MODEL_LSP_H

/*
 * CPU reference for the large-scale-parameter stages in the authoritative
 * Vitis uavground.c (Exp_filter and Corr_Altitudes).
 *
 * These functions are kept independent from Ethernet and FPGA drivers so the
 * ARM implementation and each PL replacement can be compared against exactly
 * the same stage boundary.
 */

int channel_model_exp_filter(const float *input,
                             int rows,
                             int cols,
                             float correlation_distance,
                             float grid_distance,
                             float *output);

int channel_model_corr_altitudes(const float *low_altitude,
                                 const float *high_altitude,
                                 int rows,
                                 int cols,
                                 int altitude_count,
                                 float *output);

#endif
