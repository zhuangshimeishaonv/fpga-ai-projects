#include "transformer_ops.h"

#include "approx_luts.h"

static q6_10_t saturate_q6_10(ap_int<64> value) {
#pragma HLS INLINE
    if (value > 32767) return (q6_10_t)32767;
    if (value < -32768) return (q6_10_t)-32768;
    return (q6_10_t)value;
}

static ap_int<64> round_shift_signed(ap_int<64> value, unsigned shift) {
#pragma HLS INLINE
    if (shift == 0) return value;
    if (shift >= 63) return 0;
    const bool negative = value < 0;
    ap_uint<64> magnitude = negative ? (ap_uint<64>)(-value) : (ap_uint<64>)value;
    magnitude = (magnitude + ((ap_uint<64>)1 << (shift - 1))) >> shift;
    const ap_int<64> rounded = (ap_int<64>)magnitude;
    if (negative) return -rounded;
    return rounded;
}

static unsigned highest_set_bit(ap_uint<48> value) {
#pragma HLS INLINE off
    unsigned result = 0;
    bool found = false;
find_msb:
    for (int bit = 47; bit >= 0; --bit) {
#pragma HLS PIPELINE II=1
        if (!found && value[bit]) {
            result = (unsigned)bit;
            found = true;
        }
    }
    return result;
}

