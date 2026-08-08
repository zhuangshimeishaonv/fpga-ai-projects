#include "qwen2g_decode.h"

#include "approx_luts.h"
#ifdef QWEN2G_LAYOUT_29
#include "qwen2g_layout_29.h"
#else
#include "qwen2g_layout.h"
#endif

static const unsigned HIDDEN = 1536;
static const unsigned INTERMEDIATE = 8960;
static const unsigned QKV_ROWS = 2048;
static const unsigned Q_HEADS = 12;
static const unsigned KV_HEADS = 2;
static const unsigned HEAD_DIM = 128;
static const unsigned CONTEXT = 4096;
static const unsigned VOCAB = 151936;
static const unsigned K_LANES = 16;
static const unsigned M_LANES = 4;
static const unsigned BATCH_TOKENS = 8;
#ifdef QWEN2G_FULL_TOKEN_LANES
static const unsigned LINEAR_TOKEN_LANES = BATCH_TOKENS;
#else
static const unsigned LINEAR_TOKEN_LANES = 4;
#endif
static const unsigned NONLINEAR_TOKEN_LANES = 4;
static const unsigned WEIGHT_SCALE_BITS = 19;
static const unsigned ACTIVATION_BITS = 24;
static const unsigned KV_LANE_BITS = 24;
static const unsigned KV_WORD_SHIFT = 6;
static const unsigned ATTENTION_SCORE_BITS = 22;
static const unsigned KV_GROUPS = HEAD_DIM / K_LANES;
static const unsigned MAX_LINEAR_COLS = 8960;
static const unsigned MAX_LINEAR_ROWS = 2 * INTERMEDIATE;
static const ap_uint<32> NO_BIAS = 0xFFFFFFFFU;
static const ap_uint<32> ATTN_SCALE_Q20 = 92682U;

typedef ap_int<8> i8_t;
typedef ap_int<32> i32_t;
typedef ap_int<64> i64_t;
typedef ap_int<ATTENTION_SCORE_BITS> attention_score_t;
typedef ap_uint<WEIGHT_SCALE_BITS> weight_scale_q24_t;
typedef ap_uint<36> requant_q24_t;

static const attention_score_t ATTENTION_SCORE_MINIMUM =
    -((i64_t)1 << (ATTENTION_SCORE_BITS - 1));
static const attention_score_t ATTENTION_SCORE_MAXIMUM =
    ((i64_t)1 << (ATTENTION_SCORE_BITS - 1)) - 1;

static qwen2g_q10_t saturate_q10(i64_t value) {
#pragma HLS INLINE
    static const i64_t maximum = ((i64_t)1 << (ACTIVATION_BITS - 1)) - 1;
    static const i64_t minimum = -((i64_t)1 << (ACTIVATION_BITS - 1));
    if (value > maximum) return (qwen2g_q10_t)maximum;
    if (value < minimum) return (qwen2g_q10_t)minimum;
    return (qwen2g_q10_t)value;
}

static i64_t round_shift(i64_t value, unsigned shift) {
#pragma HLS INLINE
    if (shift == 0) return value;
    const bool negative = value < 0;
    ap_uint<64> magnitude = negative ? (ap_uint<64>)(-value) : (ap_uint<64>)value;
    magnitude = (magnitude + ((ap_uint<64>)1 << (shift - 1))) >> shift;
    const i64_t rounded = (i64_t)magnitude;
    if (negative) return (i64_t)(-rounded);
    return rounded;
}

static i64_t round_shift65(ap_int<65> value, unsigned shift) {
#pragma HLS INLINE
    if (shift == 0) return (i64_t)value;
    const bool negative = value < 0;
    ap_uint<65> magnitude = negative
        ? (ap_uint<65>)(-value) : (ap_uint<65>)value;
    magnitude = (magnitude + ((ap_uint<65>)1 << (shift - 1))) >> shift;
    const i64_t rounded = (i64_t)magnitude;
    return negative ? (i64_t)(-rounded) : rounded;
}

static weight_scale_q24_t narrow_weight_scale(ap_uint<32> raw_scale) {
#pragma HLS INLINE
    return (weight_scale_q24_t)raw_scale;
}

static qwen2g_q10_t dequantize_embedding(
    i8_t value,
    ap_uint<32> raw_scale_q24) {
#pragma HLS INLINE
    const weight_scale_q24_t scale_q24 =
        narrow_weight_scale(raw_scale_q24);
    const ap_int<28> product = (ap_int<28>)value * scale_q24;
#pragma HLS BIND_OP variable=product op=mul impl=dsp latency=2
    const bool negative = product < 0;
    ap_uint<28> magnitude = negative
        ? (ap_uint<28>)(-product) : (ap_uint<28>)product;
    const ap_uint<24> rounded = (magnitude + (1U << 13)) >> 14;
    return negative ? (qwen2g_q10_t)(-(ap_int<24>)rounded)
                    : (qwen2g_q10_t)rounded;
}

static requant_q24_t make_requant_q24(
    ap_uint<24> input_max,
    ap_uint<32> raw_weight_scale_q24) {
#pragma HLS INLINE
    const weight_scale_q24_t weight_scale_q24 =
        narrow_weight_scale(raw_weight_scale_q24);
    const ap_uint<43> numerator =
        (ap_uint<43>)input_max * weight_scale_q24;
#pragma HLS BIND_OP variable=numerator op=mul impl=dsp latency=2
    return (requant_q24_t)((numerator + 63) / 127);
}

static i64_t requantize_accumulator(
    i32_t accumulator,
    ap_uint<24> input_max,
    ap_uint<32> raw_weight_scale_q24) {
#pragma HLS INLINE
    const requant_q24_t requant_q24 =
        make_requant_q24(input_max, raw_weight_scale_q24);
    // INT8 dot products are bounded by 29 signed bits for cols <= 8960.
    const ap_int<29> narrow_accumulator = (ap_int<29>)accumulator;
    const ap_int<65> scaled = narrow_accumulator * requant_q24;
#pragma HLS BIND_OP variable=scaled op=mul impl=dsp latency=3
    return round_shift65(scaled, 24);
}

static i64_t divide_round(i64_t numerator, ap_uint<48> denominator) {
#pragma HLS INLINE off
    if (denominator == 0) return 0;
    const bool negative = numerator < 0;
    ap_uint<64> magnitude = negative ? (ap_uint<64>)(-numerator) : (ap_uint<64>)numerator;
    const ap_uint<64> quotient = (magnitude + denominator / 2) / denominator;
    const i64_t signed_quotient = (i64_t)quotient;
    if (negative) return (i64_t)(-signed_quotient);
    return signed_quotient;
}

static unsigned highest_set_bit(ap_uint<64> value) {
#pragma HLS INLINE off
    unsigned result = 0;
    bool found = false;
find_msb:
    for (int bit = 63; bit >= 0; --bit) {
#pragma HLS PIPELINE II=1
        if (!found && value[bit]) {
            result = (unsigned)bit;
            found = true;
        }
    }
    return result;
}

static ap_uint<32> reciprocal_sqrt_q20(ap_uint<64> value_q20) {
#pragma HLS INLINE off
    if (value_q20 == 0) return 0xFFFFFFFFU;
    const unsigned msb = highest_set_bit(value_q20);
    ap_uint<8> index = msb >= 8
        ? (ap_uint<8>)(value_q20 >> (msb - 8))
        : (ap_uint<8>)(value_q20 << (8 - msb));
    ap_uint<64> base_q22 = INV_SQRT_MANTISSA_Q22[index];
    const int exponent = (int)msb - 20;
    int half_exponent;
    bool odd_exponent;
    if (exponent >= 0) {
        half_exponent = exponent / 2;
        odd_exponent = (exponent & 1) != 0;
    } else {
        const int magnitude = -exponent;
        half_exponent = -(magnitude / 2);
        odd_exponent = (magnitude & 1) != 0;
        if (odd_exponent) --half_exponent;
    }
    if (odd_exponent) {
        static const ap_uint<17> INV_SQRT2_Q16 = 46341;
        base_q22 = (base_q22 * INV_SQRT2_Q16 + 32768) >> 16;
    }
    ap_uint<64> result_q20 = (base_q22 + 2) >> 2;
    if (half_exponent > 0) {
        result_q20 >>= half_exponent;
    } else if (half_exponent < 0) {
        const unsigned left = (unsigned)(-half_exponent);
        if (left >= 32 || result_q20 > (0xFFFFFFFFULL >> left)) return 0xFFFFFFFFU;
        result_q20 <<= left;
    }
    if (result_q20 > 0xFFFFFFFFULL) return 0xFFFFFFFFU;
    return (ap_uint<32>)result_q20;
}

static ap_uint<25> exp_neg_q24(ap_uint<13> distance_q8) {
#pragma HLS INLINE
    if (distance_q8 >= 4096) return EXP_NEG_Q24[256];
    const ap_uint<8> index = distance_q8 >> 4;
    const ap_uint<4> fraction = distance_q8.range(3, 0);
    const ap_uint<25> y0 = EXP_NEG_Q24[index];
    const ap_uint<25> y1 = EXP_NEG_Q24[index + 1];
    return y0 - (ap_uint<25>)(((y0 - y1) * fraction + 8) >> 4);
}

static ap_uint<16> sigmoid_q16(qwen2g_q10_t x) {
#pragma HLS INLINE
    const ap_int<25> raw = x;
    if (raw <= -8192) return SIGMOID_Q16[0];
    if (raw >= 8192) return SIGMOID_Q16[256];
    const ap_uint<15> offset = (ap_uint<15>)(raw + 8192);
    const ap_uint<8> index = offset >> 6;
    const ap_uint<6> fraction = offset.range(5, 0);
    const ap_uint<16> y0 = SIGMOID_Q16[index];
    const ap_uint<16> y1 = SIGMOID_Q16[index + 1];
    return y0 + (ap_uint<16>)((((ap_uint<17>)y1 - y0) * fraction + 32) >> 6);
}

