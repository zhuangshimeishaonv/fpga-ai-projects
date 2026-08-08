#include <math.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>

#include "channel_model_port.h"
#include "compat/platform.h"
#include "compat/sleep.h"
#include "compat/xaxidma.h"
#include "compat/xuartps_hw.h"
#include "vitis_source_frozen/eth_bulk.h"

struct cordic_result_q30 {
    int32_t cos_q30;
    int32_t sin_q30;
};

static XAxiDma_Config dma_configs[2] = {
    {0u, 0u},
    {1u, 0u}
};
static uintptr_t cordic_receive_address;
static uint32_t cordic_receive_length;

#ifdef DE1SOC_MODEL_HW_CORDIC
#define MODEL_ENGINE_BASE          0xff203000u
#define MODEL_ENGINE_DIRECT_PHASE  15u
#define MODEL_ENGINE_DIRECT_STATUS 16u
#define MODEL_ENGINE_DIRECT_COS    17u
#define MODEL_ENGINE_DIRECT_SIN    18u
#define MODEL_ENGINE_DIRECT_COUNT  19u
#define MODEL_ENGINE_BATCH_PHASE   20u
#define MODEL_ENGINE_BATCH_STATUS  21u
#define MODEL_ENGINE_BATCH_COS     22u
#define MODEL_ENGINE_BATCH_SIN_POP 23u
#define MODEL_ENGINE_BATCH_CONTROL 24u
#define MODEL_ENGINE_CORDIC_LIMIT  1000u
#define MODEL_ENGINE_BATCH_LIMIT   100000u
#define MODEL_PROFILE_BASE         0x03700000u
#define MODEL_PROFILE_MAGIC        0x50524631u /* "PRF1" */
#define MODEL_PROFILE_MAX_ENTRIES  64u
#define HPS_OSC1_TIMER0_BASE       0xffd00000u
#define HPS_OSC1_TIMER_HZ          25000000u

static volatile uint32_t *const model_engine =
    (volatile uint32_t *)MODEL_ENGINE_BASE;
static volatile uint32_t *const model_profile =
    (volatile uint32_t *)MODEL_PROFILE_BASE;
static volatile uint32_t *const model_profile_timer =
    (volatile uint32_t *)HPS_OSC1_TIMER0_BASE;
static int model_hw_cordic_enabled = 1;
static int model_hw_cordic_ready = 1;
static uint32_t model_profile_last_tick;
static uint64_t model_profile_ticks;
#endif

void de1soc_model_service_hook(void) __attribute__((weak));
void de1soc_model_progress_hook(void) __attribute__((weak));

void de1soc_model_progress_hook(void)
{
    /* Native regression and the standalone port do not own a framebuffer.
     * The no-OS runtime supplies the strong implementation. */
}

#ifdef DE1SOC_MODEL_PL_PIPELINE
#include "../channel_runtime/generated/model_filter_coeff_q30.h"
#include "../channel_runtime/generated/model_altitude_weight_q30.h"
#define MODEL_PIPELINE_MAX_CELLS 40000u
static int model_pl_pipeline_enabled = 1;
static struct de1soc_model_pipeline_stats model_pipeline_stats;
static int model_pipeline_initialized;

void de1soc_model_set_pl_pipeline(int enabled)
{
    model_pl_pipeline_enabled = enabled != 0;
}

void de1soc_model_get_pl_pipeline_stats(
    struct de1soc_model_pipeline_stats *stats)
{
    if (stats != NULL)
        *stats = model_pipeline_stats;
}

void de1soc_model_reset_pl_pipeline_stats(void)
{
    struct de1soc_model_pipeline_stats zero = {0};
    model_pipeline_stats = zero;
    model_pipeline_initialized = 0;
}

#ifdef DE1SOC_MODEL_PL_PIPELINE_EMULATE

int de1soc_model_pl_zero(void *address, uint32_t bytes)
{
    uint32_t index;
    uint8_t *destination = (uint8_t *)address;
    if (destination == NULL)
        return -1;
    for (index = 0u; index < bytes; ++index)
        destination[index] = 0u;
    return 0;
}

static int32_t model_pipeline_quantize(float value, float scale)
{
    float scaled = value * scale;
    if (scaled >= 2147483520.0f)
        return 2147483647;
    if (scaled <= -2147483648.0f)
        return (int32_t)0x80000000u;
    return scaled >= 0.0f ? (int32_t)(scaled + 0.5f) :
                           (int32_t)(scaled - 0.5f);
}

static float model_pipeline_scale(const float *values, uint32_t count)
{
    uint32_t index;
    float peak = 0.0f;
    for (index = 0; index < count; ++index) {
        float magnitude = values[index] < 0.0f ? -values[index] : values[index];
        if (magnitude > peak)
            peak = magnitude;
    }
    return peak > 0.0f ? 33554432.0f / peak : 1.0f;
}

