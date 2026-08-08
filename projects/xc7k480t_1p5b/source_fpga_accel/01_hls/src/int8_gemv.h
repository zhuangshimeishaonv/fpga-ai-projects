#pragma once

#include <ap_int.h>

static const unsigned GEMV_LANES = 16;
static const unsigned GEMV_MAX_COLS = 512;

typedef ap_uint<128> gemv_word_t;
typedef ap_int<8> gemv_i8_t;
typedef ap_int<32> gemv_i32_t;

void int8_gemv_accel(
    const gemv_word_t *weights,
    const gemv_word_t *input,
    gemv_i32_t *output,
    unsigned rows,
    unsigned cols);

