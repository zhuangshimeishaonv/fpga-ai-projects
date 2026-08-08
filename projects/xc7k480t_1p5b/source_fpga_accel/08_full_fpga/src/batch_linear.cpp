#include "batch_linear.h"

static batch_i8_t batch_get_weight(batch_wide_word_t word, unsigned lane) {
#pragma HLS INLINE
    return (batch_i8_t)word.range(lane * 8 + 7, lane * 8);
}

static batch_i8_t batch_get_input(batch_input_word_t word, unsigned lane) {
#pragma HLS INLINE
    return (batch_i8_t)word.range(lane * 8 + 7, lane * 8);
}

static batch_i32_t batch_reduce16(batch_i32_t values[BATCH_K_LANES]) {
#pragma HLS INLINE
    batch_i32_t level8[8];
    batch_i32_t level4[4];
    batch_i32_t level2[2];
#pragma HLS ARRAY_PARTITION variable=level8 complete
#pragma HLS ARRAY_PARTITION variable=level4 complete
#pragma HLS ARRAY_PARTITION variable=level2 complete

    for (unsigned i = 0; i < 8; ++i) {
#pragma HLS UNROLL
        level8[i] = values[2 * i] + values[2 * i + 1];
    }
    for (unsigned i = 0; i < 4; ++i) {
#pragma HLS UNROLL
        level4[i] = level8[2 * i] + level8[2 * i + 1];
    }
    for (unsigned i = 0; i < 2; ++i) {
#pragma HLS UNROLL
        level2[i] = level4[2 * i] + level4[2 * i + 1];
    }
    return level2[0] + level2[1];
}