static int32_t model_pipeline_round_sat(__int128 value)
{
    __int128 magnitude;
    __int128 shifted;
    if (value >= 0) {
        shifted = (value + (((__int128)1) << 29)) >> 30;
    } else {
        magnitude = -value;
        shifted = -((magnitude + (((__int128)1) << 29)) >> 30);
    }
    if (shifted > INT32_MAX)
        return INT32_MAX;
    if (shifted < INT32_MIN)
        return INT32_MIN;
    return (int32_t)shifted;
}

static uint32_t model_pipeline_edge_class(uint32_t position,
                                          uint32_t extent)
{
    uint32_t distance_from_end = extent - 1u - position;
    if (position < 4u)
        return position;
    if (distance_from_end < 4u)
        return 8u - distance_from_end;
    return 4u;
}

int de1soc_model_pl_exp_filter(const float *input, int rows, int cols,
                               float correlation_distance,
                               float grid_distance, float *output)
{
    uint32_t row;
    uint32_t col;
    float weights[81];
    float denominators[81];
    if (!model_pl_pipeline_enabled || input == NULL || output == NULL ||
        rows != 200 || cols != 200 ||
        correlation_distance != 40.0f || grid_distance != 10.0f)
        return -1;
    for (row = 0; row < 9u; ++row) {
        for (col = 0; col < 9u; ++col) {
            int di = (int)row - 4;
            int dj = (int)col - 4;
            float distance = sqrt(di * di + dj * dj);
            weights[row * 9u + col] =
                exp(-distance / correlation_distance * grid_distance);
        }
    }
    for (row = 0; row < 9u; ++row) {
        int row_low = row < 4u ? -(int)row : -4;
        int row_high = row > 4u ? 8 - (int)row : 4;
        for (col = 0; col < 9u; ++col) {
            int col_low = col < 4u ? -(int)col : -4;
            int col_high = col > 4u ? 8 - (int)col : 4;
            int tr;
            int tc;
            float total = 0.0f;
            for (tr = 0; tr < 9; ++tr) {
                for (tc = 0; tc < 9; ++tc) {
                    int di = tr - 4;
                    int dj = tc - 4;
                    if (di >= row_low && di <= row_high &&
                        dj >= col_low && dj <= col_high)
                        total += weights[tr * 9 + tc];
                }
            }
            denominators[row * 9u + col] = total;
        }
    }
    for (row = 0; row < (uint32_t)rows; ++row) {
        uint32_t vertical = model_pipeline_edge_class(row, (uint32_t)rows);
        for (col = 0; col < (uint32_t)cols; ++col) {
            uint32_t horizontal =
                model_pipeline_edge_class(col, (uint32_t)cols);
            uint32_t coefficient_base = (vertical * 9u + horizontal) * 81u;
            uint32_t tap;
            float accumulator = 0.0f;
            for (tap = 0; tap < 81u; ++tap) {
                int32_t source_row = (int32_t)row + (int32_t)(tap / 9u) - 4;
                int32_t source_col = (int32_t)col + (int32_t)(tap % 9u) - 4;
                float coefficient = weights[tap];
                if (source_row < 0 || source_row >= rows || source_col < 0 ||
                    source_col >= cols)
                    continue;
                accumulator = accumulator +
                    coefficient * input[(uint32_t)source_row *
                                        (uint32_t)cols +
                                        (uint32_t)source_col];
            }
            output[row * (uint32_t)cols + col] =
                accumulator / denominators[coefficient_base / 81u];
        }
    }
    return 0;
}

int de1soc_model_pl_corr_altitudes(const float *low, const float *high,
                                    int rows, int cols, int layers,
                                    float *output)
{
    uint32_t cells;
    uint32_t cell;
    uint32_t layer;
    if (!model_pl_pipeline_enabled || low == NULL || high == NULL ||
        output == NULL || rows != 200 ||
        cols != 200 || layers != 20)
        return -1;
    cells = (uint32_t)rows * (uint32_t)cols;
    for (cell = 0; cell < cells; ++cell) {
        for (layer = 0; layer < (uint32_t)layers; ++layer) {
            float weight_h = (float)layer / (float)(layers - 1);
            float weight_l = (float)(layers - 1 - (int)layer) /
                             (float)(layers - 1);
            output[cell * (uint32_t)layers + layer] =
                high[cell] * weight_h + low[cell] * weight_l;
        }
    }
    return 0;
}

int de1soc_model_pl_exp_filter_sparse(
    const float *input, int rows, int cols, float correlation_distance,
    float grid_distance, float *output, const uint8_t *needed_cells)
{
    (void)input; (void)rows; (void)cols; (void)correlation_distance;
    (void)grid_distance; (void)output; (void)needed_cells;
    return -1;
}

int de1soc_model_pl_corr_altitudes_sparse(
    const float *low, const float *high, int rows, int cols, int layers,
    float *output, const uint8_t *needed_cells)
{
    (void)low; (void)high; (void)rows; (void)cols; (void)layers;
    (void)output; (void)needed_cells;
    return -1;
}