static i8_t get_weight(qwen2g_weight_word_t word, unsigned lane) {
#pragma HLS INLINE
    return (i8_t)word.range(lane * 8 + 7, lane * 8);
}

static ap_uint<128> select_weight_row(
    qwen2g_weight_word_t word,
    ap_uint<2> row_lane) {
#pragma HLS INLINE
    switch (row_lane) {
    case 0: return word.range(127, 0);
    case 1: return word.range(255, 128);
    case 2: return word.range(383, 256);
    default: return word.range(511, 384);
    }
}

static i32_t reduce16(i32_t values[K_LANES]) {
#pragma HLS INLINE
    i32_t l8[8];
    i32_t l4[4];
    i32_t l2[2];
#pragma HLS ARRAY_PARTITION variable=l8 complete
#pragma HLS ARRAY_PARTITION variable=l4 complete
#pragma HLS ARRAY_PARTITION variable=l2 complete
    for (unsigned i = 0; i < 8; ++i) {
#pragma HLS UNROLL
        l8[i] = values[2 * i] + values[2 * i + 1];
    }
    for (unsigned i = 0; i < 4; ++i) {
#pragma HLS UNROLL
        l4[i] = l8[2 * i] + l8[2 * i + 1];
    }
    for (unsigned i = 0; i < 2; ++i) {
#pragma HLS UNROLL
        l2[i] = l4[2 * i] + l4[2 * i + 1];
    }
    return l2[0] + l2[1];
}

static ap_uint<24> quantize_input(
    const qwen2g_q10_t *input,
    i8_t input_q[MAX_LINEAR_COLS],
    unsigned length) {
#pragma HLS INLINE off
    ap_uint<24> maximum = 0;
find_input_max:
    for (unsigned i = 0; i < length; ++i) {
#pragma HLS PIPELINE II=1
        const ap_int<25> value = input[i];
        const ap_uint<24> magnitude = value < 0
            ? (ap_uint<24>)(-value) : (ap_uint<24>)value;
        if (magnitude > maximum) maximum = magnitude;
    }
    if (maximum == 0) maximum = 1;
    const ap_uint<32> reciprocal_q24 =
        (((ap_uint<48>)127 << 24) + maximum / 2) / maximum;
quantize_values:
    for (unsigned i = 0; i < length; ++i) {
#pragma HLS PIPELINE II=1
        i64_t value = round_shift((i64_t)input[i] * reciprocal_q24, 24);
        if (value > 127) value = 127;
        if (value < -127) value = -127;
        input_q[i] = (i8_t)value;
    }
    return maximum;
}

static void linear_q10(
    const qwen2g_weight_word_t *weights,
    const ap_uint<32> *scales_q24,
    const ap_int<16> *params_q16,
    const qwen2g_q10_t *input,
    qwen2g_q10_t *output,
    const qwen2g_matrix_layout_t &layout) {
#pragma HLS INLINE off
    i8_t input_q[MAX_LINEAR_COLS];
#pragma HLS ARRAY_PARTITION variable=input_q cyclic factor=K_LANES
    const unsigned rows = (unsigned)layout.rows;
    const unsigned cols = (unsigned)layout.cols;
    const unsigned k_tiles = (cols + K_LANES - 1) / K_LANES;
    const unsigned row_tiles = (rows + M_LANES - 1) / M_LANES;
    const ap_uint<24> input_max = quantize_input(input, input_q, cols);
    const unsigned weight_word_base = (unsigned)layout.weight_offset >> 6;
    const unsigned scale_base = (unsigned)layout.scale_offset >> 2;
    const unsigned bias_base = (unsigned)layout.bias_offset >> 1;

linear_row_tiles:
    for (unsigned row_tile = 0; row_tile < row_tiles; ++row_tile) {
        i32_t lane_acc[M_LANES][K_LANES];
#pragma HLS ARRAY_PARTITION variable=lane_acc complete dim=0
        for (unsigned m = 0; m < M_LANES; ++m) {
#pragma HLS UNROLL
            for (unsigned k = 0; k < K_LANES; ++k) {
#pragma HLS UNROLL
                lane_acc[m][k] = 0;
            }
        }
    linear_k_tiles:
        for (unsigned k_tile = 0; k_tile < k_tiles; ++k_tile) {
#pragma HLS PIPELINE II=1
            const qwen2g_weight_word_t packed =
                weights[weight_word_base + row_tile * k_tiles + k_tile];
            for (unsigned m = 0; m < M_LANES; ++m) {
#pragma HLS UNROLL
                for (unsigned k = 0; k < K_LANES; ++k) {
#pragma HLS UNROLL
                    const unsigned col = k_tile * K_LANES + k;
                    const i8_t x = col < cols ? input_q[col] : (i8_t)0;
                    const i8_t w = get_weight(packed, m * K_LANES + k);
                    const ap_int<16> product = x * w;
#pragma HLS BIND_OP variable=product op=mul impl=dsp
                    lane_acc[m][k] += product;
                }
            }
        }
        for (unsigned m = 0; m < M_LANES; ++m) {
#pragma HLS UNROLL
            const unsigned row = row_tile * M_LANES + m;
            if (row < rows) {
                const i32_t accumulator = reduce16(lane_acc[m]);
                i64_t value = requantize_accumulator(
                    accumulator, input_max, scales_q24[scale_base + row]);
                if (layout.bias_offset != NO_BIAS) value += params_q16[bias_base + row];
                output[row] = saturate_q10(value);
            }
        }
    }
}

static void batch_quantize_input(
    const qwen2g_q10_t input[BATCH_TOKENS][MAX_LINEAR_COLS],
    i8_t output[BATCH_TOKENS][MAX_LINEAR_COLS],
    unsigned cols,
    unsigned active_tokens,
    ap_uint<24> maximum[BATCH_TOKENS]) {
#pragma HLS INLINE off
#pragma HLS ARRAY_PARTITION variable=maximum cyclic factor=LINEAR_TOKEN_LANES
    for (unsigned token_group = 0;
         token_group < BATCH_TOKENS / LINEAR_TOKEN_LANES;
         ++token_group) {
        for (unsigned lane = 0; lane < LINEAR_TOKEN_LANES; ++lane) {
#pragma HLS UNROLL
            maximum[token_group * LINEAR_TOKEN_LANES + lane] = 0;
        }
    }
batch_find_input_max:
    for (unsigned col = 0; col < cols; ++col) {
        for (unsigned token_group = 0;
             token_group < BATCH_TOKENS / LINEAR_TOKEN_LANES;
             ++token_group) {
#pragma HLS PIPELINE II=1
            for (unsigned lane = 0; lane < LINEAR_TOKEN_LANES; ++lane) {
#pragma HLS UNROLL
                const unsigned token =
                    token_group * LINEAR_TOKEN_LANES + lane;
                ap_int<25> value = input[token][col];
                ap_uint<24> magnitude = value < 0 ? (ap_uint<24>)(-value)
                                                        : (ap_uint<24>)value;
                if (token < active_tokens && magnitude > maximum[token]) {
                    maximum[token] = magnitude;
                }
            }
        }
    }

    ap_uint<32> reciprocal_q24[BATCH_TOKENS];
#pragma HLS ARRAY_PARTITION variable=reciprocal_q24 cyclic factor=LINEAR_TOKEN_LANES
    for (unsigned token_group = 0;
         token_group < BATCH_TOKENS / LINEAR_TOKEN_LANES;
         ++token_group) {
        for (unsigned lane = 0; lane < LINEAR_TOKEN_LANES; ++lane) {
#pragma HLS UNROLL
            const unsigned token = token_group * LINEAR_TOKEN_LANES + lane;
            reciprocal_q24[token] = maximum[token] == 0
                ? (ap_uint<32>)0
                : (ap_uint<32>)(((ap_uint<48>)127 << 24) / maximum[token]);
        }
    }
batch_quantize_values:
    for (unsigned col = 0; col < cols; ++col) {
        for (unsigned token_group = 0;
             token_group < BATCH_TOKENS / LINEAR_TOKEN_LANES;
             ++token_group) {
#pragma HLS PIPELINE II=1
            for (unsigned lane = 0; lane < LINEAR_TOKEN_LANES; ++lane) {
#pragma HLS UNROLL
                const unsigned token =
                    token_group * LINEAR_TOKEN_LANES + lane;
                i64_t value = round_shift(
                    (i64_t)input[token][col] * reciprocal_q24[token], 24);
                if (value > 127) value = 127;
                if (value < -127) value = -127;
                output[token][col] = token < active_tokens
                    ? (i8_t)value : (i8_t)0;
            }
        }
    }
}

