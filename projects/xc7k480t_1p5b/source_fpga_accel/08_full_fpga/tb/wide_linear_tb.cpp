#include "wide_linear.h"

#include <cstdint>
#include <iostream>
#include <vector>

static int8_t make_input(unsigned index) {
    return (int8_t)((index * 17 + 5) % 31 - 15);
}

static int8_t make_weight(unsigned row, unsigned col) {
    return (int8_t)((row * 11 + col * 7 + 3) % 29 - 14);
}

static bool run_case(unsigned rows, unsigned cols) {
    unsigned k_tiles = (cols + 15) / 16;
    unsigned row_tiles = (rows + 3) / 4;
    unsigned input_words = (cols + 15) / 16;
    unsigned output_words = (rows + 15) / 16;

    std::vector<wide_word_t> weights(row_tiles * k_tiles);
    std::vector<wide_input_word_t> input(input_words);
    std::vector<wide_word_t> output(output_words);
    std::vector<int32_t> expected(rows, 0);

    for (unsigned col = 0; col < cols; ++col) {
        unsigned word = col / 16;
        unsigned lane = col % 16;
        input[word].range(lane * 8 + 7, lane * 8) = (ap_int<8>)make_input(col);
    }

    for (unsigned row = 0; row < rows; ++row) {
        for (unsigned col = 0; col < cols; ++col) {
            int8_t weight = make_weight(row, col);
            unsigned row_tile = row / 4;
            unsigned row_lane = row % 4;
            unsigned k_tile = col / 16;
            unsigned k_lane = col % 16;
            unsigned lane = row_lane * 16 + k_lane;
            weights[row_tile * k_tiles + k_tile].range(lane * 8 + 7, lane * 8) =
                (ap_int<8>)weight;
            expected[row] += (int32_t)weight * (int32_t)make_input(col);
        }
    }

    wide_linear_4x16(weights.data(), input.data(), output.data(), rows, cols);

    for (unsigned row = 0; row < rows; ++row) {
        unsigned word = row / 16;
        unsigned lane = row % 16;
        ap_int<32> actual_bits = output[word].range(lane * 32 + 31, lane * 32);
        int32_t actual = actual_bits.to_int();
        if (actual != expected[row]) {
            std::cerr << "mismatch rows=" << rows << " cols=" << cols
                      << " row=" << row << " expected=" << expected[row]
                      << " actual=" << actual << "\n";
            return false;
        }
    }
    return true;
}

int main() {
    bool ok = true;
    ok &= run_case(1, 1);
    ok &= run_case(7, 19);
    ok &= run_case(16, 64);
    ok &= run_case(17, 127);
    ok &= run_case(9, 1536);
    if (!ok) {
        return 1;
    }
    std::cout << "WIDE_LINEAR_CSIM_PASS\n";
    return 0;
}