#else

#define MODEL_PIPELINE_BASE 0xff204000u
#define MODEL_PIPELINE_ID   0x4d504633u
#define MODEL_PIPELINE_LIMIT 1000000000u

static volatile uint32_t *const model_pipeline =
    (volatile uint32_t *)MODEL_PIPELINE_BASE;
static uint32_t model_pipeline_sparse_indices[CHANNEL_MODEL_MAX_SNAPSHOTS];

static void cache_clean_range(const void *address, uint32_t bytes)
{
    uintptr_t line = (uintptr_t)address & ~(uintptr_t)31u;
    uintptr_t end = ((uintptr_t)address + bytes + 31u) & ~(uintptr_t)31u;
    for (; line < end; line += 32u)
        __asm__ volatile("mcr p15, 0, %0, c7, c10, 1" :: "r"(line) : "memory");
    __asm__ volatile("dsb sy" ::: "memory");
}

static void cache_invalidate_range(void *address, uint32_t bytes)
{
    uintptr_t line = (uintptr_t)address & ~(uintptr_t)31u;
    uintptr_t end = ((uintptr_t)address + bytes + 31u) & ~(uintptr_t)31u;
    for (; line < end; line += 32u)
        __asm__ volatile("mcr p15, 0, %0, c7, c6, 1" :: "r"(line) : "memory");
    __asm__ volatile("dsb sy" ::: "memory");
}

static void cache_clean_invalidate_range(void *address, uint32_t bytes)
{
    uintptr_t line = (uintptr_t)address & ~(uintptr_t)31u;
    uintptr_t end = ((uintptr_t)address + bytes + 31u) & ~(uintptr_t)31u;
    for (; line < end; line += 32u)
        __asm__ volatile("mcr p15, 0, %0, c7, c14, 1" :: "r"(line) : "memory");
    __asm__ volatile("dsb sy" ::: "memory");
}

static void cache_clean_invalidate_all(void)
{
    uint32_t way;
    uint32_t set;
    for (way = 0u; way < 4u; ++way) {
        for (set = 0u; set < 256u; ++set) {
            uint32_t operand = (way << 30) | (set << 5);
            __asm__ volatile("mcr p15, 0, %0, c7, c14, 2" ::
                             "r"(operand) : "memory");
        }
    }
    __asm__ volatile("dsb sy" ::: "memory");
}

int de1soc_model_pl_zero(void *address, uint32_t bytes)
{
    uint32_t limit = MODEL_PIPELINE_LIMIT;
    uint32_t words;
    if (address == NULL || bytes == 0u ||
        ((uintptr_t)address & 3u) != 0u || (bytes & 3u) != 0u ||
        model_pipeline[0] != MODEL_PIPELINE_ID)
        return -1;
    words = bytes >> 2;
    /* Commit non-model runtime state, discard every cached model line, then
     * let the F2SDRAM master clear DDR without write-allocate traffic. */
    cache_clean_invalidate_all();
    model_pipeline[3] = 5u;
    model_pipeline[4] = words;
    model_pipeline[6] = (uint32_t)(uintptr_t)address;
    model_pipeline[2] = 1u;
    __asm__ volatile("dmb sy" ::: "memory");
    while (limit-- != 0u) {
        uint32_t status = model_pipeline[2];
        if ((status & 8u) != 0u)
            return -1;
        if ((status & 4u) != 0u) {
            cache_clean_invalidate_all();
            return model_pipeline[10] == words ? 0 : -1;
        }
    }
    return -1;
}

static void cache_sync_sparse_output(float *output, uint32_t count,
                                     uint32_t values_per_cell, int before)
{
    uint32_t item;
    for (item = 0u; item < count; ++item) {
        uint32_t packed = model_pipeline_sparse_indices[item];
        uint32_t cell = (packed >> 16) * 200u + (packed & 0xffffu);
        void *address = output + cell * values_per_cell;
        uint32_t bytes = values_per_cell * sizeof(float);
        if (before)
            cache_clean_invalidate_range(address, bytes);
        else
            cache_invalidate_range(address, bytes);
    }
}

static int32_t model_pipeline_quantize(float value, float scale)
{
    float scaled = value * scale;
    if (scaled >= 2147483520.0f)
        return 2147483647;
    if (scaled <= -2147483648.0f)
        return (int32_t)0x80000000u;
    return scaled >= 0.0f ? (int32_t)(scaled + 0.5f) :
                           (int32_t)(scaled - 0.5f);
}

