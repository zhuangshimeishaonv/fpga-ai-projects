#include "batch_linear.h"

#include <cstdint>
#include <iostream>
#include <vector>

static void run_case(unsigned tokens, unsigned rows, unsigned cols) {
    const unsigned k_tiles = (cols + 15) / 16;
    const unsigned row_tiles = (rows + 3) / 4;
    const unsigned input_words = k_tiles;
    const unsigned output_words = (rows + 15) / 16;

    std::vector<int8_t> dense_w(rows * cols);
    std::vector<int8_t> dense_x(tokens * cols);
    std::vector<batch_wide_word_t> packed_w(row_tiles * k_tiles);
    std::vector<batch_input_word_t> packed_x(tokens * input_words);
    std::vector<batch_wide_word_t> packed_y(tokens * output_words);

    for (unsigned row = 0; row < rows; ++row) {
        for (unsigned col = 0; col < cols; ++col) {
            dense_w[row * cols + col] = (int8_t)(((row * 11 + col * 7) % 23) - 11);
        }
    }
    for (unsigned token = 0; token < tokens; ++token) {
        for (unsigned col = 0; col < cols; ++col) {
            dense_x[token * cols + col] =
                (int8_t)(((token * 13 + col * 5) % 19) - 9);
        }
    }

    for (unsigned row_tile = 0; row_tile < row_tiles; ++row_tile) {
        for (unsigned k_tile = 0; k_tile < k_tiles; ++k_tile) {
            batch_wide_word_t word = 0;
            for (unsigned m = 0; m < 4; ++m) {
                for (unsigned k = 0; k < 16; ++k) {
                    const unsigned row = row_tile * 4 + m;
                    const unsigned col = k_tile * 16 + k;
                    const int8_t value = row < rows && col < cols
                        ? dense_w[row * cols + col]
                        : 0;
                    word.range((m * 16 + k) * 8 + 7, (m * 16 + k) * 8) =
                        (ap_uint<8>)value;
                }
            }
            packed_w[row_tile * k_tiles + k_tile] = word;
        }
    }

    for (unsigned token = 0; token < tokens; ++token) {
        for (unsigned word_index = 0; word_index < input_words; ++word_index) {
            batch_input_word_t word = 0;
            for (unsigned lane = 0; lane < 16; ++lane) {
                const unsigned col = word_index * 16 + lane;
                const int8_t value = col < cols ? dense_x[token * cols + col] : 0;
                word.range(lane * 8 + 7, lane * 8) = (ap_uint<8>)value;
            }
            packed_x[token * input_words + word_index] = word;
        }
    }

    batch_linear_4x16x8(
        packed_w.data(), packed_x.data(), packed_y.data(), rows, cols, tokens);

    for (unsigned token = 0; token < tokens; ++token) {
        for (unsigned row = 0; row < rows; ++row) {
            int32_t expected = 0;
            for (unsigned col = 0; col < cols; ++col) {
                expected += (int32_t)dense_w[row * cols + col] *
                            (int32_t)dense_x[token * cols + col];
            }
            const batch_wide_word_t word =
                packed_y[token * output_words + row / 16];
            const int32_t actual = (batch_i32_t)word.range(
                (row % 16) * 32 + 31, (row % 16) * 32);
            if (actual != expected) {
                std::cerr << "mismatch t=" << token << " row=" << row
                          << " expected=" << expected << " actual=" << actual
                          << std::endl;
                std::exit(1);
            }
        }
    }
}

int main() {
    run_case(1, 1, 1);
    run_case(8, 7, 19);
    run_case(3, 17, 127);
    run_case(8, 9, 1536);
    std::cout << "BATCH_LINEAR_CSIM_PASS" << std::endl;
    return 0;
}