static void batch_linear_q10(
    const qwen2g_weight_word_t *weights,
    const ap_uint<32> *scales_q24,
    const ap_int<16> *params_q16,
    const qwen2g_q10_t input[BATCH_TOKENS][MAX_LINEAR_COLS],
    qwen2g_q10_t output[BATCH_TOKENS][MAX_LINEAR_ROWS],
    const qwen2g_matrix_layout_t &layout,
    unsigned active_tokens) {
#pragma HLS INLINE off
    i8_t input_q[BATCH_TOKENS][MAX_LINEAR_COLS];
#pragma HLS ARRAY_PARTITION variable=input_q cyclic factor=LINEAR_TOKEN_LANES dim=1
#pragma HLS ARRAY_PARTITION variable=input_q cyclic factor=K_LANES dim=2
    ap_uint<24> input_max[BATCH_TOKENS];
#pragma HLS ARRAY_PARTITION variable=input_max cyclic factor=LINEAR_TOKEN_LANES
    const unsigned rows = (unsigned)layout.rows;
    const unsigned cols = (unsigned)layout.cols;
    const unsigned k_tiles = (cols + K_LANES - 1) / K_LANES;
    const unsigned row_tiles = (rows + M_LANES - 1) / M_LANES;
    batch_quantize_input(input, input_q, cols, active_tokens, input_max);
    const unsigned weight_word_base = (unsigned)layout.weight_offset >> 6;
    const unsigned scale_base = (unsigned)layout.scale_offset >> 2;
    const unsigned bias_base = (unsigned)layout.bias_offset >> 1;

batch_linear_row_tiles:
    for (unsigned row_tile = 0; row_tile < row_tiles; ++row_tile) {
        i32_t lane_acc[BATCH_TOKENS][M_LANES][K_LANES];
#pragma HLS ARRAY_PARTITION variable=lane_acc cyclic factor=LINEAR_TOKEN_LANES dim=1
#pragma HLS ARRAY_PARTITION variable=lane_acc complete dim=2
#pragma HLS ARRAY_PARTITION variable=lane_acc complete dim=3
        for (unsigned token_group = 0;
             token_group < BATCH_TOKENS / LINEAR_TOKEN_LANES;
             ++token_group) {
            for (unsigned token_lane = 0;
                 token_lane < LINEAR_TOKEN_LANES; ++token_lane) {
#pragma HLS UNROLL
                const unsigned token =
                    token_group * LINEAR_TOKEN_LANES + token_lane;
                for (unsigned m = 0; m < M_LANES; ++m) {
#pragma HLS UNROLL
                    for (unsigned k = 0; k < K_LANES; ++k) {
#pragma HLS UNROLL
                        lane_acc[token][m][k] = 0;
                    }
                }
            }
        }
    batch_linear_k_tiles:
        for (unsigned k_tile = 0; k_tile < k_tiles; ++k_tile) {
            const qwen2g_weight_word_t packed =
                weights[weight_word_base + row_tile * k_tiles + k_tile];
            for (unsigned token_group = 0;
                 token_group < BATCH_TOKENS / LINEAR_TOKEN_LANES;
                 ++token_group) {
#pragma HLS PIPELINE II=1
                for (unsigned token_lane = 0;
                     token_lane < LINEAR_TOKEN_LANES; ++token_lane) {
#pragma HLS UNROLL
                    const unsigned token =
                        token_group * LINEAR_TOKEN_LANES + token_lane;
                    for (unsigned m = 0; m < M_LANES; ++m) {
#pragma HLS UNROLL
                        for (unsigned k = 0; k < K_LANES; ++k) {
#pragma HLS UNROLL
                            const unsigned col = k_tile * K_LANES + k;
                            const i8_t x = col < cols
                                ? input_q[token][col] : (i8_t)0;
                            const i8_t w =
                                get_weight(packed, m * K_LANES + k);
                            const ap_int<16> product = x * w;
#pragma HLS BIND_OP variable=product op=mul impl=dsp
                            lane_acc[token][m][k] += product;
                        }
                    }
                }
            }
        }
        for (unsigned m = 0; m < M_LANES; ++m) {
#pragma HLS UNROLL
            const unsigned row = row_tile * M_LANES + m;
            if (row < rows) {
                const ap_uint<32> weight_scale_q24 =
                    scales_q24[scale_base + row];
                const ap_int<16> bias = layout.bias_offset == NO_BIAS
                    ? (ap_int<16>)0 : params_q16[bias_base + row];
                for (unsigned token_group = 0;
                     token_group < BATCH_TOKENS / LINEAR_TOKEN_LANES;
                     ++token_group) {
#pragma HLS PIPELINE II=1
                    for (unsigned token_lane = 0;
                         token_lane < LINEAR_TOKEN_LANES; ++token_lane) {
#pragma HLS UNROLL
                        const unsigned token =
                            token_group * LINEAR_TOKEN_LANES + token_lane;
                        const i32_t accumulator =
                            reduce16(lane_acc[token][m]);
                        i64_t value = requantize_accumulator(
                            accumulator, input_max[token], weight_scale_q24);
                        if (layout.bias_offset != NO_BIAS) value += bias;
                        output[token][row] = token < active_tokens
                            ? saturate_q10(value) : (qwen2g_q10_t)0;
                    }
                }
            }
        }
    }
}

static void rmsnorm(
    const qwen2g_q10_t input[HIDDEN],
    const ap_int<16> *params_q16,
    unsigned gamma_offset,
    qwen2g_q10_t output[HIDDEN]) {
#pragma HLS INLINE off
    ap_uint<64> sum_sq_q20 = 0;
rms_sum:
    for (unsigned i = 0; i < HIDDEN; ++i) {
#pragma HLS PIPELINE II=1
        const ap_int<48> sample = input[i];
        sum_sq_q20 += (ap_uint<48>)(sample * sample);
    }
    const ap_uint<64> mean_q20 = (sum_sq_q20 + HIDDEN / 2) / HIDDEN + 1;
    const ap_uint<32> inv_rms_q20 = reciprocal_sqrt_q20(mean_q20);
    const unsigned gamma_base = gamma_offset >> 1;
rms_apply:
    for (unsigned i = 0; i < HIDDEN; ++i) {
#pragma HLS PIPELINE II=1
        const i64_t product = (i64_t)input[i] * params_q16[gamma_base + i] * inv_rms_q20;
        output[i] = saturate_q10(round_shift(product, 34));
    }
}

static void batch_rmsnorm(
    const qwen2g_q10_t input[BATCH_TOKENS][HIDDEN],
    const ap_int<16> *params_q16,
    unsigned gamma_offset,
    qwen2g_q10_t output[BATCH_TOKENS][MAX_LINEAR_COLS],
    unsigned active_tokens) {
#pragma HLS INLINE off
    const unsigned gamma_base = gamma_offset >> 1;
batch_rms_token_groups:
    for (unsigned token_group = 0;
         token_group < BATCH_TOKENS / NONLINEAR_TOKEN_LANES;
         ++token_group) {
        ap_uint<64> sum_sq_q20[NONLINEAR_TOKEN_LANES];
        ap_uint<32> inv_rms_q20[NONLINEAR_TOKEN_LANES];
#pragma HLS ARRAY_PARTITION variable=sum_sq_q20 complete
#pragma HLS ARRAY_PARTITION variable=inv_rms_q20 complete
        for (unsigned lane = 0; lane < NONLINEAR_TOKEN_LANES; ++lane) {
#pragma HLS UNROLL
            sum_sq_q20[lane] = 0;
        }
    batch_rms_sum:
        for (unsigned i = 0; i < HIDDEN; ++i) {
#pragma HLS PIPELINE II=1
            for (unsigned lane = 0; lane < NONLINEAR_TOKEN_LANES; ++lane) {
#pragma HLS UNROLL
                const unsigned token =
                    token_group * NONLINEAR_TOKEN_LANES + lane;
                const ap_int<48> sample = input[token][i];
                if (token < active_tokens) {
                    sum_sq_q20[lane] += (ap_uint<48>)(sample * sample);
                }
            }
        }
        for (unsigned lane = 0; lane < NONLINEAR_TOKEN_LANES; ++lane) {
#pragma HLS UNROLL
            const ap_uint<64> mean_q20 =
                (sum_sq_q20[lane] + HIDDEN / 2) / HIDDEN + 1;
            inv_rms_q20[lane] = reciprocal_sqrt_q20(mean_q20);
        }
    batch_rms_apply:
        for (unsigned i = 0; i < HIDDEN; ++i) {
#pragma HLS PIPELINE II=1
            const ap_int<16> gamma = params_q16[gamma_base + i];
            for (unsigned lane = 0; lane < NONLINEAR_TOKEN_LANES; ++lane) {
#pragma HLS UNROLL
                const unsigned token =
                    token_group * NONLINEAR_TOKEN_LANES + lane;
                const i64_t product =
                    (i64_t)input[token][i] * gamma * inv_rms_q20[lane];
                output[token][i] = token < active_tokens
                    ? saturate_q10(round_shift(product, 34))
                    : (qwen2g_q10_t)0;
            }
        }
    }
}

static void residual_add(
    qwen2g_q10_t residual[HIDDEN],
    const qwen2g_q10_t update[HIDDEN]) {
#pragma HLS INLINE off
residual_loop:
    for (unsigned i = 0; i < HIDDEN; ++i) {
#pragma HLS PIPELINE II=1
        residual[i] = saturate_q10((i64_t)residual[i] + update[i]);
    }
}

static void batch_residual_add(
    qwen2g_q10_t residual[BATCH_TOKENS][HIDDEN],
    const qwen2g_q10_t update[BATCH_TOKENS][MAX_LINEAR_ROWS],
    unsigned active_tokens) {
#pragma HLS INLINE off
batch_residual_loop:
    for (unsigned token_group = 0;
         token_group < BATCH_TOKENS / NONLINEAR_TOKEN_LANES;
         ++token_group) {
        for (unsigned i = 0; i < HIDDEN; ++i) {
#pragma HLS PIPELINE II=1
            for (unsigned lane = 0; lane < NONLINEAR_TOKEN_LANES; ++lane) {
#pragma HLS UNROLL
                const unsigned token =
                    token_group * NONLINEAR_TOKEN_LANES + lane;
                if (token < active_tokens) {
                    residual[token][i] = saturate_q10(
                        (i64_t)residual[token][i] + update[token][i]);
                }
            }
        }
    }
}