static int model_pipeline_prepare(void)
{
    uint32_t row;
    uint32_t col;
    float weights[81];
    union { float f; uint32_t u; } bits;
    if (model_pipeline_initialized)
        return 0;
    model_pipeline_stats.core_id = model_pipeline[0];
    if (model_pipeline_stats.core_id != MODEL_PIPELINE_ID) {
        ++model_pipeline_stats.failures;
        return -1;
    }
    for (row = 0; row < 9u; ++row) {
        for (col = 0; col < 9u; ++col) {
            int di = (int)row - 4;
            int dj = (int)col - 4;
            float distance = sqrt(di * di + dj * dj);
            weights[row * 9u + col] = exp(-distance / 40.0f * 10.0f);
            bits.f = weights[row * 9u + col];
            model_pipeline[11] = row * 9u + col;
            model_pipeline[12] = bits.u;
        }
    }
    for (row = 0; row < 9u; ++row) {
        int row_low = row < 4u ? -(int)row : -4;
        int row_high = row > 4u ? 8 - (int)row : 4;
        for (col = 0; col < 9u; ++col) {
            int col_low = col < 4u ? -(int)col : -4;
            int col_high = col > 4u ? 8 - (int)col : 4;
            int tr;
            int tc;
            float denominator = 0.0f;
            for (tr = 0; tr < 9; ++tr) {
                for (tc = 0; tc < 9; ++tc) {
                    int di = tr - 4;
                    int dj = tc - 4;
                    if (di >= row_low && di <= row_high &&
                        dj >= col_low && dj <= col_high)
                        denominator += weights[tr * 9 + tc];
                }
            }
            bits.f = denominator;
            model_pipeline[13] = row * 9u + col;
            model_pipeline[14] = bits.u;
        }
    }
    for (row = 0; row < 20u; ++row) {
        model_pipeline[15] = row;
        bits.f = (float)row / 19.0f;
        model_pipeline[16] = bits.u;
        bits.f = (float)(19u - row) / 19.0f;
        model_pipeline[17] = bits.u;
    }
    model_pipeline_initialized = 1;
    return 0;
}

static int model_pipeline_wait(void)
{
    uint32_t limit = MODEL_PIPELINE_LIMIT;
    while (limit-- != 0u) {
        uint32_t status = model_pipeline[2];
        model_pipeline_stats.last_status = status;
        if ((status & 8u) != 0u) {
            ++model_pipeline_stats.failures;
            return -1;
        }
        if ((status & 4u) != 0u) {
            model_pipeline_stats.last_cycles = model_pipeline[9];
            model_pipeline_stats.last_outputs = model_pipeline[10];
            return 0;
        }
        if ((limit & 0x3ffffu) == 0u) {
            eth_bulk_poll();
            de1soc_model_progress_hook();
        }
    }
    ++model_pipeline_stats.failures;
    return -1;
}

static float model_pipeline_scale(const float *values, uint32_t count)
{
    uint32_t index;
    float peak = 0.0f;
    for (index = 0; index < count; ++index) {
        float magnitude = values[index] < 0.0f ? -values[index] : values[index];
        if (magnitude > peak)
            peak = magnitude;
    }
    return peak > 0.0f ? 33554432.0f / peak : 1.0f;
}

int de1soc_model_pl_exp_filter(const float *input, int rows, int cols,
                               float correlation_distance,
                               float grid_distance, float *output)
{
    ++model_pipeline_stats.filter_attempts;
    if (!model_pl_pipeline_enabled || input == NULL || output == NULL ||
        rows != 200 || cols != 200 ||
        correlation_distance != 40.0f || grid_distance != 10.0f ||
        model_pipeline_prepare() != 0) {
        ++model_pipeline_stats.failures;
        return -1;
    }
    model_pipeline[3] = 1u;
    /* The bare-metal runtime has MMU and caches disabled.  The source is
     * already FPGA-visible HPS DDR, so copying 40,000 unchanged IEEE-754
     * words into a second DDR array only burns ARM cycles and memory
     * bandwidth. */
    model_pipeline[4] = (uint32_t)(uintptr_t)input;
    cache_clean_range(input, (uint32_t)rows * (uint32_t)cols * sizeof(float));
    cache_clean_invalidate_range(
        output, (uint32_t)rows * (uint32_t)cols * sizeof(float));
    model_pipeline[6] = (uint32_t)(uintptr_t)output;
    model_pipeline[7] = ((uint32_t)rows << 16) | (uint32_t)cols;
    model_pipeline[2] = 1u;
    if (model_pipeline_wait() != 0)
        return -1;
    cache_invalidate_range(
        output, (uint32_t)rows * (uint32_t)cols * sizeof(float));
    ++model_pipeline_stats.filter_completions;
    return 0;
}

