#include "transformer_ops.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <iomanip>
#include <iostream>
#include <random>
#include <vector>

static int16_t quantize_signed(double value, unsigned fractional_bits) {
    const double scaled = std::round(value * (double)(1U << fractional_bits));
    if (scaled > 32767.0) return 32767;
    if (scaled < -32768.0) return -32768;
    return (int16_t)scaled;
}

static double q6_value(q6_10_t value) {
    return (double)(int16_t)value / 1024.0;
}

static double q8_value(q8_8_t value) {
    return (double)(int16_t)value / 256.0;
}

static int64_t round_shift_reference(int64_t value, unsigned shift) {
    if (shift == 0) return value;
    if (shift >= 63) return 0;
    const bool negative = value < 0;
    uint64_t magnitude = negative ? (uint64_t)(-value) : (uint64_t)value;
    magnitude = (magnitude + (UINT64_C(1) << (shift - 1))) >> shift;
    return negative ? -(int64_t)magnitude : (int64_t)magnitude;
}

static int16_t saturate_reference(int64_t value) {
    if (value > 32767) return 32767;
    if (value < -32768) return -32768;
    return (int16_t)value;
}

struct ErrorStats {
    double max_abs = 0.0;
    double sum_sq = 0.0;
    unsigned count = 0;

    void add(double actual, double expected) {
        const double error = std::abs(actual - expected);
        max_abs = std::max(max_abs, error);
        sum_sq += error * error;
        ++count;
    }

    double rmse() const {
        return count ? std::sqrt(sum_sq / count) : 0.0;
    }
};

static bool test_rmsnorm() {
    std::mt19937 rng(101);
    std::uniform_real_distribution<double> w_dist(0.75, 1.25);
    const unsigned lengths[] = {13, 128, 384, 2048};
    const double amplitudes[] = {0.02, 0.5, 2.5, 20.0};
    ErrorStats stats;

    for (unsigned case_index = 0; case_index < 4; ++case_index) {
        const unsigned length = lengths[case_index];
        std::uniform_real_distribution<double> x_dist(-amplitudes[case_index], amplitudes[case_index]);
        std::vector<q6_10_t> input(length), output(length);
        std::vector<q2_14_t> weight(length);
        double mean_square = 0.0;
        for (unsigned i = 0; i < length; ++i) {
            input[i] = quantize_signed(x_dist(rng), 10);
            weight[i] = quantize_signed(w_dist(rng), 14);
            const double x = q6_value(input[i]);
            mean_square += x * x;
        }
        mean_square /= length;
        const uint32_t epsilon_q20 = 10;
        const double epsilon = (double)epsilon_q20 / (1U << 20);
        rmsnorm_accel(input.data(), weight.data(), output.data(), length, epsilon_q20);
        for (unsigned i = 0; i < length; ++i) {
            const double expected = q6_value(input[i]) *
                                    ((double)(int16_t)weight[i] / 16384.0) /
                                    std::sqrt(mean_square + epsilon);
            stats.add(q6_value(output[i]), expected);
        }
    }

    const bool ok = stats.max_abs <= 0.012 && stats.rmse() <= 0.004;
    std::cout << "RMSNorm       max_abs=" << stats.max_abs
              << " rmse=" << stats.rmse() << (ok ? " PASS\n" : " FAIL\n");
    return ok;
}