static void load_embedding(
    const qwen2g_weight_word_t *weights,
    const ap_uint<32> *scales_q24,
    unsigned token,
    qwen2g_q10_t hidden[HIDDEN]) {
#pragma HLS INLINE off
    const unsigned row_tile = token / 4;
    const unsigned row_lane = token % 4;
    const unsigned k_tiles = HIDDEN / K_LANES;
    const unsigned weight_base = (unsigned)QWEN2G_EMBEDDING.weight_offset >> 6;
    const unsigned scale_base = (unsigned)QWEN2G_EMBEDDING.scale_offset >> 2;
    const ap_uint<32> scale_q24 = scales_q24[scale_base + token];
embedding_tiles:
    for (unsigned k_tile = 0; k_tile < k_tiles; ++k_tile) {
#pragma HLS PIPELINE II=1
        const qwen2g_weight_word_t packed =
            weights[weight_base + row_tile * k_tiles + k_tile];
        const ap_uint<128> row_word =
            select_weight_row(packed, (ap_uint<2>)row_lane);
        for (unsigned k = 0; k < K_LANES; ++k) {
#pragma HLS UNROLL
            const i8_t value = (i8_t)row_word.range(k * 8 + 7, k * 8);
            hidden[k_tile * K_LANES + k] =
                dequantize_embedding(value, scale_q24);
        }
    }
}

static void batch_load_embedding(
    const qwen2g_weight_word_t *weights,
    const ap_uint<32> *scales_q24,
    const ap_uint<32> token_ids[BATCH_TOKENS],
    unsigned active_tokens,
    qwen2g_q10_t hidden[BATCH_TOKENS][HIDDEN]) {
#pragma HLS INLINE off
batch_embedding_tokens:
    for (unsigned token = 0; token < BATCH_TOKENS; ++token) {
        const unsigned token_id = (unsigned)token_ids[token];
        const unsigned row_tile = token_id / 4;
        const unsigned row_lane = token_id % 4;
        const unsigned k_tiles = HIDDEN / K_LANES;
        const unsigned weight_base =
            (unsigned)QWEN2G_EMBEDDING.weight_offset >> 6;
        const unsigned scale_base =
            (unsigned)QWEN2G_EMBEDDING.scale_offset >> 2;
        const ap_uint<32> scale_q24 = token < active_tokens
            ? scales_q24[scale_base + token_id] : (ap_uint<32>)0;
    batch_embedding_tiles:
        for (unsigned k_tile = 0; k_tile < k_tiles; ++k_tile) {
#pragma HLS PIPELINE II=1
            qwen2g_weight_word_t packed = 0;
            if (token < active_tokens) {
                packed = weights[weight_base + row_tile * k_tiles + k_tile];
            }
            const ap_uint<128> row_word =
                select_weight_row(packed, (ap_uint<2>)row_lane);
            for (unsigned k = 0; k < K_LANES; ++k) {
#pragma HLS UNROLL
                const i8_t value =
                    (i8_t)row_word.range(k * 8 + 7, k * 8);
                hidden[token][k_tile * K_LANES + k] = token < active_tokens
                    ? dequantize_embedding(value, scale_q24)
                    : (qwen2g_q10_t)0;
            }
        }
    }
}

static void apply_rope(
    qwen2g_q10_t qkv[QKV_ROWS],
    const ap_int<16> *params_q16,
    unsigned position) {
#pragma HLS INLINE off
    ap_int<16> cosine[HEAD_DIM / 2];
    ap_int<16> sine[HEAD_DIM / 2];
#pragma HLS ARRAY_PARTITION variable=cosine cyclic factor=8
#pragma HLS ARRAY_PARTITION variable=sine cyclic factor=8
    const unsigned trig_base = ((unsigned)QWEN2G_ROPE_OFFSET >> 1) +
                               position * (HEAD_DIM / 2) * 2;
load_trig:
    for (unsigned pair = 0; pair < HEAD_DIM / 2; ++pair) {
#pragma HLS PIPELINE II=1
        cosine[pair] = params_q16[trig_base + pair * 2];
        sine[pair] = params_q16[trig_base + pair * 2 + 1];
    }
rope_q_heads:
    for (unsigned head = 0; head < Q_HEADS; ++head) {
    rope_q_pairs:
        for (unsigned pair = 0; pair < HEAD_DIM / 2; ++pair) {
#pragma HLS PIPELINE II=1
            const unsigned lo = head * HEAD_DIM + pair;
            const unsigned hi = lo + HEAD_DIM / 2;
            const qwen2g_q10_t x0 = qkv[lo];
            const qwen2g_q10_t x1 = qkv[hi];
            qkv[lo] = saturate_q10(round_shift((i64_t)x0 * cosine[pair] -
                                                (i64_t)x1 * sine[pair], 15));
            qkv[hi] = saturate_q10(round_shift((i64_t)x1 * cosine[pair] +
                                                (i64_t)x0 * sine[pair], 15));
        }
    }
rope_k_heads:
    for (unsigned head = 0; head < KV_HEADS; ++head) {
    rope_k_pairs:
        for (unsigned pair = 0; pair < HEAD_DIM / 2; ++pair) {
#pragma HLS PIPELINE II=1
            const unsigned lo = HIDDEN + head * HEAD_DIM + pair;
            const unsigned hi = lo + HEAD_DIM / 2;
            const qwen2g_q10_t x0 = qkv[lo];
            const qwen2g_q10_t x1 = qkv[hi];
            qkv[lo] = saturate_q10(round_shift((i64_t)x0 * cosine[pair] -
                                                (i64_t)x1 * sine[pair], 15));
            qkv[hi] = saturate_q10(round_shift((i64_t)x1 * cosine[pair] +
                                                (i64_t)x0 * sine[pair], 15));
        }
    }
}

static void batch_apply_rope(
    qwen2g_q10_t qkv[BATCH_TOKENS][MAX_LINEAR_ROWS],
    const ap_int<16> *params_q16,
    unsigned base_position,
    unsigned active_tokens) {
#pragma HLS INLINE off
batch_rope_tokens:
    for (unsigned token = 0; token < BATCH_TOKENS; ++token) {
        if (token < active_tokens) {
            apply_rope(qkv[token], params_q16, base_position + token);
        }
    }
}

static void append_kv_at(
    qwen2g_kv_word_t *kv_cache,
    const qwen2g_q10_t qkv[QKV_ROWS],
    unsigned layer,
    unsigned position,
    unsigned key_base,
    unsigned value_base) {
#pragma HLS INLINE off
append_heads:
    for (unsigned head = 0; head < KV_HEADS; ++head) {
    append_groups:
        for (unsigned group = 0; group < KV_GROUPS; ++group) {
#pragma HLS PIPELINE II=1
            qwen2g_kv_word_t key_word = 0;
            qwen2g_kv_word_t value_word = 0;
            for (unsigned lane = 0; lane < K_LANES; ++lane) {
#pragma HLS UNROLL
                const unsigned dim = group * K_LANES + lane;
                key_word.range(
                    lane * KV_LANE_BITS + KV_LANE_BITS - 1,
                    lane * KV_LANE_BITS) =
                    qkv[HIDDEN + head * HEAD_DIM + dim];
                value_word.range(
                    lane * KV_LANE_BITS + KV_LANE_BITS - 1,
                    lane * KV_LANE_BITS) =
                    qkv[HIDDEN + KV_HEADS * HEAD_DIM + head * HEAD_DIM + dim];
            }
            const unsigned word_index =
                ((layer * KV_HEADS + head) * CONTEXT + position) * KV_GROUPS + group;
            kv_cache[key_base + word_index] = key_word;
            kv_cache[value_base + word_index] = value_word;
        }
    }
}

static void append_kv(
    qwen2g_kv_word_t *kv_cache,
    const qwen2g_q10_t qkv[QKV_ROWS],
    unsigned layer,
    unsigned position) {
#pragma HLS INLINE off
    append_kv_at(kv_cache, qkv, layer, position,
                 (unsigned)QWEN2G_KEY_CACHE_OFFSET >> KV_WORD_SHIFT,
                 (unsigned)QWEN2G_VALUE_CACHE_OFFSET >> KV_WORD_SHIFT);
}

static void batch_append_kv_at(
    qwen2g_kv_word_t *kv_cache,
    const qwen2g_q10_t qkv[BATCH_TOKENS][MAX_LINEAR_ROWS],
    unsigned layer,
    unsigned base_position,
    unsigned active_tokens,
    unsigned key_base,
    unsigned value_base) {
#pragma HLS INLINE off
batch_append_tokens:
    for (unsigned token = 0; token < BATCH_TOKENS; ++token) {
        if (token < active_tokens) {
            append_kv_at(kv_cache, qkv[token], layer, base_position + token,
                         key_base, value_base);
        }
    }
}

static void batch_append_kv(
    qwen2g_kv_word_t *kv_cache,
    const qwen2g_q10_t qkv[BATCH_TOKENS][MAX_LINEAR_ROWS],
    unsigned layer,
    unsigned base_position,
    unsigned active_tokens) {
#pragma HLS INLINE off
    batch_append_kv_at(
        kv_cache, qkv, layer, base_position, active_tokens,
        (unsigned)QWEN2G_KEY_CACHE_OFFSET >> KV_WORD_SHIFT,
        (unsigned)QWEN2G_VALUE_CACHE_OFFSET >> KV_WORD_SHIFT);
}