int de1soc_model_pl_corr_altitudes(const float *low, const float *high,
                                    int rows, int cols, int layers,
                                    float *output)
{
    ++model_pipeline_stats.altitude_attempts;
    if (!model_pl_pipeline_enabled || low == NULL || high == NULL ||
        output == NULL || rows != 200 ||
        cols != 200 || layers != 20 || model_pipeline_prepare() != 0) {
        ++model_pipeline_stats.failures;
        return -1;
    }
    model_pipeline[3] = 2u;
    cache_clean_range(low, (uint32_t)rows * (uint32_t)cols * sizeof(float));
    cache_clean_range(high, (uint32_t)rows * (uint32_t)cols * sizeof(float));
    cache_clean_invalidate_range(
        output, (uint32_t)rows * (uint32_t)cols * (uint32_t)layers *
                sizeof(float));
    model_pipeline[4] = (uint32_t)(uintptr_t)low;
    model_pipeline[5] = (uint32_t)(uintptr_t)high;
    model_pipeline[6] = (uint32_t)(uintptr_t)output;
    model_pipeline[7] = ((uint32_t)rows << 16) | (uint32_t)cols;
    model_pipeline[8] = (uint32_t)layers;
    model_pipeline[2] = 1u;
    if (model_pipeline_wait() != 0)
        return -1;
    cache_invalidate_range(
        output, (uint32_t)rows * (uint32_t)cols * (uint32_t)layers *
                sizeof(float));
    ++model_pipeline_stats.altitude_completions;
    return 0;
}

static uint32_t model_pipeline_make_sparse_indices(
    const uint8_t *needed_cells, uint32_t rows, uint32_t cols)
{
    uint32_t row;
    uint32_t col;
    uint32_t count = 0u;
    if (needed_cells == NULL)
        return 0u;
    for (row = 0u; row < rows; ++row) {
        for (col = 0u; col < cols; ++col) {
            if (needed_cells[row * cols + col] == 0u)
                continue;
            if (count == CHANNEL_MODEL_MAX_SNAPSHOTS)
                return 0u;
            model_pipeline_sparse_indices[count++] = (row << 16) | col;
        }
    }
    return count;
}

int de1soc_model_pl_exp_filter_sparse(
    const float *input, int rows, int cols, float correlation_distance,
    float grid_distance, float *output, const uint8_t *needed_cells)
{
    uint32_t count;
    ++model_pipeline_stats.filter_attempts;
    if (!model_pl_pipeline_enabled || input == NULL || output == NULL ||
        rows != 200 || cols != 200 || correlation_distance != 40.0f ||
        grid_distance != 10.0f || model_pipeline_prepare() != 0) {
        ++model_pipeline_stats.failures;
        return -1;
    }
    count = model_pipeline_make_sparse_indices(
        needed_cells, (uint32_t)rows, (uint32_t)cols);
    if (count == 0u)
        return -1;
    model_pipeline[3] = 3u;
    model_pipeline[4] = (uint32_t)(uintptr_t)input;
    cache_clean_range(input, (uint32_t)rows * (uint32_t)cols * sizeof(float));
    cache_clean_range(model_pipeline_sparse_indices,
                      count * sizeof(model_pipeline_sparse_indices[0]));
    cache_sync_sparse_output(output, count, 1u, 1);
    model_pipeline[6] = (uint32_t)(uintptr_t)output;
    model_pipeline[7] = ((uint32_t)rows << 16) | (uint32_t)cols;
    model_pipeline[18] =
        (uint32_t)(uintptr_t)model_pipeline_sparse_indices;
    model_pipeline[19] = count;
    model_pipeline[2] = 1u;
    if (model_pipeline_wait() != 0)
        return -1;
    cache_sync_sparse_output(output, count, 1u, 0);
    ++model_pipeline_stats.filter_completions;
    return 0;
}

int de1soc_model_pl_corr_altitudes_sparse(
    const float *low, const float *high, int rows, int cols, int layers,
    float *output, const uint8_t *needed_cells)
{
    uint32_t count;
    ++model_pipeline_stats.altitude_attempts;
    if (!model_pl_pipeline_enabled || low == NULL || high == NULL ||
        output == NULL || rows != 200 || cols != 200 || layers != 20 ||
        model_pipeline_prepare() != 0) {
        ++model_pipeline_stats.failures;
        return -1;
    }
    count = model_pipeline_make_sparse_indices(
        needed_cells, (uint32_t)rows, (uint32_t)cols);
    if (count == 0u)
        return -1;
    model_pipeline[3] = 4u;
    cache_clean_range(low, (uint32_t)rows * (uint32_t)cols * sizeof(float));
    cache_clean_range(high, (uint32_t)rows * (uint32_t)cols * sizeof(float));
    cache_clean_range(model_pipeline_sparse_indices,
                      count * sizeof(model_pipeline_sparse_indices[0]));
    cache_sync_sparse_output(output, count, (uint32_t)layers, 1);
    model_pipeline[4] = (uint32_t)(uintptr_t)low;
    model_pipeline[5] = (uint32_t)(uintptr_t)high;
    model_pipeline[6] = (uint32_t)(uintptr_t)output;
    model_pipeline[7] = ((uint32_t)rows << 16) | (uint32_t)cols;
    model_pipeline[8] = (uint32_t)layers;
    model_pipeline[18] =
        (uint32_t)(uintptr_t)model_pipeline_sparse_indices;
    model_pipeline[19] = count;
    model_pipeline[2] = 1u;
    if (model_pipeline_wait() != 0)
        return -1;
    cache_sync_sparse_output(output, count, (uint32_t)layers, 0);
    ++model_pipeline_stats.altitude_completions;
    return 0;
}
#endif
#else
void de1soc_model_set_pl_pipeline(int enabled)
{
    (void)enabled;
}