void batch_linear_4x16x8(
    const batch_wide_word_t *weights,
    const batch_input_word_t *input,
    batch_wide_word_t *output,
    unsigned rows,
    unsigned cols,
    unsigned tokens) {
#pragma HLS INTERFACE m_axi port=weights offset=slave bundle=gmem_w \
    max_read_burst_length=64 num_read_outstanding=16 depth=1048576
#pragma HLS INTERFACE m_axi port=input offset=slave bundle=gmem_in \
    max_read_burst_length=64 num_read_outstanding=8 depth=4608
#pragma HLS INTERFACE m_axi port=output offset=slave bundle=gmem_out \
    max_write_burst_length=64 num_write_outstanding=8 depth=131072
#pragma HLS INTERFACE s_axilite port=weights bundle=control
#pragma HLS INTERFACE s_axilite port=input bundle=control
#pragma HLS INTERFACE s_axilite port=output bundle=control
#pragma HLS INTERFACE s_axilite port=rows bundle=control
#pragma HLS INTERFACE s_axilite port=cols bundle=control
#pragma HLS INTERFACE s_axilite port=tokens bundle=control
#pragma HLS INTERFACE s_axilite port=return bundle=control

    if (rows == 0 || cols == 0 || cols > BATCH_MAX_COLS ||
        tokens == 0 || tokens > BATCH_T_LANES) {
        return;
    }

    batch_i8_t input_buffer[BATCH_T_LANES][BATCH_MAX_COLS];
#pragma HLS ARRAY_PARTITION variable=input_buffer complete dim=1
#pragma HLS ARRAY_PARTITION variable=input_buffer cyclic factor=BATCH_K_LANES dim=2

    const unsigned input_words = (cols + BATCH_K_LANES - 1) / BATCH_K_LANES;
load_tokens:
    for (unsigned token = 0; token < BATCH_T_LANES; ++token) {
    load_input_words:
        for (unsigned word_index = 0; word_index < input_words; ++word_index) {
#pragma HLS PIPELINE II=1
            batch_input_word_t packed = 0;
            if (token < tokens) {
                packed = input[token * input_words + word_index];
            }
            for (unsigned lane = 0; lane < BATCH_K_LANES; ++lane) {
#pragma HLS UNROLL
                const unsigned col = word_index * BATCH_K_LANES + lane;
                if (col < cols) {
                    input_buffer[token][col] = batch_get_input(packed, lane);
                }
            }
        }
    }

    const unsigned k_tiles = input_words;
    const unsigned row_tiles = (rows + BATCH_M_LANES - 1) / BATCH_M_LANES;
    const unsigned output_words =
        (rows + BATCH_OUTPUTS_PER_WORD - 1) / BATCH_OUTPUTS_PER_WORD;

output_word_loop:
    for (unsigned output_word = 0; output_word < output_words; ++output_word) {
        batch_i32_t output_values[BATCH_T_LANES][BATCH_OUTPUTS_PER_WORD];
#pragma HLS ARRAY_PARTITION variable=output_values complete dim=0
        for (unsigned token = 0; token < BATCH_T_LANES; ++token) {
#pragma HLS UNROLL
            for (unsigned lane = 0; lane < BATCH_OUTPUTS_PER_WORD; ++lane) {
#pragma HLS UNROLL
                output_values[token][lane] = 0;
            }
        }

    tile_in_output_word:
        for (unsigned tile_in_word = 0; tile_in_word < 4; ++tile_in_word) {
            const unsigned row_tile = output_word * 4 + tile_in_word;
            if (row_tile < row_tiles) {
                batch_i32_t lane_acc[BATCH_T_LANES][BATCH_M_LANES][BATCH_K_LANES];
#pragma HLS ARRAY_PARTITION variable=lane_acc complete dim=0
                for (unsigned token = 0; token < BATCH_T_LANES; ++token) {
#pragma HLS UNROLL
                    for (unsigned m = 0; m < BATCH_M_LANES; ++m) {
#pragma HLS UNROLL
                        for (unsigned k = 0; k < BATCH_K_LANES; ++k) {
#pragma HLS UNROLL
                            lane_acc[token][m][k] = 0;
                        }
                    }
                }

            dot_tiles:
                for (unsigned k_tile = 0; k_tile < k_tiles; ++k_tile) {
#pragma HLS PIPELINE II=1
                    const batch_wide_word_t packed =
                        weights[row_tile * k_tiles + k_tile];
                    batch_i8_t x_lane[BATCH_T_LANES][BATCH_K_LANES];
#pragma HLS ARRAY_PARTITION variable=x_lane complete dim=0
                    for (unsigned token = 0; token < BATCH_T_LANES; ++token) {
#pragma HLS UNROLL
                        for (unsigned k = 0; k < BATCH_K_LANES; ++k) {
#pragma HLS UNROLL
                            const unsigned col = k_tile * BATCH_K_LANES + k;
                            x_lane[token][k] = col < cols
                                ? input_buffer[token][col]
                                : (batch_i8_t)0;
                        }
                    }
                    for (unsigned token = 0; token < BATCH_T_LANES; ++token) {
#pragma HLS UNROLL
                        for (unsigned m = 0; m < BATCH_M_LANES; ++m) {
#pragma HLS UNROLL
                            for (unsigned k = 0; k < BATCH_K_LANES; ++k) {
#pragma HLS UNROLL
                                const batch_i8_t weight = batch_get_weight(
                                    packed, m * BATCH_K_LANES + k);
                                const ap_int<16> product = weight * x_lane[token][k];
#pragma HLS BIND_OP variable=product op=mul impl=dsp
                                lane_acc[token][m][k] += product;
                            }
                        }
                    }
                }

                for (unsigned token = 0; token < BATCH_T_LANES; ++token) {
#pragma HLS UNROLL
                    for (unsigned m = 0; m < BATCH_M_LANES; ++m) {
#pragma HLS UNROLL
                        const unsigned row = row_tile * BATCH_M_LANES + m;
                        if (row < rows) {
                            output_values[token][tile_in_word * BATCH_M_LANES + m] =
                                batch_reduce16(lane_acc[token][m]);
                        }
                    }
                }
            }
        }

    write_token_words:
        for (unsigned token = 0; token < tokens; ++token) {
#pragma HLS PIPELINE II=1
            batch_wide_word_t packed_output = 0;
            for (unsigned lane = 0; lane < BATCH_OUTPUTS_PER_WORD; ++lane) {
#pragma HLS UNROLL
                packed_output.range(lane * 32 + 31, lane * 32) =
                    output_values[token][lane];
            }
            output[token * output_words + output_word] = packed_output;
        }
    }
}
