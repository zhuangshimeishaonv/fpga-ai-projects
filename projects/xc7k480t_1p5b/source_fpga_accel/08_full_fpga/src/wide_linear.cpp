#include "wide_linear.h"

static wide_i8_t get_i8(wide_word_t word, unsigned lane) {
#pragma HLS INLINE
    return (wide_i8_t)word.range(lane * 8 + 7, lane * 8);
}

static wide_i8_t get_input_i8(wide_input_word_t word, unsigned lane) {
#pragma HLS INLINE
    return (wide_i8_t)word.range(lane * 8 + 7, lane * 8);
}

static wide_i32_t reduce16(wide_i32_t values[WIDE_K_LANES]) {
#pragma HLS INLINE
    wide_i32_t level8[8];
    wide_i32_t level4[4];
    wide_i32_t level2[2];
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

void wide_linear_4x16(
    const wide_word_t *weights,
    const wide_input_word_t *input,
    wide_word_t *output,
    unsigned rows,
    unsigned cols) {
#pragma HLS INTERFACE m_axi port=weights offset=slave bundle=gmem_w \
    max_read_burst_length=64 num_read_outstanding=16 depth=1048576
#pragma HLS INTERFACE m_axi port=input offset=slave bundle=gmem_in \
    max_read_burst_length=64 num_read_outstanding=4 depth=256
#pragma HLS INTERFACE m_axi port=output offset=slave bundle=gmem_out \
    max_write_burst_length=64 num_write_outstanding=4 depth=16384
#pragma HLS INTERFACE s_axilite port=weights bundle=control
#pragma HLS INTERFACE s_axilite port=input bundle=control
#pragma HLS INTERFACE s_axilite port=output bundle=control
#pragma HLS INTERFACE s_axilite port=rows bundle=control
#pragma HLS INTERFACE s_axilite port=cols bundle=control
#pragma HLS INTERFACE s_axilite port=return bundle=control

    if (rows == 0 || cols == 0 || cols > WIDE_MAX_COLS) {
        return;
    }

    wide_i8_t input_buffer[WIDE_MAX_COLS];
#pragma HLS ARRAY_PARTITION variable=input_buffer cyclic factor=WIDE_K_LANES

    const unsigned input_words = (cols + WIDE_K_LANES - 1) / WIDE_K_LANES;
load_input_words:
    for (unsigned word_index = 0; word_index < input_words; ++word_index) {
        wide_input_word_t packed = input[word_index];
#pragma HLS PIPELINE II=1
        for (unsigned lane = 0; lane < WIDE_K_LANES; ++lane) {
#pragma HLS UNROLL
            unsigned col = word_index * WIDE_K_LANES + lane;
            if (col < cols) {
                input_buffer[col] = get_input_i8(packed, lane);
            }
        }
    }

    const unsigned k_tiles = (cols + WIDE_K_LANES - 1) / WIDE_K_LANES;
    const unsigned row_tiles = (rows + WIDE_M_LANES - 1) / WIDE_M_LANES;
    const unsigned output_words = (rows + WIDE_OUTPUTS_PER_WORD - 1) /
                                  WIDE_OUTPUTS_PER_WORD;

output_word_loop:
    for (unsigned output_word = 0; output_word < output_words; ++output_word) {
        wide_i32_t output_values[WIDE_OUTPUTS_PER_WORD];
#pragma HLS ARRAY_PARTITION variable=output_values complete
        for (unsigned lane = 0; lane < WIDE_OUTPUTS_PER_WORD; ++lane) {
#pragma HLS UNROLL
            output_values[lane] = 0;
        }

    tile_in_output_word:
        for (unsigned tile_in_word = 0; tile_in_word < 4; ++tile_in_word) {
            unsigned row_tile = output_word * 4 + tile_in_word;
            if (row_tile < row_tiles) {
                wide_i32_t lane_acc[WIDE_M_LANES][WIDE_K_LANES];
#pragma HLS ARRAY_PARTITION variable=lane_acc complete dim=0
                for (unsigned m = 0; m < WIDE_M_LANES; ++m) {
#pragma HLS UNROLL
                    for (unsigned k = 0; k < WIDE_K_LANES; ++k) {
#pragma HLS UNROLL
                        lane_acc[m][k] = 0;
                    }
                }

            dot_tiles:
                for (unsigned k_tile = 0; k_tile < k_tiles; ++k_tile) {
#pragma HLS PIPELINE II=1
                    wide_word_t packed = weights[row_tile * k_tiles + k_tile];
                    wide_i8_t x_lane[WIDE_K_LANES];
#pragma HLS ARRAY_PARTITION variable=x_lane complete
                    for (unsigned k = 0; k < WIDE_K_LANES; ++k) {
#pragma HLS UNROLL
                        unsigned col = k_tile * WIDE_K_LANES + k;
                        x_lane[k] = col < cols ? input_buffer[col] : (wide_i8_t)0;
                    }
                    for (unsigned m = 0; m < WIDE_M_LANES; ++m) {
#pragma HLS UNROLL
                        for (unsigned k = 0; k < WIDE_K_LANES; ++k) {
#pragma HLS UNROLL
                            wide_i8_t weight = get_i8(packed, m * WIDE_K_LANES + k);
                            ap_int<16> product = weight * x_lane[k];
#pragma HLS BIND_OP variable=product op=mul impl=dsp
                            lane_acc[m][k] += product;
                        }
                    }
                }

                for (unsigned m = 0; m < WIDE_M_LANES; ++m) {
#pragma HLS UNROLL
                    unsigned row = row_tile * WIDE_M_LANES + m;
                    if (row < rows) {
                        output_values[tile_in_word * WIDE_M_LANES + m] =
                            reduce16(lane_acc[m]);
                    }
                }
            }
        }

        wide_word_t packed_output = 0;
        for (unsigned lane = 0; lane < WIDE_OUTPUTS_PER_WORD; ++lane) {
#pragma HLS UNROLL
            packed_output.range(lane * 32 + 31, lane * 32) = output_values[lane];
        }
        output[output_word] = packed_output;
    }
}