void de1soc_model_get_pl_pipeline_stats(
    struct de1soc_model_pipeline_stats *stats)
{
    if (stats != NULL) {
        stats->core_id = 0u;
        stats->filter_attempts = 0u;
        stats->filter_completions = 0u;
        stats->altitude_attempts = 0u;
        stats->altitude_completions = 0u;
        stats->failures = 0u;
        stats->last_status = 0u;
        stats->last_cycles = 0u;
        stats->last_outputs = 0u;
    }
}

void de1soc_model_reset_pl_pipeline_stats(void)
{
}

int de1soc_model_pl_zero(void *address, uint32_t bytes)
{
    uint32_t index;
    uint8_t *destination = (uint8_t *)address;
    if (destination == NULL)
        return -1;
    for (index = 0u; index < bytes; ++index)
        destination[index] = 0u;
    return 0;
}

int de1soc_model_pl_exp_filter(const float *input, int rows, int cols,
                               float correlation_distance,
                               float grid_distance, float *output)
{
    (void)input; (void)rows; (void)cols; (void)correlation_distance;
    (void)grid_distance; (void)output;
    return -1;
}

int de1soc_model_pl_corr_altitudes(const float *low, const float *high,
                                    int rows, int cols, int layers,
                                    float *output)
{
    (void)low; (void)high; (void)rows; (void)cols; (void)layers; (void)output;
    return -1;
}

int de1soc_model_pl_exp_filter_sparse(
    const float *input, int rows, int cols, float correlation_distance,
    float grid_distance, float *output, const uint8_t *needed_cells)
{
    (void)input; (void)rows; (void)cols; (void)correlation_distance;
    (void)grid_distance; (void)output; (void)needed_cells;
    return -1;
}

int de1soc_model_pl_corr_altitudes_sparse(
    const float *low, const float *high, int rows, int cols, int layers,
    float *output, const uint8_t *needed_cells)
{
    (void)low; (void)high; (void)rows; (void)cols; (void)layers;
    (void)output; (void)needed_cells;
    return -1;
}
#endif

static uint32_t model_profile_hash(const char *text)
{
    uint32_t hash = 2166136261u;
    if (text == NULL)
        return 0u;
    while (*text != '\0') {
        hash ^= (uint8_t)*text++;
        hash *= 16777619u;
    }
    return hash;
}

#ifdef DE1SOC_MODEL_HW_CORDIC
static void model_profile_update_tick(void)
{
    uint32_t now = model_profile_timer[1];
    model_profile_ticks +=
        (uint32_t)(model_profile_last_tick - now);
    model_profile_last_tick = now;
}

static void model_profile_record(const char *message)
{
    uint32_t count;
    uint32_t offset;
    model_profile_update_tick();
    count = model_profile[1];
    if (count >= MODEL_PROFILE_MAX_ENTRIES)
        return;
    offset = 4u + count * 3u;
    model_profile[offset] = model_profile_hash(message);
    model_profile[offset + 1u] = (uint32_t)model_profile_ticks;
    model_profile[offset + 2u] = (uint32_t)(model_profile_ticks >> 32);
    __asm__ volatile("dmb sy" ::: "memory");
    model_profile[1] = count + 1u;
}
#endif

void de1soc_model_profile_reset(void)
{
#ifdef DE1SOC_MODEL_HW_CORDIC
    uint32_t index;
    /* Timer2 is the 25-MHz OSC1 DesignWare APB timer.  The runtime owns it;
     * run it as a masked, user-defined 32-bit downcounter and extend wraps in
     * software at the existing model service points. */
    model_profile_timer[2] = 0u;
    model_profile_timer[0] = 0xffffffffu;
    model_profile_timer[2] = 7u;
    model_profile_last_tick = model_profile_timer[1];
    model_profile_ticks = 0u;
    model_profile[0] = MODEL_PROFILE_MAGIC;
    model_profile[1] = 0u;
    model_profile[2] = HPS_OSC1_TIMER_HZ;
    model_profile[3] = 0u;
    for (index = 0u; index < MODEL_PROFILE_MAX_ENTRIES * 3u; ++index)
        model_profile[4u + index] = 0u;
    __asm__ volatile("dmb sy" ::: "memory");
#endif
}

