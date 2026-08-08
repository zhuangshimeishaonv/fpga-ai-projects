#pragma once

#include <ap_int.h>

static const unsigned BATCH_M_LANES = 4;
static const unsigned BATCH_K_LANES = 16;
static const unsigned BATCH_T_LANES = 8;
static const unsigned BATCH_OUTPUTS_PER_WORD = 16;
static const unsigned BATCH_MAX_COLS = 9216;

typedef ap_uint<512> batch_wide_word_t;
typedef ap_uint<128> batch_input_word_t;
typedef ap_int<8> batch_i8_t;
typedef ap_int<32> batch_i32_t;

// Weights are tiled [row_tile][k_tile][m_lane][k_lane]. Each 512-bit
// weight beat contains one 4x16 INT8 tile. Inputs and outputs are token-major.
void batch_linear_4x16x8(
    const batch_wide_word_t *weights,
    const batch_input_word_t *input,
    batch_wide_word_t *output,
    unsigned rows,
    unsigned cols,
    unsigned tokens);
