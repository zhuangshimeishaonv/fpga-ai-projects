#ifndef CHANNEL_MODEL_PORT_H
#define CHANNEL_MODEL_PORT_H

#include <stdint.h>

/*
 * ABI derived from the authoritative Vitis uavground.c implementation.
 * It deliberately describes model inputs and generated outputs only.
 * MATLAB golden H/D arrays are not an input to this interface.
 */

#define CHANNEL_MODEL_MAX_SNAPSHOTS 141u
#define CHANNEL_MODEL_ROW_STRIDE    220u
#define CHANNEL_MODEL_MAX_PATHS     220u
#define CHANNEL_MODEL_GRID_ROWS     200u
#define CHANNEL_MODEL_GRID_COLS     200u
#define CHANNEL_MODEL_ALTITUDES     20u
#define CHANNEL_MODEL_INITIAL_CLUSTERS 20u
#define CHANNEL_MODEL_ADDED_CLUSTERS   200u
#define CHANNEL_MODEL_RAYS_PER_CLUSTER 10u

enum channel_model_source {
    CHANNEL_MODEL_SOURCE_NONE = 0,
    CHANNEL_MODEL_SOURCE_REFERENCE_PLAYBACK = 1,
    CHANNEL_MODEL_SOURCE_ARM = 2,
    CHANNEL_MODEL_SOURCE_PL = 3
};

struct channel_complex_f32 {
    float real;
    float imag;
};

struct channel_model_config {
    int32_t receiver_track_type;
    int32_t track_length;
    int32_t sample_rate;
    int32_t receiver_speed;
    int32_t transmitter_speed;
    int32_t transmitter_track_type;
    int32_t output_paths;
    int32_t initial_clusters;
    int32_t carrier_frequency_hz;
};

struct channel_model_output {
    struct channel_complex_f32 *h;
    float *delay_seconds;
    const uint8_t *cluster_scene;
    uint32_t cluster_scene_bytes;
    uint32_t cluster_scene_snapshots;
    uint32_t cluster_scene_records;
    uint32_t snapshots;
    uint32_t paths;
    uint32_t row_stride;
    enum channel_model_source source;
};

/*
 * The implementation must consume model parameters plus random streams and
 * generate H/D on the board. A test-only playback implementation must use a
 * different entry point and must never return CHANNEL_MODEL_SOURCE_ARM/PL.
 */
int channel_model_generate(const struct channel_model_config *config,
                           struct channel_model_output *output);

int channel_model_generate_vitis(
    const struct channel_model_config *config,
    struct channel_model_output *output);

/* Select the direct PL CORDIC (nonzero) or the libm reference path (zero). */
void de1soc_model_set_hw_cordic(int enabled);
void de1soc_model_set_pl_pipeline(int enabled);

struct de1soc_model_pipeline_stats {
    uint32_t core_id;
    uint32_t filter_attempts;
    uint32_t filter_completions;
    uint32_t altitude_attempts;
    uint32_t altitude_completions;
    uint32_t failures;
    uint32_t last_status;
    uint32_t last_cycles;
    uint32_t last_outputs;
};

void de1soc_model_get_pl_pipeline_stats(
    struct de1soc_model_pipeline_stats *stats);
void de1soc_model_reset_pl_pipeline_stats(void);
int de1soc_model_pl_zero(void *address, uint32_t bytes);
int de1soc_model_pl_exp_filter_sparse(
    const float *input, int rows, int cols, float correlation_distance,
    float grid_distance, float *output, const uint8_t *needed_cells);
int de1soc_model_pl_corr_altitudes_sparse(
    const float *low, const float *high, int rows, int cols, int layers,
    float *output, const uint8_t *needed_cells);

/*
 * Reset the no-UART stage profiler used by the authoritative Vitis port.
 * Entries are written to the fixed DDR profile window and can be retrieved
 * through JTAG without perturbing the original algorithm source.
 */
void de1soc_model_profile_reset(void);

#endif