int de1soc_model_printf(const char *format, ...)
{
#ifdef DE1SOC_MODEL_HW_CORDIC
    if (format != NULL &&
        format[0] == 'C' && format[1] == 'H' &&
        format[2] == 'D' && format[3] == 'B' &&
        format[4] == 'G' && format[5] == ':') {
        const char *message = format;
        if (format[6] == ' ' && format[7] == '%' && format[8] == 's') {
            va_list arguments;
            va_start(arguments, format);
            message = va_arg(arguments, const char *);
            va_end(arguments);
        }
        model_profile_record(message);
    }
#else
    (void)format;
#endif
    return 0;
}

int de1soc_model_fflush(void *stream)
{
    (void)stream;
    return 0;
}

void init_platform(void)
{
}

void cleanup_platform(void)
{
}

void Xil_DCacheFlushRange(uint32_t address, uint32_t length)
{
    (void)address;
    (void)length;
}

void Xil_DCacheInvalidateRange(uint32_t address, uint32_t length)
{
    (void)address;
    (void)length;
}

int usleep(uint32_t microseconds)
{
    volatile uint32_t count = microseconds * 16u;
    while (count-- != 0u)
        __asm__ volatile("" ::: "memory");
    return 0;
}

unsigned int sleep(unsigned int seconds)
{
    while (seconds-- != 0u)
        (void)usleep(1000000u);
    return 0u;
}

int XUartPs_IsReceiveData(uint32_t base_address)
{
    (void)base_address;
    return 0;
}

uint8_t XUartPs_RecvByte(uint32_t base_address)
{
    (void)base_address;
    return 0u;
}

XAxiDma_Config *XAxiDma_LookupConfig(uint16_t device_id)
{
    if (device_id >= 2u)
        return NULL;
    return &dma_configs[device_id];
}

int XAxiDma_CfgInitialize(XAxiDma *instance, XAxiDma_Config *config)
{
    if (instance == NULL || config == NULL)
        return XST_FAILURE;
    instance->device_id = config->DeviceId;
    instance->initialized = 1u;
    return XST_SUCCESS;
}

void XAxiDma_Reset(XAxiDma *instance)
{
    if (instance != NULL)
        instance->initialized = 1u;
    cordic_receive_address = 0u;
    cordic_receive_length = 0u;
}

int XAxiDma_ResetIsDone(XAxiDma *instance)
{
    return instance != NULL && instance->initialized;
}

int XAxiDma_Busy(XAxiDma *instance, int direction)
{
    (void)instance;
    (void)direction;
    return 0;
}

static int32_t q30_from_unit(double value)
{
    double scaled = value * 1073741824.0;
    if (scaled >= 2147483647.0)
        return INT32_MAX;
    if (scaled <= -2147483648.0)
        return INT32_MIN;
    return (int32_t)(scaled + (scaled >= 0.0 ? 0.5 : -0.5));
}

void de1soc_model_set_hw_cordic(int enabled)
{
#ifdef DE1SOC_MODEL_HW_CORDIC
    uint32_t timeout = MODEL_ENGINE_BATCH_LIMIT;
    model_hw_cordic_enabled = enabled != 0;
    model_hw_cordic_ready = !model_hw_cordic_enabled;
    cordic_receive_address = 0u;
    cordic_receive_length = 0u;
    if (!model_hw_cordic_enabled)
        return;
    if (model_engine[0] != 0x4d4f4431u)
        return;
    /* A model job is a reproducible transaction. Reset all batched CORDIC
     * FIFO pointers even when both visible counts are already zero; otherwise
     * a previous job can leave phase/result rings at different wrap positions
     * and change H/D after the first few snapshots. */
    while (timeout-- != 0u)
        if ((model_engine[MODEL_ENGINE_BATCH_STATUS] & (1u << 16)) == 0u)
            break;
    if (timeout == 0u)
        return;
    model_engine[MODEL_ENGINE_BATCH_CONTROL] = 1u;
    __asm__ volatile("dmb sy" ::: "memory");
    timeout = MODEL_ENGINE_BATCH_LIMIT;
    while (timeout-- != 0u)
        if ((model_engine[MODEL_ENGINE_BATCH_STATUS] & 0x11f1fu) == 0u) {
            model_hw_cordic_ready = 1;
            break;
        }
#else
    (void)enabled;
#endif
}