static void gqa_attention_at(
    const qwen2g_q10_t qkv[QKV_ROWS],
    const qwen2g_kv_word_t *kv_cache,
    unsigned layer,
    unsigned position,
    qwen2g_q10_t output[HIDDEN],
    unsigned key_base,
    unsigned value_base) {
#pragma HLS INLINE off
    attention_score_t scores[CONTEXT];
    ap_uint<25> exponentials[CONTEXT];
#pragma HLS BIND_STORAGE variable=scores type=RAM_1P impl=BRAM
#pragma HLS BIND_STORAGE variable=exponentials type=RAM_1P impl=BRAM
attention_heads:
    for (unsigned q_head = 0; q_head < Q_HEADS; ++q_head) {
        const unsigned kv_head = q_head / (Q_HEADS / KV_HEADS);
        attention_score_t maximum = ATTENTION_SCORE_MINIMUM;
    score_tokens:
        for (unsigned token = 0; token <= position; ++token) {
            i64_t dot = 0;
        score_groups:
            for (unsigned group = 0; group < KV_GROUPS; ++group) {
#pragma HLS PIPELINE II=1
                const unsigned word_index =
                    ((layer * KV_HEADS + kv_head) * CONTEXT + token) * KV_GROUPS + group;
                const qwen2g_kv_word_t key_word = kv_cache[key_base + word_index];
                for (unsigned lane = 0; lane < K_LANES; ++lane) {
#pragma HLS UNROLL
                    const unsigned dim = group * K_LANES + lane;
                    const qwen2g_q10_t key = (qwen2g_q10_t)key_word.range(
                        lane * KV_LANE_BITS + KV_LANE_BITS - 1,
                        lane * KV_LANE_BITS);
                    const ap_int<48> product =
                        qkv[q_head * HEAD_DIM + dim] * key;
                    dot += product;
                }
            }
            i64_t scaled = round_shift((i64_t)dot * ATTN_SCALE_Q20, 32);
            if (scaled > ATTENTION_SCORE_MAXIMUM) {
                scaled = ATTENTION_SCORE_MAXIMUM;
            }
            if (scaled < ATTENTION_SCORE_MINIMUM) {
                scaled = ATTENTION_SCORE_MINIMUM;
            }
            scores[token] = (attention_score_t)scaled;
            if (scores[token] > maximum) maximum = scores[token];
        }

        ap_uint<48> exp_sum = 0;
    exp_tokens:
        for (unsigned token = 0; token <= position; ++token) {
#pragma HLS PIPELINE II=1
            ap_uint<23> distance =
                (ap_int<23>)maximum - (ap_int<23>)scores[token];
            if (distance > 4096) distance = 4096;
            const ap_uint<25> value = exp_neg_q24((ap_uint<13>)distance);
            exponentials[token] = value;
            exp_sum += value;
        }

        i64_t context_acc[HEAD_DIM];
#pragma HLS ARRAY_PARTITION variable=context_acc cyclic factor=K_LANES
    clear_context:
        for (unsigned dim = 0; dim < HEAD_DIM; ++dim) {
#pragma HLS PIPELINE II=1
            context_acc[dim] = 0;
        }
    context_tokens:
        for (unsigned token = 0; token <= position; ++token) {
        context_groups:
            for (unsigned group = 0; group < KV_GROUPS; ++group) {
#pragma HLS PIPELINE II=1
                const unsigned word_index =
                    ((layer * KV_HEADS + kv_head) * CONTEXT + token) * KV_GROUPS + group;
                const qwen2g_kv_word_t value_word = kv_cache[value_base + word_index];
                const ap_uint<25> probability = exponentials[token];
                for (unsigned lane = 0; lane < K_LANES; ++lane) {
#pragma HLS UNROLL
                    const qwen2g_q10_t value = (qwen2g_q10_t)value_word.range(
                        lane * KV_LANE_BITS + KV_LANE_BITS - 1,
                        lane * KV_LANE_BITS);
                    context_acc[group * K_LANES + lane] += (i64_t)value * probability;
                }
            }
        }
    normalize_context:
        for (unsigned dim = 0; dim < HEAD_DIM; ++dim) {
#pragma HLS PIPELINE
            output[q_head * HEAD_DIM + dim] =
                saturate_q10(divide_round(context_acc[dim], exp_sum));
        }
    }
}

static void gqa_attention(
    const qwen2g_q10_t qkv[QKV_ROWS],
    const qwen2g_kv_word_t *kv_cache,
    unsigned layer,
    unsigned position,
    qwen2g_q10_t output[HIDDEN]) {
#pragma HLS INLINE off
    gqa_attention_at(qkv, kv_cache, layer, position, output,
                     (unsigned)QWEN2G_KEY_CACHE_OFFSET >> KV_WORD_SHIFT,
                     (unsigned)QWEN2G_VALUE_CACHE_OFFSET >> KV_WORD_SHIFT);
}

static void batch_gqa_attention_at(
    const qwen2g_q10_t qkv[BATCH_TOKENS][MAX_LINEAR_ROWS],
    const qwen2g_kv_word_t *kv_cache,
    unsigned layer,
    unsigned base_position,
    unsigned active_tokens,
    qwen2g_q10_t output[BATCH_TOKENS][MAX_LINEAR_COLS],
    unsigned key_base,
    unsigned value_base) {
#pragma HLS INLINE off
    attention_score_t scores[NONLINEAR_TOKEN_LANES][CONTEXT];
    ap_uint<25> exponentials[NONLINEAR_TOKEN_LANES][CONTEXT];
#pragma HLS ARRAY_PARTITION variable=scores complete dim=1
#pragma HLS ARRAY_PARTITION variable=exponentials complete dim=1
#pragma HLS BIND_STORAGE variable=scores type=RAM_1P impl=BRAM
#pragma HLS BIND_STORAGE variable=exponentials type=RAM_1P impl=BRAM
    const unsigned max_position = base_position + active_tokens - 1;
    const unsigned query_groups =
        (active_tokens + NONLINEAR_TOKEN_LANES - 1) /
        NONLINEAR_TOKEN_LANES;

batch_attention_heads:
    for (unsigned q_head = 0; q_head < Q_HEADS; ++q_head) {
        const unsigned kv_head = q_head / (Q_HEADS / KV_HEADS);
    batch_attention_query_groups:
        for (unsigned query_group = 0;
             query_group < query_groups; ++query_group) {
#pragma HLS LOOP_TRIPCOUNT min=1 max=2
        attention_score_t maximum[NONLINEAR_TOKEN_LANES];
#pragma HLS ARRAY_PARTITION variable=maximum complete
        for (unsigned lane = 0; lane < NONLINEAR_TOKEN_LANES; ++lane) {
#pragma HLS UNROLL
            maximum[lane] = ATTENTION_SCORE_MINIMUM;
        }
    batch_score_tokens:
        for (unsigned key_position = 0;
             key_position <= max_position; ++key_position) {
            i64_t dot[NONLINEAR_TOKEN_LANES];
#pragma HLS ARRAY_PARTITION variable=dot complete
            for (unsigned lane = 0; lane < NONLINEAR_TOKEN_LANES; ++lane) {
#pragma HLS UNROLL
                dot[lane] = 0;
            }
        batch_score_groups:
            for (unsigned group = 0; group < KV_GROUPS; ++group) {
#pragma HLS PIPELINE II=1
                const unsigned word_index =
                    ((layer * KV_HEADS + kv_head) * CONTEXT + key_position) *
                    KV_GROUPS + group;
                const qwen2g_kv_word_t key_word = kv_cache[key_base + word_index];
                for (unsigned query_lane = 0;
                     query_lane < NONLINEAR_TOKEN_LANES; ++query_lane) {
#pragma HLS UNROLL
                    const unsigned query =
                        query_group * NONLINEAR_TOKEN_LANES + query_lane;
                    const bool causal = query < active_tokens &&
                        key_position <= base_position + query;
                    for (unsigned lane = 0; lane < K_LANES; ++lane) {
#pragma HLS UNROLL
                        if (causal) {
                            const unsigned dim = group * K_LANES + lane;
                            const qwen2g_q10_t key = (qwen2g_q10_t)
                                key_word.range(
                                    lane * KV_LANE_BITS + KV_LANE_BITS - 1,
                                    lane * KV_LANE_BITS);
                            const ap_int<48> product =
                                qkv[query][q_head * HEAD_DIM + dim] * key;
                            dot[query_lane] += product;
                        }
                    }
                }
            }
            for (unsigned query_lane = 0;
                 query_lane < NONLINEAR_TOKEN_LANES; ++query_lane) {
#pragma HLS UNROLL
                const unsigned query =
                    query_group * NONLINEAR_TOKEN_LANES + query_lane;
                const bool causal = query < active_tokens &&
                    key_position <= base_position + query;
                i64_t scaled = round_shift(
                    (i64_t)dot[query_lane] * ATTN_SCALE_Q20, 32);
                if (scaled > ATTENTION_SCORE_MAXIMUM) {
                    scaled = ATTENTION_SCORE_MAXIMUM;
                }
                if (scaled < ATTENTION_SCORE_MINIMUM) {
                    scaled = ATTENTION_SCORE_MINIMUM;
                }
                scores[query_lane][key_position] = causal
                    ? (attention_score_t)scaled : ATTENTION_SCORE_MINIMUM;
                if (causal &&
                    scores[query_lane][key_position] > maximum[query_lane]) {
                    maximum[query_lane] = scores[query_lane][key_position];
                }
            }
        }

        ap_uint<48> exp_sum[NONLINEAR_TOKEN_LANES];
#pragma HLS ARRAY_PARTITION variable=exp_sum complete
        for (unsigned lane = 0; lane < NONLINEAR_TOKEN_LANES; ++lane) {
#pragma HLS UNROLL
            exp_sum[lane] = 0;
        }
    batch_exp_tokens:
        for (unsigned key_position = 0;
             key_position <= max_position; ++key_position) {
#pragma HLS PIPELINE II=1
            for (unsigned query_lane = 0;
                 query_lane < NONLINEAR_TOKEN_LANES; ++query_lane) {
#pragma HLS UNROLL
                const unsigned query =
                    query_group * NONLINEAR_TOKEN_LANES + query_lane;
                const bool causal = query < active_tokens &&
                    key_position <= base_position + query;
                ap_uint<25> value = 0;
                if (causal) {
                    ap_uint<23> distance =
                        (ap_int<23>)maximum[query_lane] -
                        (ap_int<23>)scores[query_lane][key_position];
                    if (distance > 4096) distance = 4096;
                    value = exp_neg_q24((ap_uint<13>)distance);
                    exp_sum[query_lane] += value;
                }
                exponentials[query_lane][key_position] = value;
            }
        }

        i64_t context_acc[NONLINEAR_TOKEN_LANES][HEAD_DIM];
#pragma HLS ARRAY_PARTITION variable=context_acc complete dim=1
#pragma HLS ARRAY_PARTITION variable=context_acc cyclic factor=K_LANES dim=2
    batch_clear_context:
        for (unsigned dim = 0; dim < HEAD_DIM; ++dim) {
#pragma HLS PIPELINE II=1
            for (unsigned query_lane = 0;
                 query_lane < NONLINEAR_TOKEN_LANES; ++query_lane) {
#pragma HLS UNROLL
                context_acc[query_lane][dim] = 0;
            }
        }
    batch_context_tokens:
        for (unsigned key_position = 0;
             key_position <= max_position; ++key_position) {
        batch_context_groups:
            for (unsigned group = 0; group < KV_GROUPS; ++group) {
#pragma HLS PIPELINE II=1
                const unsigned word_index =
                    ((layer * KV_HEADS + kv_head) * CONTEXT + key_position) *
                    KV_GROUPS + group;
                const qwen2g_kv_word_t value_word =
                    kv_cache[value_base + word_index];
                for (unsigned query_lane = 0;
                     query_lane < NONLINEAR_TOKEN_LANES; ++query_lane) {
#pragma HLS UNROLL
                    const ap_uint<25> probability =
                        exponentials[query_lane][key_position];
                    for (unsigned lane = 0; lane < K_LANES; ++lane) {
#pragma HLS UNROLL
                        const qwen2g_q10_t value = (qwen2g_q10_t)
                            value_word.range(
                                lane * KV_LANE_BITS + KV_LANE_BITS - 1,
                                lane * KV_LANE_BITS);
                        context_acc[query_lane][group * K_LANES + lane] +=
                            (i64_t)value * probability;
                    }
                }
            }
        }
    batch_normalize_queries:
        for (unsigned query_lane = 0;
             query_lane < NONLINEAR_TOKEN_LANES; ++query_lane) {
            const unsigned query =
                query_group * NONLINEAR_TOKEN_LANES + query_lane;
        batch_normalize_context:
            for (unsigned dim = 0; dim < HEAD_DIM; ++dim) {
#pragma HLS PIPELINE II=1
                output[query][q_head * HEAD_DIM + dim] = query < active_tokens
                    ? saturate_q10(divide_round(
                          context_acc[query_lane][dim], exp_sum[query_lane]))
                    : (qwen2g_q10_t)0;
            }
        }
        }
    }
}

