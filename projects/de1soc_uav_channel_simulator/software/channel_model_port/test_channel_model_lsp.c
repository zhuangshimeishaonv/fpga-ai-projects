#include "channel_model_lsp.h"

#include <math.h>
#include <stdio.h>

static int close_enough(float a, float b)
{
    float difference = fabsf(a - b);
    float scale = fmaxf(fabsf(a), fabsf(b));
    return difference <= 1.0e-6f * (1.0f + scale);
}

int main(void)
{
    const float input[9] = {
        1.0f, 2.0f, 3.0f,
        4.0f, 5.0f, 6.0f,
        7.0f, 8.0f, 9.0f
    };
    const float low[4] = {1.0f, 3.0f, 5.0f, 7.0f};
    const float high[4] = {9.0f, 7.0f, 5.0f, 3.0f};
    float filtered[9] = {0.0f};
    float altitude[12] = {0.0f};
    int i;

    if (channel_model_exp_filter(
            input, 3, 3, 2.0f, 1.0f, filtered) != 0)
        return 1;

    /* Symmetric source values must preserve the center value. */
    if (!close_enough(filtered[4], 5.0f))
        return 2;
    for (i = 0; i < 9; ++i) {
        if (!isfinite(filtered[i]))
            return 3;
    }

    if (channel_model_corr_altitudes(
            low, high, 2, 2, 3, altitude) != 0)
        return 4;
    for (i = 0; i < 4; ++i) {
        if (!close_enough(altitude[i * 3], low[i]) ||
            !close_enough(altitude[i * 3 + 1],
                          0.5f * (low[i] + high[i])) ||
            !close_enough(altitude[i * 3 + 2], high[i]))
            return 5;
    }

    puts("PASS channel_model_lsp");
    return 0;
}
