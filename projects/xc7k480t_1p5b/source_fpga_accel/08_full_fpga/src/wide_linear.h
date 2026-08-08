#pragma once

#include <ap_int.h>

static const unsigned WIDE_M_LANES = 4;
static const unsigned WIDE_K_LANES = 16;
static const unsigned WIDE_OUTPUTS_PER_WORD = 16;
static const unsigned WIDE_MAX_COLS = 9216;

typedef ap_uint<512> wide_word_t;
typedef ap_uint<128> wide_input_word_t;
typedef ap_int<8> wide_i8_t;
typedef ap_int<32> wide_i32_t;

void wide_linear_4x16(
    const wide_word_t *weights,
    const wide_input_word_t *input,
    wide_word_t *output,
    unsigned rows,
    unsigned cols);
