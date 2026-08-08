#pragma once

#include <ap_int.h>

static const unsigned TRANSFORMER_MAX_VECTOR = 2048;
static const unsigned TRANSFORMER_MAX_TOKENS = 256;
static const unsigned TRANSFORMER_MAX_HEAD_DIM = 128;
static const unsigned TRANSFORMER_MAX_HEADS = 4;

// Raw fixed-point storage formats used at the AXI memory boundary.
typedef ap_int<16> q6_10_t;
typedef ap_int<16> q2_14_t;
typedef ap_int<16> q8_8_t;
typedef ap_int<16> q1_15_t;
typedef ap_uint<16> uq0_16_t;
typedef ap_int<32> acc32_t;
typedef ap_uint<32> pair_word_t;
typedef ap_uint<64> requant_param_t;

void rmsnorm_accel(const q6_10_t *input,
                   const q2_14_t *weight,
                   q6_10_t *output,
                   unsigned length,
                   ap_uint<32> epsilon_q20);

void rope_accel(const pair_word_t *input_pairs,
                const pair_word_t *trig_pairs,
                pair_word_t *output_pairs,
                unsigned token_count,
                unsigned head_dim);

void softmax_accel(const q8_8_t *input,
                   uq0_16_t *output,
                   unsigned length);

void swiglu_accel(const q6_10_t *gate,
                  const q6_10_t *up,
                  q6_10_t *output,
                  unsigned length);

void elementwise_mul_accel(const q6_10_t *a,
                           const q6_10_t *b,
                           q6_10_t *output,
                           unsigned length);

void residual_requant_accel(const acc32_t *accum,
                            const q6_10_t *residual,
                            const requant_param_t *requant_params,
                            q6_10_t *output,
                            unsigned length,
                            q2_14_t residual_scale_q14);

void causal_attention_accel(const q6_10_t *query,
                            const q6_10_t *key,
                            const q6_10_t *value,
                            q6_10_t *key_cache,
                            q6_10_t *value_cache,
                            q6_10_t *output,
                            unsigned position,
                            unsigned n_head,
                            unsigned head_dim,
                            ap_uint<32> attention_scale_q20);