int XAxiDma_SimpleTransfer(XAxiDma *instance,
                           uintptr_t buffer_address,
                           uint32_t length,
                           int direction)
{
    uint32_t index;
    uint32_t count;
    const int32_t *phase;
    struct cordic_result_q30 *result;

    if (instance == NULL || !instance->initialized)
        return XST_FAILURE;

    /* DMA 1 is the original convolution path and is not used while H/D are
     * generated. Its DE1-SoC implementation is the existing accelerator. */
    if (instance->device_id != 0u)
        return XST_SUCCESS;

    if (direction == XAXIDMA_DEVICE_TO_DMA) {
        cordic_receive_address = buffer_address;
        cordic_receive_length = length;
        return XST_SUCCESS;
    }

    if (direction != XAXIDMA_DMA_TO_DEVICE ||
        cordic_receive_address == 0u)
        return XST_FAILURE;

    count = length / sizeof(int32_t);
    if (cordic_receive_length <
        count * sizeof(struct cordic_result_q30))
        return XST_FAILURE;

    phase = (const int32_t *)buffer_address;
    result = (struct cordic_result_q30 *)cordic_receive_address;
#ifdef DE1SOC_MODEL_HW_CORDIC
    if (model_hw_cordic_enabled && model_hw_cordic_ready && count <= 16u) {
        uint32_t timeout = MODEL_ENGINE_BATCH_LIMIT;
        uint32_t status;
        if (model_engine[0] != 0x4d4f4431u)
            return XST_FAILURE;
        status = model_engine[MODEL_ENGINE_BATCH_STATUS];
        if ((status & 0x1f1fu) != 0u)
            return XST_FAILURE;
        for (index = 0u; index < count; ++index)
            model_engine[MODEL_ENGINE_BATCH_PHASE] =
                (uint32_t)phase[index];
        __asm__ volatile("dmb sy" ::: "memory");
        while (timeout-- != 0u) {
            status = model_engine[MODEL_ENGINE_BATCH_STATUS];
            if (((status >> 8) & 0x1fu) >= count)
                break;
        }
        if (timeout == 0u)
            return XST_FAILURE;
        for (index = 0u; index < count; ++index) {
            result[index].cos_q30 =
                (int32_t)model_engine[MODEL_ENGINE_BATCH_COS];
            result[index].sin_q30 =
                (int32_t)model_engine[MODEL_ENGINE_BATCH_SIN_POP];
        }
        if (de1soc_model_service_hook != NULL)
            de1soc_model_service_hook();
        return XST_SUCCESS;
    }
#endif
    for (index = 0u; index < count; ++index) {
#ifdef DE1SOC_MODEL_HW_CORDIC
        if (model_hw_cordic_enabled && model_hw_cordic_ready) {
        uint32_t timeout = MODEL_ENGINE_CORDIC_LIMIT;
        uint32_t accepted;
        if (model_engine[0] != 0x4d4f4431u)
            return XST_FAILURE;
        accepted = model_engine[MODEL_ENGINE_DIRECT_COUNT];
        model_engine[MODEL_ENGINE_DIRECT_PHASE] =
            (uint32_t)phase[index];
        /*
         * The lightweight HPS bridge may post the phase write.  Waiting only
         * for VALID can therefore consume the previous result before the new
         * write reaches the slave.  The accepted-sample counter is the
         * transaction tag: a result belongs to this phase only after the
         * counter changes and VALID is asserted.
         */
        __asm__ volatile("dmb sy" ::: "memory");
        while (timeout-- != 0u) {
            uint32_t status =
                model_engine[MODEL_ENGINE_DIRECT_STATUS];
            uint32_t current =
                model_engine[MODEL_ENGINE_DIRECT_COUNT];
            if (current != accepted && (status & 2u) != 0u)
                break;
        }
        if (timeout == 0u)
            return XST_FAILURE;
        result[index].cos_q30 =
            (int32_t)model_engine[MODEL_ENGINE_DIRECT_COS];
        result[index].sin_q30 =
            (int32_t)model_engine[MODEL_ENGINE_DIRECT_SIN];
        if ((index & 0x3ffu) == 0u &&
            de1soc_model_service_hook != NULL)
            de1soc_model_service_hook();
        } else
#endif
        {
            double angle = (double)phase[index] / 536870912.0;
            result[index].cos_q30 = q30_from_unit(cos(angle));
            result[index].sin_q30 = q30_from_unit(sin(angle));
        }
    }
    return XST_SUCCESS;
}

int eth_platform_bringup(void)
{
    return 0;
}

int eth_bulk_init(void)
{
    return 0;
}

void eth_bulk_poll(void)
{
#ifdef DE1SOC_MODEL_HW_CORDIC
    model_profile_update_tick();
#endif
    if (de1soc_model_service_hook != NULL)
        de1soc_model_service_hook();
}

void eth_bulk_set_channel_data(const eth_complex_t *h,
                               const float *d,
                               int snapshots,
                               int paths,
                               int row_stride)
{
    (void)h;
    (void)d;
    (void)snapshots;
    (void)paths;
    (void)row_stride;
}

void eth_bulk_set_ps_conv(const eth_complex_t *y, int y_len)
{
    (void)y;
    (void)y_len;
}

void eth_bulk_set_pl_conv(const eth_complex_t *y, int y_len)
{
    (void)y;
    (void)y_len;
}

void eth_bulk_set_cluster_scene(const uint8_t *scene_bytes,
                                uint32_t scene_len,
                                int snapshots,
                                int records)
{
    (void)scene_bytes;
    (void)scene_len;
    (void)snapshots;
    (void)records;
}
