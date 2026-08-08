#include "int8_gemv.h"

#include <cstdint>
#include <iostream>
#include <random>
#include <vector>

static gemv_word_t pack_word(const std::vector<int8_t> &values,
                             unsigned base,
                             unsigned limit) {
    gemv_word_t word = 0;
    for (unsigned lane = 0; lane < GEMV_LANES; ++lane) {
        const unsigned index = base + lane;
        const uint8_t value = index < limit ? (uint8_t)values[index] : 0;
        word.range(lane * 8 + 7, lane * 8) = value;
    }
    return word;
}

static bool run_case(unsigned rows, unsigned cols, uint32_t seed) {
    std::mt19937 rng(seed);
    std::uniform_int_distribution<int> dist(-127, 127);
    const unsigned words_per_row = (cols + GEMV_LANES - 1) / GEMV_LANES;

    std::vector<int8_t> input_values(cols);
    std::vector<int8_t> weight_values(rows * cols);
    for (auto &value : input_values) value = (int8_t)dist(rng);
    for (auto &value : weight_values) value = (int8_t)dist(rng);

    std::vector<gemv_word_t> input_words(words_per_row);
    std::vector<gemv_word_t> weight_words(rows * words_per_row);
    std::vector<gemv_i32_t> output(rows);

    for (unsigned word = 0; word < words_per_row; ++word) {
        input_words[word] = pack_word(input_values, word * GEMV_LANES, cols);
    }
    for (unsigned row = 0; row < rows; ++row) {
        std::vector<int8_t> row_values(cols);
        for (unsigned col = 0; col < cols; ++col) {
            row_values[col] = weight_values[row * cols + col];
        }
        for (unsigned word = 0; word < words_per_row; ++word) {
            weight_words[row * words_per_row + word] =
                pack_word(row_values, word * GEMV_LANES, cols);
        }
    }

    int8_gemv_accel(weight_words.data(), input_words.data(), output.data(), rows, cols);

    bool ok = true;
    for (unsigned row = 0; row < rows; ++row) {
        int32_t expected = 0;
        for (unsigned col = 0; col < cols; ++col) {
            expected += (int32_t)weight_values[row * cols + col] *
                        (int32_t)input_values[col];
        }
        if ((int32_t)output[row] != expected) {
            std::cerr << "Mismatch row=" << row << " expected=" << expected
                      << " actual=" << (int32_t)output[row] << '\n';
            ok = false;
        }
    }
    std::cout << "case rows=" << rows << " cols=" << cols
              << (ok ? " PASS" : " FAIL") << '\n';
    return ok;
}

int main() {
    bool ok = true;
    ok &= run_case(7, 13, 1);
    ok &= run_case(128, 128, 2);
    ok &= run_case(384, 128, 3);
    ok &= run_case(128, 384, 4);
    ok &= run_case(2048, 128, 5);
    return ok ? 0 : 1;
}