static bool test_rope() {
    const unsigned tokens = 7;
    const unsigned head_dim = 32;
    const unsigned pairs = head_dim / 2;
    std::mt19937 rng(202);
    std::uniform_real_distribution<double> x_dist(-3.0, 3.0);
    std::vector<q6_10_t> input(tokens * head_dim), output(tokens * head_dim);
    std::vector<q1_15_t> cos_table(tokens * pairs), sin_table(tokens * pairs);
    std::vector<pair_word_t> input_pairs(tokens * pairs), trig_pairs(tokens * pairs),
                             output_pairs(tokens * pairs);
    for (auto &value : input) value = quantize_signed(x_dist(rng), 10);
    for (unsigned token = 0; token < tokens; ++token) {
        for (unsigned pair = 0; pair < pairs; ++pair) {
            const double theta = token * std::pow(10000.0, -(2.0 * pair) / head_dim);
            cos_table[token * pairs + pair] = quantize_signed(std::cos(theta), 15);
            sin_table[token * pairs + pair] = quantize_signed(std::sin(theta), 15);
        }
    }

    for (unsigned i = 0; i < tokens * pairs; ++i) {
        input_pairs[i].range(15, 0) = input[i * 2];
        input_pairs[i].range(31, 16) = input[i * 2 + 1];
        trig_pairs[i].range(15, 0) = cos_table[i];
        trig_pairs[i].range(31, 16) = sin_table[i];
    }
    rope_accel(input_pairs.data(), trig_pairs.data(), output_pairs.data(), tokens, head_dim);
    for (unsigned i = 0; i < tokens * pairs; ++i) {
        output[i * 2] = (q6_10_t)output_pairs[i].range(15, 0);
        output[i * 2 + 1] = (q6_10_t)output_pairs[i].range(31, 16);
    }
    ErrorStats stats;
    for (unsigned token = 0; token < tokens; ++token) {
        for (unsigned pair = 0; pair < pairs; ++pair) {
            const unsigned index = token * head_dim + pair * 2;
            const unsigned trig = token * pairs + pair;
            const double x0 = q6_value(input[index]);
            const double x1 = q6_value(input[index + 1]);
            const double c = (double)(int16_t)cos_table[trig] / 32768.0;
            const double s = (double)(int16_t)sin_table[trig] / 32768.0;
            stats.add(q6_value(output[index]), x0 * c - x1 * s);
            stats.add(q6_value(output[index + 1]), x0 * s + x1 * c);
        }
    }
    const bool ok = stats.max_abs <= 0.0011;
    std::cout << "RoPE          max_abs=" << stats.max_abs
              << " rmse=" << stats.rmse() << (ok ? " PASS\n" : " FAIL\n");
    return ok;
}

static bool run_softmax_case(const std::vector<double> &values, ErrorStats &stats,
                             int &worst_sum_error) {
    const unsigned length = (unsigned)values.size();
    std::vector<q8_8_t> input(length);
    std::vector<uq0_16_t> output(length);
    for (unsigned i = 0; i < length; ++i) input[i] = quantize_signed(values[i], 8);
    softmax_accel(input.data(), output.data(), length);

    double maximum = q8_value(input[0]);
    for (unsigned i = 1; i < length; ++i) maximum = std::max(maximum, q8_value(input[i]));
    double sum = 0.0;
    for (unsigned i = 0; i < length; ++i) sum += std::exp(q8_value(input[i]) - maximum);
    uint64_t raw_sum = 0;
    for (unsigned i = 0; i < length; ++i) {
        const double expected = std::exp(q8_value(input[i]) - maximum) / sum;
        const double actual = (double)(uint16_t)output[i] / 65536.0;
        stats.add(actual, expected);
        raw_sum += (uint16_t)output[i];
    }
    worst_sum_error = std::max(worst_sum_error, (int)std::llabs((int64_t)raw_sum - 65536));
    return true;
}

static bool test_softmax() {
    std::mt19937 rng(303);
    std::uniform_real_distribution<double> dist(-8.0, 8.0);
    ErrorStats stats;
    int worst_sum_error = 0;
    for (unsigned length : {13U, 128U, 2048U}) {
        std::vector<double> values(length);
        for (auto &value : values) value = dist(rng);
        run_softmax_case(values, stats, worst_sum_error);
    }
    run_softmax_case({31.0, -31.0, -12.0, 30.0, 0.0}, stats, worst_sum_error);
    const bool ok = stats.max_abs <= 0.00020 && worst_sum_error <= 1100;
    std::cout << "Softmax       max_abs=" << stats.max_abs
              << " rmse=" << stats.rmse()
              << " max_sum_lsb=" << worst_sum_error
              << (ok ? " PASS\n" : " FAIL\n");
    return ok;
}