static ap_uint<32> reciprocal_sqrt_q20(ap_uint<48> value_q20) {
#pragma HLS INLINE off
    if (value_q20 == 0) return 0xFFFFFFFFU;

    const unsigned msb = highest_set_bit(value_q20);
    ap_uint<8> index;
    if (msb >= 8) {
        index = (ap_uint<8>)(value_q20 >> (msb - 8));
    } else {
        index = (ap_uint<8>)(value_q20 << (8 - msb));
    }

    ap_uint<48> base_q22 = INV_SQRT_MANTISSA_Q22[index];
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

    // For exponent = 2*n + 1, multiply by 1/sqrt(2), represented in Q1.16.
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

static ap_uint<25> exp_neg_pwl_q24(ap_uint<13> distance_q8) {
#pragma HLS INLINE
    if (distance_q8 >= 4096) return EXP_NEG_Q24[256];
    const ap_uint<8> index = distance_q8 >> 4;
    const ap_uint<4> fraction = distance_q8.range(3, 0);
    const ap_uint<25> y0 = EXP_NEG_Q24[index];
    const ap_uint<25> y1 = EXP_NEG_Q24[index + 1];
    const ap_uint<25> delta = y0 - y1;
    return y0 - (ap_uint<25>)((delta * fraction + 8) >> 4);
}

static ap_uint<16> sigmoid_pwl_q16(q6_10_t x) {
#pragma HLS INLINE
    const ap_int<17> raw = x;
    if (raw <= -8192) return SIGMOID_Q16[0];
    if (raw >= 8192) return SIGMOID_Q16[256];
    const ap_uint<15> offset = (ap_uint<15>)(raw + 8192);
    const ap_uint<8> index = offset >> 6;
    const ap_uint<6> fraction = offset.range(5, 0);
    const ap_uint<16> y0 = SIGMOID_Q16[index];
    const ap_uint<16> y1 = SIGMOID_Q16[index + 1];
    const ap_uint<17> delta = (ap_uint<17>)y1 - y0;
    return y0 + (ap_uint<16>)((delta * fraction + 32) >> 6);
}

void rmsnorm_accel(const q6_10_t *input,
                   const q2_14_t *weight,
                   q6_10_t *output,
                   unsigned length,
                   ap_uint<32> epsilon_q20) {
#pragma HLS INTERFACE m_axi port=input offset=slave bundle=gmem_io max_read_burst_length=64 depth=2048
#pragma HLS INTERFACE m_axi port=weight offset=slave bundle=gmem_param max_read_burst_length=64 depth=2048
#pragma HLS INTERFACE m_axi port=output offset=slave bundle=gmem_io max_write_burst_length=64 depth=2048
#pragma HLS INTERFACE s_axilite port=input bundle=control
#pragma HLS INTERFACE s_axilite port=weight bundle=control
#pragma HLS INTERFACE s_axilite port=output bundle=control
#pragma HLS INTERFACE s_axilite port=length bundle=control
#pragma HLS INTERFACE s_axilite port=epsilon_q20 bundle=control
#pragma HLS INTERFACE s_axilite port=return bundle=control
    if (length == 0 || length > TRANSFORMER_MAX_VECTOR) return;

    ap_uint<48> sum_sq_q20 = 0;
rms_sum:
    for (unsigned i = 0; i < length; ++i) {
#pragma HLS PIPELINE II=1
        const ap_int<32> sample = input[i];
        const ap_uint<32> square = (ap_uint<32>)(sample * sample);
        sum_sq_q20 += square;
    }
    const ap_uint<48> mean_q20 = (sum_sq_q20 + length / 2) / length + epsilon_q20;
    const ap_uint<32> inv_rms_q20 = reciprocal_sqrt_q20(mean_q20);

rms_apply:
    for (unsigned i = 0; i < length; ++i) {
#pragma HLS PIPELINE II=1
        const ap_int<64> product = (ap_int<64>)input[i] * (ap_int<64>)weight[i] *
                                   (ap_int<64>)inv_rms_q20;
        output[i] = saturate_q6_10(round_shift_signed(product, 34));
    }
}

void rope_accel(const pair_word_t *input_pairs,
                const pair_word_t *trig_pairs,
                pair_word_t *output_pairs,
                unsigned token_count,
                unsigned head_dim) {
#pragma HLS INTERFACE m_axi port=input_pairs offset=slave bundle=gmem_io max_read_burst_length=64 depth=16384
#pragma HLS INTERFACE m_axi port=trig_pairs offset=slave bundle=gmem_param max_read_burst_length=64 depth=16384
#pragma HLS INTERFACE m_axi port=output_pairs offset=slave bundle=gmem_io max_write_burst_length=64 depth=16384
#pragma HLS INTERFACE s_axilite port=input_pairs bundle=control
#pragma HLS INTERFACE s_axilite port=trig_pairs bundle=control
#pragma HLS INTERFACE s_axilite port=output_pairs bundle=control
#pragma HLS INTERFACE s_axilite port=token_count bundle=control
#pragma HLS INTERFACE s_axilite port=head_dim bundle=control
#pragma HLS INTERFACE s_axilite port=return bundle=control
    if (token_count == 0 || token_count > TRANSFORMER_MAX_TOKENS ||
        head_dim == 0 || head_dim > TRANSFORMER_MAX_HEAD_DIM || (head_dim & 1)) return;

    const unsigned pairs_per_token = head_dim / 2;
rope_tokens:
    for (unsigned token = 0; token < token_count; ++token) {
    rope_pairs:
        for (unsigned pair = 0; pair < pairs_per_token; ++pair) {
#pragma HLS PIPELINE II=1
            const unsigned word_index = token * pairs_per_token + pair;
            const pair_word_t data_word = input_pairs[word_index];
            const pair_word_t trig_word = trig_pairs[word_index];
            const ap_int<32> x0 = (q6_10_t)data_word.range(15, 0);
            const ap_int<32> x1 = (q6_10_t)data_word.range(31, 16);
            const ap_int<32> c = (q1_15_t)trig_word.range(15, 0);
            const ap_int<32> s = (q1_15_t)trig_word.range(31, 16);
            const q6_10_t y0 = saturate_q6_10(round_shift_signed((ap_int<64>)x0 * c - (ap_int<64>)x1 * s, 15));
            const q6_10_t y1 = saturate_q6_10(round_shift_signed((ap_int<64>)x0 * s + (ap_int<64>)x1 * c, 15));
            pair_word_t output_word = 0;
            output_word.range(15, 0) = y0;
            output_word.range(31, 16) = y1;
            output_pairs[word_index] = output_word;
        }
    }
}

void softmax_accel(const q8_8_t *input,
                   uq0_16_t *output,
                   unsigned length) {
#pragma HLS INTERFACE m_axi port=input offset=slave bundle=gmem_io max_read_burst_length=64 depth=2048
#pragma HLS INTERFACE m_axi port=output offset=slave bundle=gmem_io max_write_burst_length=64 depth=2048
#pragma HLS INTERFACE s_axilite port=input bundle=control
#pragma HLS INTERFACE s_axilite port=output bundle=control
#pragma HLS INTERFACE s_axilite port=length bundle=control
#pragma HLS INTERFACE s_axilite port=return bundle=control
    if (length == 0 || length > TRANSFORMER_MAX_VECTOR) return;

    q8_8_t maximum = input[0];
softmax_max:
    for (unsigned i = 1; i < length; ++i) {
#pragma HLS PIPELINE II=1
        if (input[i] > maximum) maximum = input[i];
    }

    ap_uint<25> exp_buffer[TRANSFORMER_MAX_VECTOR];
#pragma HLS BIND_STORAGE variable=exp_buffer type=RAM_1P impl=BRAM
    ap_uint<48> sum_q24 = 0;
softmax_exp:
    for (unsigned i = 0; i < length; ++i) {
#pragma HLS PIPELINE II=1
        ap_uint<17> distance = (ap_int<17>)maximum - (ap_int<17>)input[i];
        if (distance > 4096) distance = 4096;
        const ap_uint<25> value = exp_neg_pwl_q24((ap_uint<13>)distance);
        exp_buffer[i] = value;
        sum_q24 += value;
    }

    const ap_uint<64> reciprocal_q30 = (((ap_uint<64>)1 << 54) + sum_q24 / 2) / sum_q24;
softmax_normalize:
    for (unsigned i = 0; i < length; ++i) {
#pragma HLS PIPELINE II=1
        ap_uint<64> probability = ((ap_uint<64>)exp_buffer[i] * reciprocal_q30 +
                                   ((ap_uint<64>)1 << 37)) >> 38;
        if (probability > 65535) probability = 65535;
        output[i] = (uq0_16_t)probability;
    }
}

void swiglu_accel(const q6_10_t *gate,
                  const q6_10_t *up,
                  q6_10_t *output,
                  unsigned length) {
#pragma HLS INTERFACE m_axi port=gate offset=slave bundle=gmem_io max_read_burst_length=64 depth=2048
#pragma HLS INTERFACE m_axi port=up offset=slave bundle=gmem_rhs max_read_burst_length=64 depth=2048
#pragma HLS INTERFACE m_axi port=output offset=slave bundle=gmem_io max_write_burst_length=64 depth=2048
#pragma HLS INTERFACE s_axilite port=gate bundle=control
#pragma HLS INTERFACE s_axilite port=up bundle=control
#pragma HLS INTERFACE s_axilite port=output bundle=control
#pragma HLS INTERFACE s_axilite port=length bundle=control
#pragma HLS INTERFACE s_axilite port=return bundle=control
    if (length == 0 || length > TRANSFORMER_MAX_VECTOR) return;
swiglu_loop:
    for (unsigned i = 0; i < length; ++i) {
#pragma HLS PIPELINE II=1
        const ap_uint<16> sigmoid_q16 = sigmoid_pwl_q16(gate[i]);
        const ap_int<64> silu_q10 = round_shift_signed((ap_int<64>)gate[i] * sigmoid_q16, 16);
        output[i] = saturate_q6_10(round_shift_signed(silu_q10 * (ap_int<64>)up[i], 10));
    }
}

void elementwise_mul_accel(const q6_10_t *a,
                           const q6_10_t *b,
                           q6_10_t *output,
                           unsigned length) {
#pragma HLS INTERFACE m_axi port=a offset=slave bundle=gmem_io max_read_burst_length=64 depth=2048
#pragma HLS INTERFACE m_axi port=b offset=slave bundle=gmem_rhs max_read_burst_length=64 depth=2048
#pragma HLS INTERFACE m_axi port=output offset=slave bundle=gmem_io max_write_burst_length=64 depth=2048
#pragma HLS INTERFACE s_axilite port=a bundle=control
#pragma HLS INTERFACE s_axilite port=b bundle=control
#pragma HLS INTERFACE s_axilite port=output bundle=control
#pragma HLS INTERFACE s_axilite port=length bundle=control
#pragma HLS INTERFACE s_axilite port=return bundle=control
    if (length == 0 || length > TRANSFORMER_MAX_VECTOR) return;
elementwise_mul_loop:
    for (unsigned i = 0; i < length; ++i) {
#pragma HLS PIPELINE II=1
        output[i] = saturate_q6_10(round_shift_signed((ap_int<64>)a[i] * b[i], 10));
    }
}

void residual_requant_accel(const acc32_t *accum,
                            const q6_10_t *residual,
                            const requant_param_t *requant_params,
                            q6_10_t *output,
                            unsigned length,
                            q2_14_t residual_scale_q14) {
#pragma HLS INTERFACE m_axi port=accum offset=slave bundle=gmem_io max_read_burst_length=64 depth=2048
#pragma HLS INTERFACE m_axi port=residual offset=slave bundle=gmem_rhs max_read_burst_length=64 depth=2048
#pragma HLS INTERFACE m_axi port=requant_params offset=slave bundle=gmem_param max_read_burst_length=64 depth=2048
#pragma HLS INTERFACE m_axi port=output offset=slave bundle=gmem_io max_write_burst_length=64 depth=2048
#pragma HLS INTERFACE s_axilite port=accum bundle=control
#pragma HLS INTERFACE s_axilite port=residual bundle=control
#pragma HLS INTERFACE s_axilite port=requant_params bundle=control
#pragma HLS INTERFACE s_axilite port=output bundle=control
#pragma HLS INTERFACE s_axilite port=length bundle=control
#pragma HLS INTERFACE s_axilite port=residual_scale_q14 bundle=control
#pragma HLS INTERFACE s_axilite port=return bundle=control
    if (length == 0 || length > TRANSFORMER_MAX_VECTOR) return;

    requant_param_t param_cache[TRANSFORMER_MAX_VECTOR];
#pragma HLS BIND_STORAGE variable=param_cache type=RAM_1P impl=BRAM
    bool invalid_shift = false;
residual_param_load:
    for (unsigned i = 0; i < length; ++i) {
#pragma HLS PIPELINE II=1
        const requant_param_t packed = requant_params[i];
        param_cache[i] = packed;
        if ((ap_uint<6>)packed.range(37, 32) > 31) invalid_shift = true;
    }
    if (invalid_shift) return;

residual_loop:
    for (unsigned i = 0; i < length; ++i) {
#pragma HLS PIPELINE II=1
        const requant_param_t packed = param_cache[i];
        const ap_int<32> multiplier_q31 = (ap_int<32>)packed.range(31, 0);
        const ap_uint<6> shift = (ap_uint<6>)packed.range(37, 32);
        const ap_int<64> requantized = round_shift_signed(
            (ap_int<64>)accum[i] * multiplier_q31, 31 + (unsigned)shift);
        const ap_int<64> residual_term = round_shift_signed((ap_int<64>)residual[i] * residual_scale_q14, 14);
        output[i] = saturate_q6_10(requantized + residual_term);
    }
}

void causal_attention_accel(const q6_10_t *query,
                            const q6_10_t *key,
                            const q6_10_t *value,
                            q6_10_t *key_cache,
                            q6_10_t *value_cache,
                            q6_10_t *output,
                            unsigned position,
                            unsigned n_head,
                            unsigned head_dim,
                            ap_uint<32> attention_scale_q20) {
#pragma HLS INTERFACE m_axi port=query offset=slave bundle=gmem_input max_read_burst_length=64 depth=512
#pragma HLS INTERFACE m_axi port=key offset=slave bundle=gmem_input max_read_burst_length=64 depth=512
#pragma HLS INTERFACE m_axi port=value offset=slave bundle=gmem_input max_read_burst_length=64 depth=512
#pragma HLS INTERFACE m_axi port=key_cache offset=slave bundle=gmem_k_cache max_read_burst_length=64 max_write_burst_length=64 depth=131072
#pragma HLS INTERFACE m_axi port=value_cache offset=slave bundle=gmem_v_cache max_read_burst_length=64 max_write_burst_length=64 depth=131072
#pragma HLS INTERFACE m_axi port=output offset=slave bundle=gmem_output max_write_burst_length=64 depth=512
#pragma HLS INTERFACE s_axilite port=query bundle=control
#pragma HLS INTERFACE s_axilite port=key bundle=control
#pragma HLS INTERFACE s_axilite port=value bundle=control
#pragma HLS INTERFACE s_axilite port=key_cache bundle=control
#pragma HLS INTERFACE s_axilite port=value_cache bundle=control
#pragma HLS INTERFACE s_axilite port=output bundle=control
#pragma HLS INTERFACE s_axilite port=position bundle=control
#pragma HLS INTERFACE s_axilite port=n_head bundle=control
#pragma HLS INTERFACE s_axilite port=head_dim bundle=control
#pragma HLS INTERFACE s_axilite port=attention_scale_q20 bundle=control
#pragma HLS INTERFACE s_axilite port=return bundle=control
    if (position >= TRANSFORMER_MAX_TOKENS || n_head == 0 ||
        n_head > TRANSFORMER_MAX_HEADS || head_dim == 0 ||
        head_dim > TRANSFORMER_MAX_HEAD_DIM) return;

    const unsigned vector_length = n_head * head_dim;
    q6_10_t query_buffer[TRANSFORMER_MAX_HEADS * TRANSFORMER_MAX_HEAD_DIM];
#pragma HLS BIND_STORAGE variable=query_buffer type=RAM_1P impl=BRAM

attention_load_and_append:
    for (unsigned i = 0; i < vector_length; ++i) {
#pragma HLS PIPELINE II=1
        query_buffer[i] = query[i];
        const unsigned cache_index = position * vector_length + i;
        key_cache[cache_index] = key[i];
        value_cache[cache_index] = value[i];
    }

    q8_8_t score_buffer[TRANSFORMER_MAX_TOKENS];
    ap_uint<25> exp_buffer[TRANSFORMER_MAX_TOKENS];
    uq0_16_t probability_buffer[TRANSFORMER_MAX_TOKENS];
#pragma HLS BIND_STORAGE variable=score_buffer type=RAM_1P impl=BRAM
#pragma HLS BIND_STORAGE variable=exp_buffer type=RAM_1P impl=BRAM
#pragma HLS BIND_STORAGE variable=probability_buffer type=RAM_1P impl=BRAM

attention_heads:
    for (unsigned head = 0; head < n_head; ++head) {
        q8_8_t maximum = -32768;
    attention_scores:
        for (unsigned token = 0; token <= position; ++token) {
            ap_int<48> dot_q20 = 0;
        attention_dot:
            for (unsigned dim = 0; dim < head_dim; ++dim) {
#pragma HLS PIPELINE II=1
                const unsigned q_index = head * head_dim + dim;
                const unsigned cache_index = token * vector_length + q_index;
                dot_q20 += (ap_int<32>)query_buffer[q_index] *
                           (ap_int<32>)key_cache[cache_index];
            }
            const ap_int<64> scaled = round_shift_signed(
                (ap_int<64>)dot_q20 * attention_scale_q20, 32);
            q8_8_t score;
            if (scaled > 32767) score = 32767;
            else if (scaled < -32768) score = -32768;
            else score = (q8_8_t)scaled;
            score_buffer[token] = score;
            if (score > maximum) maximum = score;
        }

        ap_uint<48> exp_sum_q24 = 0;
    attention_exp:
        for (unsigned token = 0; token <= position; ++token) {
#pragma HLS PIPELINE II=1
            ap_uint<17> distance = (ap_int<17>)maximum -
                                   (ap_int<17>)score_buffer[token];
            if (distance > 4096) distance = 4096;
            const ap_uint<25> exp_value = exp_neg_pwl_q24((ap_uint<13>)distance);
            exp_buffer[token] = exp_value;
            exp_sum_q24 += exp_value;
        }

        const ap_uint<64> reciprocal_q30 =
            (((ap_uint<64>)1 << 54) + exp_sum_q24 / 2) / exp_sum_q24;
    attention_probabilities:
        for (unsigned token = 0; token <= position; ++token) {
#pragma HLS PIPELINE II=1
            ap_uint<64> probability =
                ((ap_uint<64>)exp_buffer[token] * reciprocal_q30 +
                 ((ap_uint<64>)1 << 37)) >> 38;
            if (probability > 65535) probability = 65535;
            probability_buffer[token] = (uq0_16_t)probability;
        }

        ap_int<64> context_acc[TRANSFORMER_MAX_HEAD_DIM];
#pragma HLS ARRAY_PARTITION variable=context_acc cyclic factor=4 dim=1
    attention_context_clear:
        for (unsigned dim = 0; dim < head_dim; ++dim) {
#pragma HLS PIPELINE II=1
            context_acc[dim] = 0;
        }
    attention_context_tokens:
        for (unsigned token = 0; token <= position; ++token) {
        attention_context_dims:
            for (unsigned dim = 0; dim < head_dim; ++dim) {
#pragma HLS PIPELINE II=1
                const unsigned cache_index =
                    token * vector_length + head * head_dim + dim;
                context_acc[dim] +=
                    (ap_int<64>)value_cache[cache_index] * probability_buffer[token];
            }
        }
    attention_context_write:
        for (unsigned dim = 0; dim < head_dim; ++dim) {
#pragma HLS PIPELINE II=1
            output[head * head_dim + dim] =
                saturate_q6_10(round_shift_signed(context_acc[dim], 16));
        }
    }
}
