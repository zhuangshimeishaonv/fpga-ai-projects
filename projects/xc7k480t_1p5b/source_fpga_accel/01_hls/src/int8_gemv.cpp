#include "int8_gemv.h"

static gemv_i8_t get_lane(gemv_word_t word, unsigned lane) {
#pragma HLS INLINE
    const unsigned lo = lane * 8;
    return (gemv_i8_t)word.range(lo + 7, lo);
}

void int8_gemv_accel(
    const gemv_word_t *weights,
    const gemv_word_t *input,
    gemv_i32_t *output,
    unsigned rows,
    unsigned cols) {
#pragma HLS INTERFACE m_axi port=weights offset=slave bundle=gmem_w \
    max_read_burst_length=64 num_read_outstanding=16 depth=65536
#pragma HLS INTERFACE m_axi port=input offset=slave bundle=gmem_io \
    max_read_burst_length=64 num_read_outstanding=4 depth=32
#pragma HLS INTERFACE m_axi port=output offset=slave bundle=gmem_io \
    max_write_burst_length=64 num_write_outstanding=4 depth=2048
#pragma HLS INTERFACE s_axilite port=weights bundle=control
#pragma HLS INTERFACE s_axilite port=input bundle=control
#pragma HLS INTERFACE s_axilite port=output bundle=control
#pragma HLS INTERFACE s_axilite port=rows bundle=control
#pragma HLS INTERFACE s_axilite port=cols bundle=control
#pragma HLS INTERFACE s_axilite port=return bundle=control

    if (rows == 0 || cols == 0 || cols > GEMV_MAX_COLS) {
        return;
    }

    gemv_i8_t input_buffer[GEMV_MAX_COLS];
#pragma HLS ARRAY_PARTITION variable=input_buffer cyclic factor=GEMV_LANES dim=1

    const unsigned words_per_row = (cols + GEMV_LANES - 1) / GEMV_LANES;

load_input:
    for (unsigned word_index = 0; word_index < words_per_row; ++word_index) {
#pragma HLS PIPELINE II=1
        const gemv_word_t packed = input[word_index];
    unpack_input:
        for (unsigned lane = 0; lane < GEMV_LANES; ++lane) {
#pragma HLS UNROLL
            const unsigned col = word_index * GEMV_LANES + lane;
            if (col < cols) {
                input_buffer[col] = get_lane(packed, lane);
            }
        }
    }

    unsigned weight_word_base = 0;
row_loop:
    for (unsigned row = 0; row < rows; ++row) {
        gemv_i32_t lane_acc[GEMV_LANES];
#pragma HLS ARRAY_PARTITION variable=lane_acc complete dim=1

    clear_acc:
        for (unsigned lane = 0; lane < GEMV_LANES; ++lane) {
#pragma HLS UNROLL
            lane_acc[lane] = 0;
        }

    dot_words:
        for (unsigned word_index = 0; word_index < words_per_row; ++word_index) {
#pragma HLS PIPELINE II=1
            const gemv_word_t packed = weights[weight_word_base + word_index];
        mac_lanes:
            for (unsigned lane = 0; lane < GEMV_LANES; ++lane) {
#pragma HLS UNROLL
                const unsigned col = word_index * GEMV_LANES + lane;
                if (col < cols) {
                    const gemv_i8_t weight = get_lane(packed, lane);
                    const ap_int<16> product = weight * input_buffer[col];
#pragma HLS BIND_OP variable=product op=mul impl=dsp
                    lane_acc[lane] += product;
                }
            }
        }

        gemv_i32_t sum = 0;
    reduce_lanes:
        for (unsigned lane = 0; lane < GEMV_LANES; ++lane) {
#pragma HLS UNROLL
            sum += lane_acc[lane];
        }
        output[row] = sum;
        weight_word_base += words_per_row;
    }
}