static bool test_swiglu() {
    const unsigned length = 384;
    std::mt19937 rng(404);
    std::uniform_real_distribution<double> dist(-4.0, 4.0);
    std::vector<q6_10_t> gate(length), up(length), output(length);
    for (unsigned i = 0; i < length; ++i) {
        gate[i] = quantize_signed(dist(rng), 10);
        up[i] = quantize_signed(dist(rng), 10);
    }
    swiglu_accel(gate.data(), up.data(), output.data(), length);
    ErrorStats stats;
    for (unsigned i = 0; i < length; ++i) {
        const double g = q6_value(gate[i]);
        const double u = q6_value(up[i]);
        double expected = g * (1.0 / (1.0 + std::exp(-g))) * u;
        expected = std::max(-32.0, std::min(32767.0 / 1024.0, expected));
        stats.add(q6_value(output[i]), expected);
    }
    const bool ok = stats.max_abs <= 0.012 && stats.rmse() <= 0.004;
    std::cout << "SwiGLU        max_abs=" << stats.max_abs
              << " rmse=" << stats.rmse() << (ok ? " PASS\n" : " FAIL\n");
    return ok;
}

static bool test_elementwise_mul() {
    const unsigned length = 257;
    std::mt19937 rng(505);
    std::uniform_real_distribution<double> dist(-5.0, 5.0);
    std::vector<q6_10_t> a(length), b(length), output(length);
    for (unsigned i = 0; i < length; ++i) {
        a[i] = quantize_signed(dist(rng), 10);
        b[i] = quantize_signed(dist(rng), 10);
    }
    elementwise_mul_accel(a.data(), b.data(), output.data(), length);
    bool ok = true;
    for (unsigned i = 0; i < length; ++i) {
        const int64_t expected = round_shift_reference((int64_t)(int16_t)a[i] * (int16_t)b[i], 10);
        if ((int16_t)output[i] != saturate_reference(expected)) ok = false;
    }
    std::cout << "ElementwiseMul exact_integer=" << (ok ? "PASS\n" : "FAIL\n");
    return ok;
}

static bool test_residual_requant() {
    const unsigned length = 257;
    std::mt19937 rng(606);
    std::uniform_int_distribution<int32_t> acc_dist(-5000000, 5000000);
    std::uniform_real_distribution<double> residual_dist(-5.0, 5.0);
    std::vector<acc32_t> accum(length);
    std::vector<requant_param_t> requant_params(length);
    std::vector<int32_t> multiplier_q31(length);
    std::vector<unsigned> right_shift(length);
    std::vector<q6_10_t> residual(length), output(length);
    for (unsigned i = 0; i < length; ++i) {
        accum[i] = acc_dist(rng);
        residual[i] = quantize_signed(residual_dist(rng), 10);
        multiplier_q31[i] = 1073741824 + (int32_t)((i % 5) * 134217728);
        right_shift[i] = 8 + (i % 4);
        requant_param_t packed = 0;
        packed.range(31, 0) = (ap_uint<32>)multiplier_q31[i];
        packed.range(37, 32) = right_shift[i];
        requant_params[i] = packed;
    }
    const int16_t residual_scale_q14 = quantize_signed(0.875, 14);
    residual_requant_accel(accum.data(), residual.data(), requant_params.data(),
                           output.data(), length,
                           residual_scale_q14);
    bool ok = true;
    for (unsigned i = 0; i < length; ++i) {
        const int64_t acc_term = round_shift_reference(
            (int64_t)(int32_t)accum[i] * (int32_t)multiplier_q31[i],
            31 + (unsigned)right_shift[i]);
        const int64_t res_term = round_shift_reference((int64_t)(int16_t)residual[i] * residual_scale_q14, 14);
        const int16_t expected = saturate_reference(acc_term + res_term);
        if ((int16_t)output[i] != expected) ok = false;
    }
    std::cout << "ResidualReq   exact_integer=" << (ok ? "PASS\n" : "FAIL\n");
    return ok;
}

