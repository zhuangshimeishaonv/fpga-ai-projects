#include "qwen2g_decode.h"

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <vector>

namespace {

constexpr unsigned kHidden = 1536;
constexpr unsigned kIntermediate = 8960;
constexpr unsigned kQkvRows = 2048;
constexpr unsigned kQHeads = 12;
constexpr unsigned kKvHeads = 2;
constexpr unsigned kHeadDim = 128;
constexpr unsigned kContext = 4096;
constexpr unsigned kKvGroups = 8;

int64_t round_shift(int64_t value, unsigned shift) {
    if (shift == 0) return value;
    const uint64_t magnitude = value < 0 ? static_cast<uint64_t>(-value)
                                         : static_cast<uint64_t>(value);
    const int64_t rounded = static_cast<int64_t>(
        (magnitude + (uint64_t{1} << (shift - 1))) >> shift);
    return value < 0 ? -rounded : rounded;
}

int16_t saturate_i16(int64_t value) {
    if (value > 32767) return 32767;
    if (value < -32768) return -32768;
    return static_cast<int16_t>(value);
}

int8_t weight_value(unsigned row, unsigned col) {
    return static_cast<int8_t>(((row * 29 + col * 17 + 11) % 31) - 15);
}

bool test_linear() {
    constexpr unsigned rows = 7;
    constexpr unsigned cols = 19;
    constexpr unsigned row_tiles = (rows + 3) / 4;
    constexpr unsigned k_tiles = (cols + 15) / 16;
    std::vector<qwen2g_weight_word_t> weights(row_tiles * k_tiles);
    std::vector<ap_uint<32>> scales(rows);
    std::vector<qwen2g_q10_t> input(cols);
    std::vector<qwen2g_q10_t> output(rows);

    for (unsigned row_tile = 0; row_tile < row_tiles; ++row_tile) {
        for (unsigned k_tile = 0; k_tile < k_tiles; ++k_tile) {
            qwen2g_weight_word_t word = 0;
            for (unsigned m = 0; m < 4; ++m) {
                for (unsigned k = 0; k < 16; ++k) {
                    const unsigned row = row_tile * 4 + m;
                    const unsigned col = k_tile * 16 + k;
                    const int8_t value = row < rows && col < cols
                        ? weight_value(row, col) : 0;
                    word.range((m * 16 + k) * 8 + 7, (m * 16 + k) * 8) =
                        static_cast<uint8_t>(value);
                }
            }
            weights[row_tile * k_tiles + k_tile] = word;
        }
    }
    for (unsigned col = 0; col < cols; ++col) {
        input[col] = static_cast<int16_t>(((col * 379 + 97) % 4001) - 2000);
    }
    for (unsigned row = 0; row < rows; ++row) {
        scales[row] = 140000U + row * 17003U;
    }

    qwen2g_test_linear(weights.data(), scales.data(), input.data(),
                       output.data(), rows, cols);

    int maximum = 1;
    for (unsigned col = 0; col < cols; ++col) {
        const int value = static_cast<int16_t>(input[col]);
        const int magnitude = value < 0 ? -value : value;
        if (magnitude > maximum) maximum = magnitude;
    }
    const uint64_t reciprocal_q24 =
        ((uint64_t{127} << 24) + maximum / 2) / maximum;
    std::vector<int8_t> input_q(cols);
    for (unsigned col = 0; col < cols; ++col) {
        int64_t value = round_shift(
            static_cast<int16_t>(input[col]) * reciprocal_q24, 24);
        if (value > 127) value = 127;
        if (value < -127) value = -127;
        input_q[col] = static_cast<int8_t>(value);
    }
    for (unsigned row = 0; row < rows; ++row) {
        int32_t accumulator = 0;
        for (unsigned col = 0; col < cols; ++col) {
            accumulator += static_cast<int32_t>(input_q[col]) *
                           static_cast<int32_t>(weight_value(row, col));
        }
        const uint64_t requant_q24 =
            (static_cast<uint64_t>(maximum) *
             static_cast<uint32_t>(scales[row]) + 63) / 127;
        const int16_t expected = saturate_i16(
            round_shift(static_cast<int64_t>(accumulator) * requant_q24, 24));
        const int16_t actual = static_cast<int16_t>(output[row]);
        if (actual != expected) {
            std::printf("linear mismatch row=%u actual=%d expected=%d\n",
                        row, actual, expected);
            return false;
        }
    }
    std::puts("QWEN2G_LINEAR_BITEXACT_PASS");
    return true;
}

bool test_batch_linear() {
    constexpr unsigned rows = 9;
    constexpr unsigned cols = 37;
    constexpr unsigned row_tiles = (rows + 3) / 4;
    constexpr unsigned k_tiles = (cols + 15) / 16;
    std::vector<qwen2g_weight_word_t> weights(row_tiles * k_tiles);
    std::vector<ap_uint<32>> scales(rows);
    static qwen2g_q10_t input[QWEN2G_PREFILL_TOKENS][QWEN2G_MAX_LINEAR_COLS];
    static qwen2g_q10_t output[QWEN2G_PREFILL_TOKENS][QWEN2G_MAX_LINEAR_ROWS];
    std::vector<qwen2g_q10_t> scalar_output(rows);

    for (unsigned row_tile = 0; row_tile < row_tiles; ++row_tile) {
        for (unsigned k_tile = 0; k_tile < k_tiles; ++k_tile) {
            qwen2g_weight_word_t word = 0;
            for (unsigned m = 0; m < 4; ++m) {
                for (unsigned k = 0; k < 16; ++k) {
                    const unsigned row = row_tile * 4 + m;
                    const unsigned col = k_tile * 16 + k;
                    const int8_t value = row < rows && col < cols
                        ? weight_value(row, col) : 0;
                    word.range((m * 16 + k) * 8 + 7, (m * 16 + k) * 8) =
                        static_cast<uint8_t>(value);
                }
            }
            weights[row_tile * k_tiles + k_tile] = word;
        }
    }
    for (unsigned row = 0; row < rows; ++row) {
        scales[row] = 180000U + row * 9137U;
    }
    for (unsigned token = 0; token < QWEN2G_PREFILL_TOKENS; ++token) {
        for (unsigned col = 0; col < cols; ++col) {
            input[token][col] = static_cast<int16_t>(
                ((token * 811 + col * 379 + 97) % 6001) - 3000);
        }
    }

    const unsigned active_cases[] = {1, 3, 8};
    for (unsigned case_index = 0; case_index < 3; ++case_index) {
        const unsigned active = active_cases[case_index];
        qwen2g_test_batch_linear(weights.data(), scales.data(), input, output,
                                 rows, cols, active);
        for (unsigned token = 0; token < active; ++token) {
            qwen2g_test_linear(weights.data(), scales.data(), input[token],
                               scalar_output.data(), rows, cols);
            for (unsigned row = 0; row < rows; ++row) {
                const int16_t expected = static_cast<int16_t>(scalar_output[row]);
                const int16_t actual = static_cast<int16_t>(output[token][row]);
                if (actual != expected) {
                    std::printf(
                        "batch linear mismatch active=%u token=%u row=%u actual=%d expected=%d\n",
                        active, token, row, actual, expected);
                    return false;
                }
            }
        }
        for (unsigned token = active; token < QWEN2G_PREFILL_TOKENS; ++token) {
            for (unsigned row = 0; row < rows; ++row) {
                if (static_cast<int16_t>(output[token][row]) != 0) {
                    std::printf(
                        "inactive batch lane not zero active=%u token=%u row=%u\n",
                        active, token, row);
                    return false;
                }
            }
        }
    }
    std::puts("QWEN2G_BATCH_LINEAR_BITEXACT_PASS");
    return true;
}

bool test_rmsnorm() {
    std::vector<qwen2g_q10_t> input(kHidden);
    std::vector<ap_int<16>> gamma(kHidden);
    std::vector<qwen2g_q10_t> output(kHidden);
    long double sum_sq = 0.0L;
    for (unsigned i = 0; i < kHidden; ++i) {
        const int16_t value = static_cast<int16_t>((i * 53) % 3001) - 1500;
        input[i] = value;
        gamma[i] = static_cast<int16_t>(15000 + (i % 257));
        sum_sq += static_cast<long double>(value) * value;
    }
    qwen2g_test_rmsnorm(input.data(), gamma.data(), output.data());
    const long double mean_q20 = sum_sq / kHidden + 1.0L;
    long double max_error = 0.0L;
    for (unsigned i = 0; i < kHidden; ++i) {
        const long double expected =
            static_cast<int16_t>(input[i]) *
            (static_cast<int16_t>(gamma[i]) / 16384.0L) *
            (1024.0L / std::sqrt(mean_q20));
        const long double error = std::fabs(
            static_cast<long double>(static_cast<int16_t>(output[i])) - expected);
        if (error > max_error) max_error = error;
    }
    std::printf("QWEN2G_RMSNORM_MAX_RAW_ERROR=%.6Lf\n", max_error);
    return max_error <= 12.0L;
}

bool test_rope() {
    std::vector<qwen2g_q10_t> qkv(kQkvRows);
    std::vector<ap_int<16>> trig(kHeadDim);
    for (unsigned i = 0; i < kQkvRows; ++i) {
        qkv[i] = static_cast<int16_t>((i * 31) % 2001) - 1000;
    }
    const std::vector<qwen2g_q10_t> before = qkv;
    for (unsigned pair = 0; pair < kHeadDim / 2; ++pair) {
        trig[pair * 2] = 0;
        trig[pair * 2 + 1] = 32767;
    }
    qwen2g_test_rope(qkv.data(), trig.data());
    for (unsigned head = 0; head < kQHeads + kKvHeads; ++head) {
        const unsigned base = head < kQHeads
            ? head * kHeadDim
            : kHidden + (head - kQHeads) * kHeadDim;
        for (unsigned pair = 0; pair < kHeadDim / 2; ++pair) {
            const int16_t x0 = static_cast<int16_t>(before[base + pair]);
            const int16_t x1 = static_cast<int16_t>(before[base + pair + kHeadDim / 2]);
            const int16_t expected0 = saturate_i16(round_shift(-int64_t{x1} * 32767, 15));
            const int16_t expected1 = saturate_i16(round_shift(int64_t{x0} * 32767, 15));
            if (static_cast<int16_t>(qkv[base + pair]) != expected0 ||
                static_cast<int16_t>(qkv[base + pair + kHeadDim / 2]) != expected1) {
                std::printf("rope mismatch head=%u pair=%u\n", head, pair);
                return false;
            }
        }
    }
    std::puts("QWEN2G_ROPE_BITEXACT_PASS");
    return true;
}

bool test_swiglu() {
    std::vector<qwen2g_q10_t> gate_up(2 * kIntermediate);
    std::vector<qwen2g_q10_t> output(kIntermediate);
    for (unsigned i = 0; i < kIntermediate; ++i) {
        gate_up[i] = static_cast<int16_t>((i * 17) % 4097) - 2048;
        gate_up[kIntermediate + i] = static_cast<int16_t>((i * 23) % 3001) - 1500;
    }
    qwen2g_test_swiglu(gate_up.data(), output.data());
    long double max_error = 0.0L;
    for (unsigned i = 0; i < kIntermediate; ++i) {
        const long double gate = static_cast<int16_t>(gate_up[i]) / 1024.0L;
        const long double up = static_cast<int16_t>(gate_up[kIntermediate + i]) / 1024.0L;
        const long double expected = gate / (1.0L + std::exp(-gate)) * up * 1024.0L;
        const long double error = std::fabs(
            static_cast<long double>(static_cast<int16_t>(output[i])) - expected);
        if (error > max_error) max_error = error;
    }
    std::printf("QWEN2G_SWIGLU_MAX_RAW_ERROR=%.6Lf\n", max_error);
    return max_error <= 4.0L;
}

bool test_attention() {
    const unsigned value_base = kKvHeads * kContext * kKvGroups;
    std::vector<qwen2g_kv_word_t> cache(value_base * 2);
    std::vector<qwen2g_q10_t> qkv(kQkvRows);
    std::vector<qwen2g_q10_t> output(kHidden);

    for (unsigned head = 0; head < kKvHeads; ++head) {
        const int16_t value = head == 0 ? 1000 : 2000;
        for (unsigned dim = 0; dim < kHeadDim; ++dim) {
            qkv[kHidden + kKvHeads * kHeadDim + head * kHeadDim + dim] = value;
        }
    }
    qwen2g_test_append_attention(qkv.data(), cache.data(), 0, output.data());
    for (unsigned q_head = 0; q_head < kQHeads; ++q_head) {
        const int16_t expected = q_head < 6 ? 1000 : 2000;
        for (unsigned dim = 0; dim < kHeadDim; ++dim) {
            if (static_cast<int16_t>(output[q_head * kHeadDim + dim]) != expected) {
                std::printf("attention pos0 mismatch head=%u dim=%u\n", q_head, dim);
                return false;
            }
        }
    }

    for (unsigned head = 0; head < kKvHeads; ++head) {
        const int16_t value = head == 0 ? -500 : 0;
        for (unsigned dim = 0; dim < kHeadDim; ++dim) {
            qkv[kHidden + kKvHeads * kHeadDim + head * kHeadDim + dim] = value;
        }
    }
    qwen2g_test_append_attention(qkv.data(), cache.data(), 1, output.data());
    for (unsigned q_head = 0; q_head < kQHeads; ++q_head) {
        const int16_t expected = q_head < 6 ? 250 : 1000;
        for (unsigned dim = 0; dim < kHeadDim; ++dim) {
            if (static_cast<int16_t>(output[q_head * kHeadDim + dim]) != expected) {
                std::printf("attention pos1 mismatch head=%u dim=%u actual=%d expected=%d\n",
                            q_head, dim,
                            static_cast<int16_t>(output[q_head * kHeadDim + dim]), expected);
                return false;
            }
        }
    }
    std::puts("QWEN2G_GQA_KV_BITEXACT_PASS");
    return true;
}

bool test_batch_attention() {
    constexpr unsigned active = 3;
    const unsigned cache_words = 2 * kKvHeads * kContext * kKvGroups;
    std::vector<qwen2g_kv_word_t> batch_cache(cache_words);
    std::vector<qwen2g_kv_word_t> scalar_cache(cache_words);
    static qwen2g_q10_t qkv[QWEN2G_PREFILL_TOKENS][QWEN2G_MAX_LINEAR_ROWS];
    static qwen2g_q10_t batch_output[QWEN2G_PREFILL_TOKENS][QWEN2G_MAX_LINEAR_COLS];
    std::vector<qwen2g_q10_t> scalar_output(kHidden);

    for (unsigned token = 0; token < active; ++token) {
        for (unsigned i = 0; i < kQkvRows; ++i) {
            qkv[token][i] = 0;
        }
        for (unsigned head = 0; head < kQHeads; ++head) {
            for (unsigned dim = 0; dim < kHeadDim; ++dim) {
                qkv[token][head * kHeadDim + dim] = static_cast<int16_t>(
                    ((token * 37 + head * 19 + dim * 7) % 129) - 64);
            }
        }
        for (unsigned head = 0; head < kKvHeads; ++head) {
            for (unsigned dim = 0; dim < kHeadDim; ++dim) {
                qkv[token][kHidden + head * kHeadDim + dim] =
                    static_cast<int16_t>(
                        ((token * 43 + head * 23 + dim * 11) % 161) - 80);
                qkv[token][kHidden + kKvHeads * kHeadDim +
                           head * kHeadDim + dim] = static_cast<int16_t>(
                    token * 300 + head * 120 + (dim % 17) - 40);
            }
        }
    }

    qwen2g_test_batch_append_attention(
        qkv, batch_cache.data(), 0, active, batch_output);
    for (unsigned token = 0; token < active; ++token) {
        qwen2g_test_append_attention(
            qkv[token], scalar_cache.data(), token, scalar_output.data());
        for (unsigned i = 0; i < kHidden; ++i) {
            const int16_t expected = static_cast<int16_t>(scalar_output[i]);
            const int16_t actual = static_cast<int16_t>(batch_output[token][i]);
            if (actual != expected) {
                std::printf(
                    "batch attention mismatch token=%u index=%u actual=%d expected=%d\n",
                    token, i, actual, expected);
                return false;
            }
        }
    }
    std::puts("QWEN2G_BATCH_ATTENTION_BITEXACT_PASS");
    return true;
}

bool test_wide_attention_score_and_kv() {
    const unsigned value_base = kKvHeads * kContext * kKvGroups;
    std::vector<qwen2g_kv_word_t> cache(value_base * 2);
    std::vector<qwen2g_q10_t> qkv(kQkvRows);
    std::vector<qwen2g_q10_t> output(kHidden);

    for (unsigned head = 0; head < kKvHeads; ++head) {
        for (unsigned dim = 0; dim < kHeadDim; ++dim) {
            qkv[kHidden + head * kHeadDim + dim] = 20000;
            qkv[kHidden + kKvHeads * kHeadDim +
                head * kHeadDim + dim] = 1000000;
        }
    }
    qwen2g_test_append_attention(qkv.data(), cache.data(), 0, output.data());

    for (unsigned head = 0; head < kQHeads; ++head) {
        for (unsigned dim = 0; dim < kHeadDim; ++dim) {
            qkv[head * kHeadDim + dim] = 20000;
        }
    }
    for (unsigned head = 0; head < kKvHeads; ++head) {
        for (unsigned dim = 0; dim < kHeadDim; ++dim) {
            qkv[kHidden + head * kHeadDim + dim] = 5000;
            qkv[kHidden + kKvHeads * kHeadDim +
                head * kHeadDim + dim] = -1000000;
        }
    }
    qwen2g_test_append_attention(qkv.data(), cache.data(), 1, output.data());

    for (unsigned i = 0; i < kHidden; ++i) {
        const int64_t actual = static_cast<int64_t>(output[i]);
        if (actual < 999000 || actual > 1000000) {
            std::printf(
                "wide attention mismatch index=%u actual=%lld\n",
                i, static_cast<long long>(actual));
            return false;
        }
    }
    std::puts("QWEN2G_WIDE_ATTENTION_SCORE_KV_PASS");
    return true;
}

}  // namespace

int main() {
    const bool ok = test_linear() && test_batch_linear() &&
                    test_rmsnorm() && test_rope() &&
                    test_swiglu() && test_attention() &&
                    test_batch_attention() &&
                    test_wide_attention_score_and_kv();
    if (!ok) return 1;
    std::puts("QWEN2G_DECODE_KERNEL_CSIM_PASS");
    return 0;
}