static void batch_gqa_attention(
    const qwen2g_q10_t qkv[BATCH_TOKENS][MAX_LINEAR_ROWS],
    const qwen2g_kv_word_t *kv_cache,
    unsigned layer,
    unsigned base_position,
    unsigned active_tokens,
    qwen2g_q10_t output[BATCH_TOKENS][MAX_LINEAR_COLS]) {
#pragma HLS INLINE off
    batch_gqa_attention_at(
        qkv, kv_cache, layer, base_position, active_tokens, output,
        (unsigned)QWEN2G_KEY_CACHE_OFFSET >> KV_WORD_SHIFT,
        (unsigned)QWEN2G_VALUE_CACHE_OFFSET >> KV_WORD_SHIFT);
}

static void swiglu(
    const qwen2g_q10_t gate_up[2 * INTERMEDIATE],
    qwen2g_q10_t output[INTERMEDIATE]) {
#pragma HLS INLINE off
swiglu_values:
    for (unsigned i = 0; i < INTERMEDIATE; ++i) {
#pragma HLS PIPELINE II=1
        const qwen2g_q10_t gate = gate_up[i];
        const qwen2g_q10_t up = gate_up[INTERMEDIATE + i];
        const ap_uint<16> sigmoid = sigmoid_q16(gate);
        const i64_t silu_q10 = round_shift((i64_t)gate * sigmoid, 16);
        output[i] = saturate_q10(round_shift(silu_q10 * up, 10));
    }
}

static void batch_swiglu(
    const qwen2g_q10_t gate_up[BATCH_TOKENS][MAX_LINEAR_ROWS],
    qwen2g_q10_t output[BATCH_TOKENS][MAX_LINEAR_COLS],
    unsigned active_tokens) {
#pragma HLS INLINE off
batch_swiglu_values:
    for (unsigned token_group = 0;
         token_group < BATCH_TOKENS / NONLINEAR_TOKEN_LANES;
         ++token_group) {
        for (unsigned i = 0; i < INTERMEDIATE; ++i) {
#pragma HLS PIPELINE II=1
            for (unsigned lane = 0; lane < NONLINEAR_TOKEN_LANES; ++lane) {
#pragma HLS UNROLL
                const unsigned token =
                    token_group * NONLINEAR_TOKEN_LANES + lane;
                const qwen2g_q10_t gate = gate_up[token][i];
                const qwen2g_q10_t up = gate_up[token][INTERMEDIATE + i];
                const ap_uint<16> sigmoid = sigmoid_q16(gate);
                const i64_t silu_q10 = round_shift((i64_t)gate * sigmoid, 16);
                output[token][i] = token < active_tokens
                    ? saturate_q10(round_shift(silu_q10 * up, 10))
                    : (qwen2g_q10_t)0;
            }
        }
    }
}

static ap_uint<32> lm_head_argmax(
    const qwen2g_weight_word_t *weights,
    const ap_uint<32> *scales_q24,
    const qwen2g_q10_t hidden[HIDDEN]) {
#pragma HLS INLINE off
    i8_t input_q[MAX_LINEAR_COLS];
#pragma HLS ARRAY_PARTITION variable=input_q cyclic factor=K_LANES
    const ap_uint<24> input_max = quantize_input(hidden, input_q, HIDDEN);
    const unsigned k_tiles = HIDDEN / K_LANES;
    const unsigned row_tiles = VOCAB / M_LANES;
    const unsigned weight_base = (unsigned)QWEN2G_EMBEDDING.weight_offset >> 6;
    const unsigned scale_base = (unsigned)QWEN2G_EMBEDDING.scale_offset >> 2;
    i64_t best_score = -0x7FFFFFFFFFFFFFFFLL;
    ap_uint<32> best_token = 0;
lm_row_tiles:
    for (unsigned row_tile = 0; row_tile < row_tiles; ++row_tile) {
        i32_t lane_acc[M_LANES][K_LANES];
#pragma HLS ARRAY_PARTITION variable=lane_acc complete dim=0
        for (unsigned m = 0; m < M_LANES; ++m) {
#pragma HLS UNROLL
            for (unsigned k = 0; k < K_LANES; ++k) {
#pragma HLS UNROLL
                lane_acc[m][k] = 0;
            }
        }
    lm_k_tiles:
        for (unsigned k_tile = 0; k_tile < k_tiles; ++k_tile) {
#pragma HLS PIPELINE II=1
            const qwen2g_weight_word_t packed =
                weights[weight_base + row_tile * k_tiles + k_tile];
            for (unsigned m = 0; m < M_LANES; ++m) {
#pragma HLS UNROLL
                for (unsigned k = 0; k < K_LANES; ++k) {
#pragma HLS UNROLL
                    const ap_int<16> product =
                        get_weight(packed, m * K_LANES + k) *
                        input_q[k_tile * K_LANES + k];
#pragma HLS BIND_OP variable=product op=mul impl=dsp
                    lane_acc[m][k] += product;
                }
            }
        }
        for (unsigned m = 0; m < M_LANES; ++m) {
#pragma HLS UNROLL
            const unsigned row = row_tile * M_LANES + m;
            const i64_t score = requantize_accumulator(
                reduce16(lane_acc[m]), input_max,
                scales_q24[scale_base + row]);
            if (score > best_score) {
                best_score = score;
                best_token = row;
            }
        }
    }
    return best_token;
}

#ifdef QWEN2G_TESTING
void qwen2g_test_linear(
    const qwen2g_weight_word_t *weights,
    const ap_uint<32> *scales_q24,
    const qwen2g_q10_t *input,
    qwen2g_q10_t *output,
    unsigned rows,
    unsigned cols) {
    const qwen2g_matrix_layout_t layout = {
        0U, 0U, NO_BIAS, rows, cols
    };
    ap_int<16> unused_params[1] = {0};
    linear_q10(weights, scales_q24, unused_params, input, output, layout);
}

void qwen2g_test_batch_linear(
    const qwen2g_weight_word_t *weights,
    const ap_uint<32> *scales_q24,
    const qwen2g_q10_t input[BATCH_TOKENS][MAX_LINEAR_COLS],
    qwen2g_q10_t output[BATCH_TOKENS][MAX_LINEAR_ROWS],
    unsigned rows,
    unsigned cols,
    unsigned active_tokens) {
    const qwen2g_matrix_layout_t layout = {
        0U, 0U, NO_BIAS, rows, cols
    };
    ap_int<16> unused_params[1] = {0};
    batch_linear_q10(weights, scales_q24, unused_params,
                     input, output, layout, active_tokens);
}