static bool test_causal_attention() {
    const unsigned n_head = 4;
    const unsigned head_dim = 32;
    const unsigned vector_length = n_head * head_dim;
    const unsigned steps = 8;
    const uint32_t attention_scale_q20 =
        (uint32_t)std::llround((1.0 / std::sqrt((double)head_dim)) * (1U << 20));
    const int16_t sentinel = -12345;
    std::mt19937 rng(707);
    std::uniform_real_distribution<double> dist(-2.0, 2.0);
    std::vector<q6_10_t> key_cache(TRANSFORMER_MAX_TOKENS * vector_length,
                                   (q6_10_t)sentinel);
    std::vector<q6_10_t> value_cache(TRANSFORMER_MAX_TOKENS * vector_length,
                                     (q6_10_t)sentinel);
    std::vector<q6_10_t> query(vector_length), key(vector_length), value(vector_length),
                             output(vector_length);
    ErrorStats stats;
    bool cache_ok = true;

    for (unsigned position = 0; position < steps; ++position) {
        for (unsigned i = 0; i < vector_length; ++i) {
            query[i] = quantize_signed(dist(rng), 10);
            key[i] = quantize_signed(dist(rng), 10);
            value[i] = quantize_signed(dist(rng), 10);
        }
        causal_attention_accel(query.data(), key.data(), value.data(), key_cache.data(),
                               value_cache.data(), output.data(), position, n_head,
                               head_dim, attention_scale_q20);

        for (unsigned i = 0; i < vector_length; ++i) {
            const unsigned current = position * vector_length + i;
            cache_ok &= (int16_t)key_cache[current] == (int16_t)key[i];
            cache_ok &= (int16_t)value_cache[current] == (int16_t)value[i];
            if (position + 1 < TRANSFORMER_MAX_TOKENS) {
                const unsigned future = (position + 1) * vector_length + i;
                cache_ok &= (int16_t)key_cache[future] == sentinel;
                cache_ok &= (int16_t)value_cache[future] == sentinel;
            }
        }

        for (unsigned head = 0; head < n_head; ++head) {
            std::vector<double> scores(position + 1);
            double maximum = -1.0e30;
            for (unsigned token = 0; token <= position; ++token) {
                int64_t dot_q20 = 0;
                for (unsigned dim = 0; dim < head_dim; ++dim) {
                    const unsigned q_index = head * head_dim + dim;
                    const unsigned cache_index = token * vector_length + q_index;
                    dot_q20 += (int64_t)(int16_t)query[q_index] *
                               (int16_t)key_cache[cache_index];
                }
                const int16_t score_q8 = saturate_reference(round_shift_reference(
                    dot_q20 * attention_scale_q20, 32));
                scores[token] = (double)score_q8 / 256.0;
                maximum = std::max(maximum, scores[token]);
            }
            double denominator = 0.0;
            for (double score : scores) denominator += std::exp(score - maximum);
            for (unsigned dim = 0; dim < head_dim; ++dim) {
                double expected = 0.0;
                for (unsigned token = 0; token <= position; ++token) {
                    const unsigned cache_index =
                        token * vector_length + head * head_dim + dim;
                    const double probability = std::exp(scores[token] - maximum) /
                                               denominator;
                    expected += probability * q6_value(value_cache[cache_index]);
                }
                stats.add(q6_value(output[head * head_dim + dim]), expected);
            }
        }
    }

    const bool ok = cache_ok && stats.max_abs <= 0.012 && stats.rmse() <= 0.004;
    std::cout << "CausalAttn    max_abs=" << stats.max_abs
              << " rmse=" << stats.rmse()
              << " cache=" << (cache_ok ? "PASS" : "FAIL")
              << (ok ? " PASS\n" : " FAIL\n");
    return ok;
}

static bool test_invalid_lengths() {
    q6_10_t input[1] = {7};
    q2_14_t weight[1] = {16384};
    q6_10_t output[1] = {1234};
    rmsnorm_accel(input, weight, output, 0, 10);
    bool ok = ((int16_t)output[0] == 1234);
    elementwise_mul_accel(input, input, output, TRANSFORMER_MAX_VECTOR + 1);
    ok &= ((int16_t)output[0] == 1234);
    std::cout << "BoundsGuard   " << (ok ? "PASS\n" : "FAIL\n");
    return ok;
}

int main() {
    std::cout << std::fixed << std::setprecision(8);
    bool ok = true;
    ok &= test_rmsnorm();
    ok &= test_rope();
    ok &= test_softmax();
    ok &= test_swiglu();
    ok &= test_elementwise_mul();
    ok &= test_residual_requant();
    ok &= test_causal_attention();
    ok &= test_invalid_lengths();
    std::cout << (ok ? "ALL TRANSFORMER OPS TESTS PASSED\n" : "TRANSFORMER OPS TESTS FAILED\n");
    return ok ? 0 : 1;
}
