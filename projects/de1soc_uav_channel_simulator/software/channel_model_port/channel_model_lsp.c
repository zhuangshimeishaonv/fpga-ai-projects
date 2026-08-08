#include "channel_model_lsp.h"

#include <math.h>
#include <stddef.h>

int channel_model_exp_filter(const float *input,
                             int rows,
                             int cols,
                             float correlation_distance,
                             float grid_distance,
                             float *output)
{
    int row;
    int col;
    int radius;

    if (input == NULL || output == NULL || rows <= 0 || cols <= 0 ||
        correlation_distance <= 0.0f || grid_distance <= 0.0f)
        return -1;

    /*
     * Keep the operation order and double-precision libm calls used by the
     * original C expression at uavground.c:1858-1895. The assignment back to
     * float occurs only after the complete weighted sum.
     */
    radius = (int)ceil((double)correlation_distance /
                       (double)grid_distance);

    for (row = 0; row < rows; ++row) {
        for (col = 0; col < cols; ++col) {
            float weighted_sum = 0.0f;
            float weight_sum = 0.0f;
            int source_row;
            int source_col;

            for (source_row = row - radius;
                 source_row <= row + radius; ++source_row) {
                for (source_col = col - radius;
                     source_col <= col + radius; ++source_col) {
                    int delta_row;
                    int delta_col;
                    float distance;
                    float weight;

                    if (source_row < 0 || source_row >= rows ||
                        source_col < 0 || source_col >= cols)
                        continue;

                    delta_row = row - source_row;
                    delta_col = col - source_col;
                    distance = (float)sqrt(
                        (double)(delta_row * delta_row +
                                 delta_col * delta_col));
                    weight = (float)exp(
                        -(double)distance /
                        (double)correlation_distance *
                        (double)grid_distance);
                    weighted_sum +=
                        weight * input[source_row * cols + source_col];
                    weight_sum += weight;
                }
            }

            if (weight_sum != 0.0f)
                output[row * cols + col] =
                    weighted_sum / weight_sum;
        }
    }

    return 0;
}

int channel_model_corr_altitudes(const float *low_altitude,
                                 const float *high_altitude,
                                 int rows,
                                 int cols,
                                 int altitude_count,
                                 float *output)
{
    int row;
    int col;
    int altitude;

    if (low_altitude == NULL || high_altitude == NULL || output == NULL ||
        rows <= 0 || cols <= 0 || altitude_count < 2)
        return -1;

    /* Preserve uavground.c:1899-1915 indexing and float operation order. */
    for (row = 0; row < rows; ++row) {
        for (col = 0; col < cols; ++col) {
            int input_index = row * cols + col;
            int output_base =
                (row * cols + col) * altitude_count;

            for (altitude = 0;
                 altitude < altitude_count; ++altitude) {
                float high_weight =
                    (float)altitude / (float)(altitude_count - 1);
                float low_weight =
                    (float)(altitude_count - 1 - altitude) /
                    (float)(altitude_count - 1);
                output[output_base + altitude] =
                    high_altitude[input_index] * high_weight +
                    low_altitude[input_index] * low_weight;
            }
        }
    }

    return 0;
}