void qwen2g_test_rmsnorm(
    const qwen2g_q10_t *input,
    const ap_int<16> *gamma_q14,
    qwen2g_q10_t *output) {
    rmsnorm(input, gamma_q14, 0, output);
}

void qwen2g_test_rope(
    qwen2g_q10_t *qkv,
    const ap_int<16> *trig_q15) {
    static const unsigned TEST_TRIG_WORDS = 0x10000U >> 1;
    ap_int<16> params[TEST_TRIG_WORDS + HEAD_DIM];
    for (unsigned i = 0; i < TEST_TRIG_WORDS; ++i) params[i] = 0;
    for (unsigned i = 0; i < HEAD_DIM; ++i) {
        params[TEST_TRIG_WORDS + i] = trig_q15[i];
    }
    apply_rope(qkv, params, 0);
}

void qwen2g_test_swiglu(
    const qwen2g_q10_t *gate_up,
    qwen2g_q10_t *output) {
    swiglu(gate_up, output);
}

void qwen2g_test_append_attention(
    qwen2g_q10_t *qkv,
    qwen2g_kv_word_t *kv_cache,
    unsigned position,
    qwen2g_q10_t *output) {
    const unsigned value_base = KV_HEADS * CONTEXT * KV_GROUPS;
    append_kv_at(kv_cache, qkv, 0, position, 0, value_base);
    gqa_attention_at(qkv, kv_cache, 0, position, output, 0, value_base);
}

void qwen2g_test_batch_append_attention(
    qwen2g_q10_t qkv[BATCH_TOKENS][MAX_LINEAR_ROWS],
    qwen2g_kv_word_t *kv_cache,
    unsigned base_position,
    unsigned active_tokens,
    qwen2g_q10_t output[BATCH_TOKENS][MAX_LINEAR_COLS]) {
    const unsigned value_base = KV_HEADS * CONTEXT * KV_GROUPS;
    batch_append_kv_at(kv_cache, qkv, 0, base_position, active_tokens,
                       0, value_base);
    batch_gqa_attention_at(qkv, kv_cache, 0, base_position, active_tokens,
                           output, 0, value_base);
}
#endif

static void decode_hidden_core(
    const qwen2g_weight_word_t *weights,
    const ap_uint<32> *scales_q24,
    const ap_int<16> *params_q16,
    qwen2g_kv_word_t *kv_cache,
    ap_uint<32> token_id,
    ap_uint<32> position,
    qwen2g_q10_t final_hidden[HIDDEN],
    ap_uint<32> &status) {
#pragma HLS INLINE off
    status = 1;
    if (token_id >= VOCAB) {
        status = 0x80000001U;
        return;
    }
    if (position >= CONTEXT) {
        status = 0x80000002U;
        return;
    }

    qwen2g_q10_t hidden[HIDDEN];
    qwen2g_q10_t linear_input[MAX_LINEAR_COLS];
    qwen2g_q10_t linear_output[2 * INTERMEDIATE];
#pragma HLS BIND_STORAGE variable=hidden type=RAM_2P impl=BRAM
#pragma HLS BIND_STORAGE variable=linear_input type=RAM_2P impl=BRAM
#pragma HLS BIND_STORAGE variable=linear_output type=RAM_2P impl=BRAM
#pragma HLS ARRAY_PARTITION variable=linear_input cyclic factor=K_LANES
#pragma HLS ARRAY_PARTITION variable=linear_output cyclic factor=K_LANES

    load_embedding(weights, scales_q24, (unsigned)token_id, hidden);
decode_layer_loop:
    for (unsigned layer = 0; layer < QWEN2G_LAYER_COUNT; ++layer) {
        const qwen2g_layer_layout_t layout = QWEN2G_LAYERS[layer];
    linear_stage_loop:
        for (unsigned stage = 0; stage < 4; ++stage) {
            qwen2g_matrix_layout_t matrix_layout;
            if (stage == 0) {
                rmsnorm(hidden, params_q16,
                        (unsigned)layout.attn_norm_offset, linear_input);
                matrix_layout = layout.qkv;
            } else if (stage == 1) {
                apply_rope(linear_output, params_q16, (unsigned)position);
                append_kv(kv_cache, linear_output, layer, (unsigned)position);
                gqa_attention(linear_output, kv_cache, layer,
                              (unsigned)position, linear_input);
                matrix_layout = layout.o;
            } else if (stage == 2) {
                residual_add(hidden, linear_output);
                rmsnorm(hidden, params_q16,
                        (unsigned)layout.ffn_norm_offset, linear_input);
                matrix_layout = layout.gate_up;
            } else {
                swiglu(linear_output, linear_input);
                matrix_layout = layout.down;
            }

            linear_q10(weights, scales_q24, params_q16,
                       linear_input, linear_output, matrix_layout);
            if (stage == 3) residual_add(hidden, linear_output);
        }
    }
    rmsnorm(hidden, params_q16, (unsigned)QWEN2G_FINAL_NORM_OFFSET,
            final_hidden);
    status = 2;
}

static void decode_token_core(
    const qwen2g_weight_word_t *weights,
    const ap_uint<32> *scales_q24,
    const ap_int<16> *params_q16,
    qwen2g_kv_word_t *kv_cache,
    ap_uint<32> token_id,
    ap_uint<32> position,
    ap_uint<32> &next_token,
    ap_uint<32> &status) {
#pragma HLS INLINE off
    qwen2g_q10_t final_hidden[HIDDEN];
#pragma HLS BIND_STORAGE variable=final_hidden type=RAM_2P impl=BRAM
#pragma HLS ARRAY_PARTITION variable=final_hidden cyclic factor=K_LANES
    next_token = 0;
    decode_hidden_core(weights, scales_q24, params_q16, kv_cache,
                       token_id, position, final_hidden, status);
    if (status == 2) {
        next_token = lm_head_argmax(weights, scales_q24, final_hidden);
    }
}

static void prefill_block_core(
    const qwen2g_weight_word_t *weights,
    const ap_uint<32> *scales_q24,
    const ap_int<16> *params_q16,
    qwen2g_kv_word_t *kv_cache,
    const ap_uint<32> token_ids[BATCH_TOKENS],
    unsigned base_position,
    unsigned active_tokens,
    bool produce_final,
    qwen2g_q10_t final_hidden[HIDDEN],
    ap_uint<32> &status) {
#pragma HLS INLINE off
#pragma HLS ALLOCATION function instances=batch_linear_q10 limit=1
    status = 1;
    if (active_tokens == 0 || active_tokens > BATCH_TOKENS ||
        base_position + active_tokens > CONTEXT) {
        status = 0x80000020U;
        return;
    }
prefill_validate_tokens:
    for (unsigned token = 0; token < BATCH_TOKENS; ++token) {
#pragma HLS PIPELINE II=1
        if (token < active_tokens && token_ids[token] >= VOCAB) {
            status = 0x80000001U;
            return;
        }
    }

    qwen2g_q10_t hidden[BATCH_TOKENS][HIDDEN];
    qwen2g_q10_t linear_input[BATCH_TOKENS][MAX_LINEAR_COLS];
    qwen2g_q10_t linear_output[BATCH_TOKENS][MAX_LINEAR_ROWS];
#pragma HLS BIND_STORAGE variable=hidden type=RAM_2P impl=BRAM
#pragma HLS BIND_STORAGE variable=linear_input type=RAM_2P impl=BRAM
#pragma HLS BIND_STORAGE variable=linear_output type=RAM_2P impl=BRAM
#pragma HLS ARRAY_PARTITION variable=hidden cyclic factor=LINEAR_TOKEN_LANES dim=1
#pragma HLS ARRAY_PARTITION variable=hidden cyclic factor=K_LANES dim=2
#pragma HLS ARRAY_PARTITION variable=linear_input cyclic factor=LINEAR_TOKEN_LANES dim=1
#pragma HLS ARRAY_PARTITION variable=linear_input cyclic factor=K_LANES dim=2
#pragma HLS ARRAY_PARTITION variable=linear_output cyclic factor=LINEAR_TOKEN_LANES dim=1
#pragma HLS ARRAY_PARTITION variable=linear_output cyclic factor=K_LANES dim=2

    batch_load_embedding(weights, scales_q24, token_ids,
                         active_tokens, hidden);
prefill_layer_loop:
    for (unsigned layer = 0; layer < QWEN2G_LAYER_COUNT; ++layer) {
        const qwen2g_layer_layout_t layout = QWEN2G_LAYERS[layer];
    prefill_linear_stage_loop:
        for (unsigned stage = 0; stage < 4; ++stage) {
            qwen2g_matrix_layout_t matrix_layout;
            if (stage == 0) {
                batch_rmsnorm(hidden, params_q16,
                              (unsigned)layout.attn_norm_offset,
                              linear_input, active_tokens);
                matrix_layout = layout.qkv;
            } else if (stage == 1) {
                batch_apply_rope(linear_output, params_q16,
                                 base_position, active_tokens);
                batch_append_kv(kv_cache, linear_output, layer,
                                base_position, active_tokens);
                batch_gqa_attention(linear_output, kv_cache, layer,
                                    base_position, active_tokens,
                                    linear_input);
                matrix_layout = layout.o;
            } else if (stage == 2) {
                batch_residual_add(hidden, linear_output, active_tokens);
                batch_rmsnorm(hidden, params_q16,
                              (unsigned)layout.ffn_norm_offset,
                              linear_input, active_tokens);
                matrix_layout = layout.gate_up;
            } else {
                batch_swiglu(linear_output, linear_input, active_tokens);
                matrix_layout = layout.down;
            }

            batch_linear_q10(weights, scales_q24, params_q16,
                             linear_input, linear_output,
                             matrix_layout, active_tokens);
            if (stage == 3) {
                batch_residual_add(hidden, linear_output, active_tokens);
            }
        }
    }

    if (produce_final) {
        batch_rmsnorm(hidden, params_q16,
                      (unsigned)QWEN2G_FINAL_NORM_OFFSET,
                      linear_input, active_tokens);
        const unsigned last_token = active_tokens - 1;
    copy_final_hidden:
        for (unsigned i = 0; i < HIDDEN; ++i) {
#pragma HLS PIPELINE II=1
            final_hidden[i] = linear_input[last_token][i];
        }
    }
    status = 2;
}

