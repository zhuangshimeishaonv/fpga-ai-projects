#pragma once

#include <ap_int.h>

typedef ap_uint<512> qwen2g_weight_word_t;
typedef ap_uint<512> qwen2g_kv_word_t;
typedef ap_int<24> qwen2g_q10_t;

static const unsigned QWEN2G_PREFILL_TOKENS = 8;
static const unsigned QWEN2G_MAX_LINEAR_COLS = 8960;
static const unsigned QWEN2G_MAX_LINEAR_ROWS = 17920;

void qwen2g_decode_token(
    const qwen2g_weight_word_t *weights,
    const ap_uint<32> *scales_q24,
    const ap_int<16> *params_q16,
    qwen2g_kv_word_t *kv_cache,
    ap_uint<32> token_id,
    ap_uint<32> position,
    ap_uint<32> &next_token,
    ap_uint<32> &status);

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
    ap_uint<32> &status);

#ifdef QWEN2G_TESTING
void qwen2g_test_linear(
    const qwen2g_weight_word_t *weights,
    const ap_uint<32> *scales_q24,
    const qwen2g_q10_t *input,
    qwen2g_q10_t *output,
    unsigned rows,
    unsigned cols);

void qwen2g_test_batch_linear(
    const qwen2g_weight_word_t *weights,
    const ap_uint<32> *scales_q24,
    const qwen2g_q10_t input[QWEN2G_PREFILL_TOKENS][QWEN2G_MAX_LINEAR_COLS],
    qwen2g_q10_t output[QWEN2G_PREFILL_TOKENS][QWEN2G_MAX_LINEAR_ROWS],
    unsigned rows,
    unsigned cols,
    unsigned active_tokens);

void qwen2g_test_rmsnorm(
    const qwen2g_q10_t *input,
    const ap_int<16> *gamma_q14,
    qwen2g_q10_t *output);

void qwen2g_test_rope(
    qwen2g_q10_t *qkv,
    const ap_int<16> *trig_q15);

void qwen2g_test_swiglu(
    const qwen2g_q10_t *gate_up,
    qwen2g_q10_t *output);

void qwen2g_test_append_attention(
    qwen2g_q10_t *qkv,
    qwen2g_kv_word_t *kv_cache,
    unsigned position,
    qwen2g_q10_t *output);

void qwen2g_test_batch_append_attention(
    qwen2g_q10_t qkv[QWEN2G_PREFILL_TOKENS][QWEN2G_MAX_LINEAR_ROWS],
    qwen2g_kv_word_t *kv_cache,
    unsigned base_position,
    unsigned active_tokens,
    qwen2g_q10_t output[QWEN2G_PREFILL_TOKENS][QWEN2G_MAX_LINEAR_COLS]);
#endif