void qwen2g_decode_token(
    const qwen2g_weight_word_t *weights,
    const ap_uint<32> *scales_q24,
    const ap_int<16> *params_q16,
    qwen2g_kv_word_t *kv_cache,
    ap_uint<32> token_id,
    ap_uint<32> position,
    ap_uint<32> &next_token,
    ap_uint<32> &status) {
#pragma HLS INTERFACE m_axi port=weights offset=slave bundle=gmem_w \
    max_read_burst_length=64 num_read_outstanding=16 depth=33554432
#pragma HLS INTERFACE m_axi port=scales_q24 offset=slave bundle=gmem_scale \
    max_read_burst_length=64 num_read_outstanding=4 depth=536870912
#pragma HLS INTERFACE m_axi port=params_q16 offset=slave bundle=gmem_param \
    max_read_burst_length=64 num_read_outstanding=4 depth=1073741824
#pragma HLS INTERFACE m_axi port=kv_cache offset=slave bundle=gmem_kv \
    max_read_burst_length=64 max_write_burst_length=64 \
    num_read_outstanding=16 num_write_outstanding=4 depth=67108864
#pragma HLS INTERFACE s_axilite port=weights bundle=control
#pragma HLS INTERFACE s_axilite port=scales_q24 bundle=control
#pragma HLS INTERFACE s_axilite port=params_q16 bundle=control
#pragma HLS INTERFACE s_axilite port=kv_cache bundle=control
#pragma HLS INTERFACE s_axilite port=token_id bundle=control
#pragma HLS INTERFACE s_axilite port=position bundle=control
#pragma HLS INTERFACE s_axilite port=next_token bundle=control
#pragma HLS INTERFACE s_axilite port=status bundle=control
#pragma HLS INTERFACE s_axilite port=return bundle=control
#pragma HLS ALLOCATION function instances=linear_q10 limit=1

    decode_token_core(weights, scales_q24, params_q16, kv_cache,
                      token_id, position, next_token, status);
}

#ifdef QWEN2G_CONTROLLER_TEST
static void decode_token_dispatch(
    const qwen2g_weight_word_t *,
    const ap_uint<32> *,
    const ap_int<16> *,
    qwen2g_kv_word_t *,
    ap_uint<32> token_id,
    ap_uint<32> position,
    ap_uint<32> &next_token,
    ap_uint<32> &status) {
    if (token_id >= VOCAB || position >= CONTEXT) {
        status = token_id >= VOCAB ? 0x80000001U : 0x80000002U;
        next_token = 0;
        return;
    }
    next_token = (token_id + position + 1) % VOCAB;
    status = 2;
}
#endif

void qwen2g_generate(
    const qwen2g_weight_word_t *weights,
    const ap_uint<32> *scales_q24,
    const ap_int<16> *params_q16,
    qwen2g_kv_word_t *kv_cache,
    const ap_uint<32> *prompt_tokens,
    ap_uint<32> *result_tokens,
    ap_uint<32> prompt_length,
    ap_uint<32> max_new_tokens,
    ap_uint<32> eos_token_id,
    ap_uint<32> &generated_count,
    ap_uint<32> &status) {
#pragma HLS INTERFACE m_axi port=weights offset=slave bundle=gmem_w \
    max_read_burst_length=64 num_read_outstanding=16 depth=33554432
#pragma HLS INTERFACE m_axi port=scales_q24 offset=slave bundle=gmem_scale \
    max_read_burst_length=64 num_read_outstanding=4 depth=536870912
#pragma HLS INTERFACE m_axi port=params_q16 offset=slave bundle=gmem_param \
    max_read_burst_length=64 num_read_outstanding=4 depth=1073741824
#pragma HLS INTERFACE m_axi port=kv_cache offset=slave bundle=gmem_kv \
    max_read_burst_length=64 max_write_burst_length=64 \
    num_read_outstanding=16 num_write_outstanding=4 depth=67108864
#pragma HLS INTERFACE m_axi port=prompt_tokens offset=slave bundle=gmem_tokens \
    max_read_burst_length=64 num_read_outstanding=4 depth=4096
#pragma HLS INTERFACE m_axi port=result_tokens offset=slave bundle=gmem_tokens \
    max_write_burst_length=64 num_write_outstanding=4 depth=4096
#pragma HLS INTERFACE s_axilite port=weights bundle=control
#pragma HLS INTERFACE s_axilite port=scales_q24 bundle=control
#pragma HLS INTERFACE s_axilite port=params_q16 bundle=control
#pragma HLS INTERFACE s_axilite port=kv_cache bundle=control
#pragma HLS INTERFACE s_axilite port=prompt_tokens bundle=control
#pragma HLS INTERFACE s_axilite port=result_tokens bundle=control
#pragma HLS INTERFACE s_axilite port=prompt_length bundle=control
#pragma HLS INTERFACE s_axilite port=max_new_tokens bundle=control
#pragma HLS INTERFACE s_axilite port=eos_token_id bundle=control
#pragma HLS INTERFACE s_axilite port=generated_count bundle=control
#pragma HLS INTERFACE s_axilite port=status bundle=control
#pragma HLS INTERFACE s_axilite port=return bundle=control
#pragma HLS ALLOCATION function instances=lm_head_argmax limit=1
#pragma HLS ALLOCATION function instances=prefill_block_core limit=1

    status = 1;
    generated_count = 0;
    if (prompt_length == 0 || prompt_length > CONTEXT) {
        status = 0x80000010U;
        return;
    }
    if (max_new_tokens == 0 || max_new_tokens > CONTEXT) {
        status = 0x80000011U;
        return;
    }
    if ((ap_uint<33>)prompt_length + max_new_tokens > CONTEXT) {
        status = 0x80000012U;
        return;
    }

#ifdef QWEN2G_CONTROLLER_TEST
    ap_uint<32> next_token = 0;
    ap_uint<32> core_status = 0;
prefill_tokens:
    for (unsigned position = 0; position < (unsigned)prompt_length; ++position) {
        decode_token_dispatch(weights, scales_q24, params_q16, kv_cache,
                              prompt_tokens[position], position,
                              next_token, core_status);
        if (core_status != 2) {
            status = core_status;
            return;
        }
    }

generate_tokens:
    for (unsigned generated = 0; generated < (unsigned)max_new_tokens; ++generated) {
        result_tokens[generated] = next_token;
        generated_count = generated + 1;
        if (next_token == eos_token_id || generated + 1 == (unsigned)max_new_tokens) {
            break;
        }
        const unsigned position = (unsigned)prompt_length + generated;
        const ap_uint<32> current_token = next_token;
        decode_token_dispatch(weights, scales_q24, params_q16, kv_cache,
                              current_token, position,
                              next_token, core_status);
        if (core_status != 2) {
            status = core_status;
            return;
        }
    }
    status = 2;
#else
    qwen2g_q10_t final_hidden[HIDDEN];
#pragma HLS BIND_STORAGE variable=final_hidden type=RAM_2P impl=BRAM
#pragma HLS ARRAY_PARTITION variable=final_hidden cyclic factor=K_LANES
    ap_uint<32> block_tokens[BATCH_TOKENS];
#pragma HLS ARRAY_PARTITION variable=block_tokens complete
    ap_uint<32> core_status = 0;

prefill_blocks:
    for (unsigned block_position = 0;
         block_position < (unsigned)prompt_length;
         block_position += BATCH_TOKENS) {
        unsigned active_tokens = (unsigned)prompt_length - block_position;
        if (active_tokens > BATCH_TOKENS) active_tokens = BATCH_TOKENS;
    load_prompt_block:
        for (unsigned token = 0; token < BATCH_TOKENS; ++token) {
#pragma HLS PIPELINE II=1
            block_tokens[token] = token < active_tokens
                ? prompt_tokens[block_position + token]
                : (ap_uint<32>)0;
        }
        const bool final_block =
            block_position + active_tokens == (unsigned)prompt_length;
        prefill_block_core(weights, scales_q24, params_q16, kv_cache,
                           block_tokens, block_position, active_tokens,
                           final_block, final_hidden, core_status);
        if (core_status != 2) {
            status = core_status;
            return;
        }
    }

    ap_uint<32> current_token = 0;
generate_tokens_shared_engine:
    for (unsigned generated = 0;
         generated < (unsigned)max_new_tokens; ++generated) {
        if (generated != 0) {
            const unsigned position =
                (unsigned)prompt_length + generated - 1;
        prepare_decode_block:
            for (unsigned token = 0; token < BATCH_TOKENS; ++token) {
#pragma HLS UNROLL
                block_tokens[token] = token == 0
                    ? current_token : (ap_uint<32>)0;
            }
            prefill_block_core(weights, scales_q24, params_q16, kv_cache,
                               block_tokens, position, 1, true,
                               final_hidden, core_status);
            if (core_status != 2) {
                status = core_status;
                return;
            }
        }

        const ap_uint<32> next_token =
            lm_head_argmax(weights, scales_q24, final_hidden);
        result_tokens[generated] = next_token;
        generated_count = generated + 1;
        current_token = next_token;
        if (next_token == eos_token_id ||
            generated + 1 == (unsigned)max_new_tokens) {
            break;
        }
    }
    status = 2;
#endif
}
