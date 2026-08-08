#include <stdint.h>
#include <math.h>
#include "scope_font.h"
#include "generated/chinese_font_16.h"
#include "generated/channel_golden_data.h"
#include "generated/channel_cluster_scene.h"
#include "../channel_model_port/channel_model_port.h"
#include "../channel_model_port/random_streams_generated.h"

/*
 * Cortex-A9 bare-metal control plane for the DE1-SoC UAV channel simulator.
 * MMU/caches remain disabled so GMAC DMA descriptors and framebuffer memory
 * are coherent without cache maintenance.
 */

#define LWH2F_BASE          0xff200000u
#define DISPLAY_BASE        (LWH2F_BASE + 0x0000u)
#define ADC_BASE            (LWH2F_BASE + 0x1000u)
#define ACCEL_BASE          (LWH2F_BASE + 0x2000u)
#define MODEL_BASE          (LWH2F_BASE + 0x3000u)
#define FB_BASE             0x20000000u
#define FB_ALT_BASE         0x20100000u
#define FB_WIDTH            640u
#define FB_HEIGHT           480u

#define MAC_BASE            0xff702000u
#define DMA_BASE            (MAC_BASE + 0x1000u)
#define PHY_ADDR            1u
#define RX_DESC_BASE        0x0f000000u
#define TX_DESC_BASE        0x0f001000u
#define RX_BUFFER_BASE      0x0f010000u
#define TX_BUFFER_BASE      0x0f020000u
#define DESC_COUNT          8u
#define BUFFER_SIZE         2048u

#define BOARD_IP            0xc0a80a02u /* 192.168.10.2 */
#define UDP_PORT            5005u
#define BULK_MAGIC          0x43485445u
#define BULK_VERSION        1u
#define BULK_HEADER_BYTES   32u
#define BULK_PAYLOAD_BYTES  1400u

#define H_BUFFER            0x03000000u
#define D_BUFFER            0x03100000u
#define REFERENCE_H_BUFFER  0x03e00000u
#define REFERENCE_D_BUFFER  0x03f00000u
#define PS_BUFFER           0x03200000u
#define PL_Q20_BUFFER       0x03300000u
#define PL_BUFFER           0x03400000u
#define CLUSTER_BUFFER      0x03600000u
#define MODEL_PROFILE_BUFFER 0x03700000u
#define MODEL_PROFILE_BYTES 784u
#define WAVE_BUFFER         0x03800000u
#define ADC_CAPTURE_BUFFER  0x03a00000u
#define ADC_SNAPSHOT_BUFFER 0x03b00000u
#define LIVE_PDP_BUFFER     0x03c00000u
#define PDP_POWER_BUFFER    0x03d00000u
#define PS_CONV_BUFFER      0x03900000u
#define REALTIME_FRAME_BUFFER ADC_SNAPSHOT_BUFFER
#define REALTIME_FRAME_MAGIC  0x31464448u /* "HDF1" */
#define REALTIME_FRAME_HEADER_BYTES 32u
#define REALTIME_FRAME_ENTRY_BYTES  12u
#define ADC_CAPTURE_WORDS   16384u
#define LIVE_PDP_BINS       1024u
#define LIVE_PDP_MAX_DELAY  1023u
/* Twelve runtime words need ordinary RAM.  Words 8..11 form a JTAG fallback
 * control mailbox so page rendering and live PL-data proof do not depend on
 * the Ethernet link.  The System Manager handoff window
 * has only three valid words at 0xffd08094..0xffd0809c; 0xffd080a0 is
 * reserved and causes a Cortex-A9 data abort. */
#define RUNTIME_MAILBOX     0x067ff000u
#define JTAG_COMMAND_MAGIC  0x4a544147u /* "JTAG" */
#define JTAG_COMMAND_ACK    0x4a41434bu /* "JACK" */
#define JTAG_RENDER_PAGE    1u
#define JTAG_RUN_ARM_MODEL  2u
#define JTAG_RUN_DUAL_MODEL 3u
#define JTAG_RUN_DUAL_REVERSE_MODEL 4u
#define JTAG_RUN_SCENARIO_SUITE 5u
#define JTAG_RUN_DUAL_PIPELINE_MODEL 6u
#define JTAG_RUN_DUAL_PIPELINE_REVERSE_MODEL 7u

#define UI_PAGE_COUNT        7u
#define UI_PARAMETER_PAGE    6u
#define CHANNEL_SCENARIOS    4u
#define CHANNEL_SCENARIO_ALL 4u

#define ARM_MODEL_IDLE      0u
#define ARM_MODEL_QUEUED    1u
#define ARM_MODEL_RUNNING   2u
#define ARM_MODEL_DONE      3u
#define ARM_MODEL_ERROR     0x80000000u

#define I2C1_BASE           0xffc05000u
#define RSTMGR_PERMODRST    0xffd05014u
#define SYSMGR_GENERALIO3   0xffd0849cu
#define SYSMGR_GENERALIO4   0xffd084a0u
#define SYSMGR_FLASHIO4     0xffd08410u
#define SYSMGR_GPLMUX40     0xffd086a0u
#define SYSMGR_I2C1_USEFPGA 0xffd0872cu
#define GPIO1_SWPORTA_DR    0xff709000u
#define GPIO1_SWPORTA_DDR   0xff709004u
#define HPS_LTC_GPIO_MASK   (1u << 11)
#define LTC2607_ADDRESS     0x73u
#define I2C_POLL_LIMIT      200000u

#define IC_CON              0x00u
#define IC_TAR              0x04u
#define IC_DATA_CMD         0x10u
#define IC_SS_SCL_HCNT      0x14u
#define IC_SS_SCL_LCNT      0x18u
#define IC_FS_SCL_HCNT      0x1cu
#define IC_FS_SCL_LCNT      0x20u
#define IC_INTR_MASK        0x30u
#define IC_RAW_INTR_STAT    0x34u
#define IC_RX_TL            0x38u
#define IC_TX_TL            0x3cu
#define IC_CLR_INTR         0x40u
#define IC_CLR_TX_ABRT      0x54u
#define IC_CLR_STOP_DET     0x60u
#define IC_ENABLE           0x6cu
#define IC_STATUS           0x70u
#define IC_TX_ABRT_SOURCE   0x80u
#define IC_ENABLE_STATUS    0x9cu

#define DMA_OWN             (1u << 31)
#define TX_LAST             (1u << 29)
#define TX_FIRST            (1u << 28)
#define TX_CHAIN            (1u << 20)
#define RX_ERROR            (1u << 15)
#define RX_FIRST            (1u << 9)
#define RX_LAST             (1u << 8)
#define RX_CHAIN            (1u << 14)

struct dma_desc {
    volatile uint32_t status;
    volatile uint32_t control;
    volatile uint32_t address;
    volatile uint32_t next;
};

static volatile uint32_t *const display =
    (volatile uint32_t *)DISPLAY_BASE;
static volatile uint32_t *const adc = (volatile uint32_t *)ADC_BASE;
static volatile uint32_t *const accel = (volatile uint32_t *)ACCEL_BASE;
static volatile uint32_t *const model = (volatile uint32_t *)MODEL_BASE;
static volatile uint32_t *const i2c1 = (volatile uint32_t *)I2C1_BASE;
static volatile uint16_t *framebuffer =
    (volatile uint16_t *)FB_BASE;
static volatile uint32_t *const runtime_mailbox =
    (volatile uint32_t *)RUNTIME_MAILBOX;
static volatile struct dma_desc *const rx_desc =
    (volatile struct dma_desc *)RX_DESC_BASE;
static volatile struct dma_desc *const tx_desc =
    (volatile struct dma_desc *)TX_DESC_BASE;

static const uint8_t board_mac[6] = {0x02, 0x00, 0x00, 0x00, 0x10, 0x02};
static uint32_t rx_index;
static uint32_t tx_index;
static uint32_t session_id = 1u;
static uint32_t realtime_frame_sequence;
static uint32_t snapshots = 41u;
/* The mechanically ported model keeps one terminal, empty sentinel row.
 * `snapshots` is the transport row count; realtime_frames is the number of
 * physical channel states that may be played by PL and displayed on VGA. */
static uint32_t realtime_frames = 40u;
static uint32_t paths = 80u;
static uint32_t ps_length;
static uint32_t pl_length;
static uint32_t cluster_length;
static uint32_t waveform_length;
static uint32_t waveform_cursor;
static uint32_t output_cursor;
static uint32_t digital_segment_length;
static uint32_t samples_in_snapshot;
static uint32_t snapshot_index;
static uint32_t samples_per_snapshot = 512u;
static uint32_t simulation_running;
static uint32_t simulation_mode = 1u; /* 0=digital, 1=analog loop */
static uint32_t current_page;
static uint32_t selected_scenario;
static uint32_t running_scenario = 0xffffffffu;
static uint32_t scenario_result_hash[CHANNEL_SCENARIOS];
static uint32_t scenario_result_state[CHANNEL_SCENARIOS];
static uint32_t scenario_suite_active;
static uint32_t scenario_suite_pending;
static uint32_t model_activity_counter;
static uint32_t model_activity_x = 390u;
static int32_t pc_h_nmse_mdb;
static int32_t pc_conv_nmse_mdb;
static uint32_t pc_delay_error_q16;
static uint32_t pc_reference_crc;
static uint32_t board_result_crc;
static uint32_t pc_compare_flags;
static uint32_t dac_errors;
static uint32_t dac_online;
static uint32_t packet_errors;
static uint32_t command_errors;
static uint32_t adc_capture_write;
static uint32_t adc_capture_count;
static uint32_t visible_fb_base = FB_BASE;
static uint32_t draw_fb_base = FB_ALT_BASE;
static uint32_t rendered_cir_snapshot = 0xffffffffu;
static uint32_t rendered_vga_snapshot = 0xffffffffu;
static uint32_t vga_realtime_refreshes;
static uint32_t live_pdp_max_delay = 200u;
static uint32_t trajectory_edit_field;
static uint32_t trajectory_config_dirty;
static uint32_t model_dataset_generation;
static uint32_t pl_reference_mismatches;
static uint32_t pl_reference_max_error_lsb;
static enum channel_model_source channel_data_source =
    CHANNEL_MODEL_SOURCE_NONE;
static volatile uint32_t arm_model_job_state = ARM_MODEL_IDLE;
static volatile uint32_t arm_model_dual_requested;
static uint32_t arm_model_error;
static uint32_t arm_model_result_hash;
static struct channel_model_config arm_model_config = {
    3, 20, 2, 1, 5, 4, 80, 20, 250000000
};
static struct channel_model_config active_model_config = {
    3, 20, 2, 1, 5, 4, 80, 20, 250000000
};

struct channel_scenario {
    const char *name;
    struct channel_model_config config;
};

/* Every scenario keeps the thesis' 20 s / 2 Hz / 41-snapshot experiment
 * shape, but exercises a different deterministic trajectory and mobility
 * condition. Random streams are reset for reproducible A/B comparison. */
static const struct channel_scenario channel_scenarios[CHANNEL_SCENARIOS] = {
    {"A2G BASELINE", {3, 20, 2, 1, 5, 4, 80, 20, 250000000}},
    {"PARALLEL SLOW", {0, 20, 2, 2, 4, 1, 80, 16, 250000000}},
    {"CROSSING FAST", {1, 20, 2, 3, 6, 2, 80, 12, 250000000}},
    {"HIGH MOBILITY", {2, 20, 2, 4, 8, 3, 80, 20, 250000000}}
};
extern uint32_t __model_bss_start__;
extern uint32_t __model_bss_end__;

struct scope_trace {
    uint32_t x;
    uint32_t min_sample;
    uint32_t max_sample;
    uint32_t last_span;
    uint32_t peak;
    int32_t center_q8;
    int32_t previous_y;
    uint32_t initialized;
    uint32_t have_previous;
};

static struct scope_trace adc_trace[2];
static uint32_t status_sample_divider;
static uint32_t model_service_active;

static void copy_bytes(uint8_t *dst, const uint8_t *src, uint32_t count);
static void network_poll(void);
static void render_current_page(void);
static int32_t model_float_to_q20(float value);
static void build_q20_convolution_reference(void);
void de1soc_model_progress_hook(void);

/*
 * Called by the ported Vitis model at its existing eth_bulk_poll() yield
 * points. This keeps ARP/ICMP/UDP service alive during the long ARM job.
 */
void de1soc_model_service_hook(void)
{
    model_service_active = 1u;
    network_poll();
    de1soc_model_progress_hook();
    model_service_active = 0u;
}

/* Lightweight yield used inside the dominant Exp_filter row loops.  Keep
 * this separate from network_poll(): framebuffer feedback costs only a few
 * stores, whereas a full Ethernet service pass materially extends the model
 * runtime when called dozens of times. */
void de1soc_model_progress_hook(void)
{
    /* Exp_filter reaches this hook much more frequently than the original
     * eth_bulk_poll() yield points.  Service one Ethernet descriptor here so
     * GET_MODEL_STATUS and GET_FRAMEBUFFER remain responsive during a model
     * run.  The guard prevents the service hook from polling twice or
     * recursively entering the network path. */
    if (arm_model_job_state == ARM_MODEL_RUNNING &&
        model_service_active == 0u)
        network_poll();

    if (arm_model_job_state == ARM_MODEL_RUNNING &&
        current_page == UI_PARAMETER_PAGE) {
        volatile uint16_t *live =
            (volatile uint16_t *)(uintptr_t)visible_fb_base;
        uint32_t y;
        uint32_t next_x;
        ++model_activity_counter;
        next_x = 390u + (model_activity_counter % 224u);
        for (y = 462u; y <= 469u; ++y) {
            uint32_t dx;
            for (dx = 0u; dx < 4u; ++dx) {
                live[y * FB_WIDTH + model_activity_x + dx] = 0x1082u;
                live[y * FB_WIDTH + next_x + dx] = 0xffe0u;
            }
        }
        model_activity_x = next_x;
    }
}

static uint32_t prepare_adc_snapshot(void)
{
    volatile uint32_t *capture =
        (volatile uint32_t *)(uintptr_t)ADC_CAPTURE_BUFFER;
    uint32_t *snapshot =
        (uint32_t *)(uintptr_t)ADC_SNAPSHOT_BUFFER;
    uint32_t valid = adc_capture_count < ADC_CAPTURE_WORDS ?
                     adc_capture_count : ADC_CAPTURE_WORDS;
    uint32_t oldest = adc_capture_count < ADC_CAPTURE_WORDS ?
                      0u : adc_capture_write;
    uint32_t index;
    for (index = 0u; index < valid; ++index)
        snapshot[index] =
            capture[(oldest + index) & (ADC_CAPTURE_WORDS - 1u)];
    return valid;
}

static void load_reference_snapshots(void)
{
    uint32_t snapshot;
    uint32_t path;
    for (snapshot = 0u;
         snapshot < CHANNEL_GOLDEN_SNAPSHOTS; ++snapshot) {
        uint32_t base = snapshot * CHANNEL_GOLDEN_PATHS;
        for (path = 0u; path < CHANNEL_GOLDEN_PATHS; ++path) {
            uint32_t index = base + path;
            accel[3] = (snapshot << 9) | path;
            accel[4] = channel_delay_samples[index];
            accel[5] = (uint32_t)channel_coeff_re_q20[index] & 0x1fffffu;
            accel[26] = (uint32_t)channel_coeff_im_q20[index] & 0x1fffffu;
        }
    }
}

static void prime_snapshot_sequencer(void)
{
    accel[13] = samples_per_snapshot;
    accel[14] = realtime_frames != 0u ? realtime_frames : 1u;
    accel[1] = (simulation_running ? 1u : 0u) |
               (simulation_mode ? 2u : 0u) | 4u;
}

static void start_digital_segment(void)
{
    uint32_t remaining = waveform_length - waveform_cursor;
    digital_segment_length = remaining;
    accel[16] = WAVE_BUFFER + (waveform_cursor / 6u) * 16u;
    accel[17] = PL_Q20_BUFFER + (waveform_cursor / 3u) * 16u;
    accel[18] = digital_segment_length;
    accel[28] = (digital_segment_length + 5u) / 6u;
    accel[29] = (digital_segment_length + 2u) / 3u;
    accel[19] = 0xc35a0001u;
}

static void packed_q20_input_set(uint32_t sample_index, int32_t value)
{
    volatile uint32_t *words = (volatile uint32_t *)(uintptr_t)WAVE_BUFFER;
    uint32_t beat = sample_index / 6u;
    uint32_t bit = (sample_index % 6u) * 21u;
    uint32_t word = beat * 4u + bit / 32u;
    uint32_t offset = bit & 31u;
    uint32_t raw = (uint32_t)value & 0x1fffffu;
    uint32_t low_mask = 0x1fffffu << offset;
    words[word] = (words[word] & ~low_mask) | (raw << offset);
    if (offset > 11u) {
        uint32_t high_bits = offset - 11u;
        uint32_t high_mask = (1u << high_bits) - 1u;
        words[word + 1u] = (words[word + 1u] & ~high_mask) |
                           (raw >> (32u - offset));
    }
}

static int32_t packed_q20_input_get(uint32_t sample_index)
{
    const volatile uint32_t *words =
        (const volatile uint32_t *)(uintptr_t)WAVE_BUFFER;
    uint32_t beat = sample_index / 6u;
    uint32_t bit = (sample_index % 6u) * 21u;
    uint32_t word = beat * 4u + bit / 32u;
    uint32_t offset = bit & 31u;
    uint64_t merged = (uint64_t)words[word];
    if (offset > 11u)
        merged |= (uint64_t)words[word + 1u] << 32;
    return (int32_t)((uint32_t)((merged >> offset) & 0x1fffffu)
                     << 11) >> 11;
}

static int32_t packed_q20_output_get(uint32_t sample_index, uint32_t imag)
{
    const volatile uint32_t *words =
        (const volatile uint32_t *)(uintptr_t)PL_Q20_BUFFER;
    uint32_t beat = sample_index / 3u;
    uint32_t bit = (sample_index % 3u) * 42u + (imag ? 21u : 0u);
    uint32_t word = beat * 4u + bit / 32u;
    uint32_t offset = bit & 31u;
    uint64_t merged = (uint64_t)words[word];
    if (offset > 11u)
        merged |= (uint64_t)words[word + 1u] << 32;
    return (int32_t)((uint32_t)((merged >> offset) & 0x1fffffu)
                     << 11) >> 11;
}

static void prepare_demo_waveform(void)
{
    volatile uint32_t *packed =
        (volatile uint32_t *)(uintptr_t)WAVE_BUFFER;
    float *ps = (float *)(uintptr_t)PS_BUFFER;
    uint32_t lfsr = 0x5au;
    uint32_t symbol;
    uint32_t sample;

    /* 64 deterministic PRBS7-driven 2ASK symbols, eight samples/symbol.
     * This is the input used by the thesis-style convolution and recovery
     * pages, and is deliberately regenerated for every model run. */
    waveform_length = 512u;
    for (sample = 0u; sample < ((waveform_length + 5u) / 6u) * 4u;
         ++sample)
        packed[sample] = 0u;
    for (symbol = 0u; symbol < 64u; ++symbol) {
        int32_t level = (lfsr & 1u) ? 524288 : -524288;
        uint32_t feedback = ((lfsr >> 6) ^ (lfsr >> 5)) & 1u;
        lfsr = ((lfsr << 1) | feedback) & 0x7fu;
        if (lfsr == 0u)
            lfsr = 0x5au;
        for (sample = 0u; sample < 8u; ++sample) {
            packed_q20_input_set(symbol * 8u + sample, level);
            ps[2u * (symbol * 8u + sample)] =
                (float)level / 1048576.0f;
            ps[2u * (symbol * 8u + sample) + 1u] = 0.0f;
        }
    }
    ps_length = waveform_length;
    pl_length = 0u;
}

static void start_demo_convolution(void)
{
    prepare_demo_waveform();
    simulation_mode = 0u;
    simulation_running = 1u;
    waveform_cursor = 0u;
    output_cursor = 0u;
    samples_in_snapshot = 0u;
    snapshot_index = 0u;
    prime_snapshot_sequencer();
    start_digital_segment();
}

static void select_frozen_snapshot(int32_t direction)
{
    uint32_t frame_count = realtime_frames != 0u ? realtime_frames : 1u;
    uint32_t before = snapshot_index;
    if (direction < 0) {
        if (snapshot_index != 0u)
            --snapshot_index;
    } else if (snapshot_index + 1u < frame_count) {
        ++snapshot_index;
    }
    if (snapshot_index != before) {
        ++realtime_frame_sequence;
        ++vga_realtime_refreshes;
    }
    rendered_cir_snapshot = 0xffffffffu;
    rendered_vga_snapshot = snapshot_index;
}

static void initialize_reference_playback_buffers(void)
{
    float *h = (float *)(uintptr_t)H_BUFFER;
    float *d = (float *)(uintptr_t)D_BUFFER;
    uint32_t index;
    for (index = 0u;
         index < CHANNEL_GOLDEN_SNAPSHOTS * CHANNEL_GOLDEN_PATHS;
         ++index) {
        h[2u * index] = channel_h_real[index];
        h[2u * index + 1u] = channel_h_imag[index];
        d[index] = channel_delay_seconds[index];
    }
    snapshots = CHANNEL_GOLDEN_SNAPSHOTS;
    realtime_frames = CHANNEL_GOLDEN_SNAPSHOTS - 1u;
    paths = CHANNEL_GOLDEN_PATHS;
    copy_bytes((uint8_t *)(uintptr_t)CLUSTER_BUFFER,
               channel_cluster_scene_payload,
               CHANNEL_CLUSTER_SCENE_BYTES);
    cluster_length = CHANNEL_CLUSTER_SCENE_BYTES;
    load_reference_snapshots();
    prime_snapshot_sequencer();
    channel_data_source = CHANNEL_MODEL_SOURCE_REFERENCE_PLAYBACK;
}

static uint32_t float_word(float value)
{
    union {
        float f;
        uint32_t u;
    } bits;
    bits.f = value;
    return bits.u;
}

static int finite_float(float value)
{
    return (float_word(value) & 0x7f800000u) != 0x7f800000u;
}

static int valid_model_path(struct channel_complex_f32 h, float delay)
{
    return finite_float(h.real) && finite_float(h.imag) &&
           finite_float(delay) &&
           (h.real != 0.0f || h.imag != 0.0f) &&
           delay > 0.0f && delay < 1.0f;
}

static int32_t model_float_to_q20(float value)
{
    int32_t quantized;
    if (value >= 0.99999904632568359375f)
        return 1048575;
    if (value <= -1.0f)
        return -1048576;
    value *= 1048576.0f;
    quantized = (int32_t)(value + (value >= 0.0f ? 0.5f : -0.5f));
    if (quantized > 1048575)
        quantized = 1048575;
    if (quantized < -1048576)
        quantized = -1048576;
    return quantized;
}

/* Independent, bit-oriented reference for the 512-point PL convolution.
 * This validates the accelerator output itself.  It deliberately does not
 * call a symbol detector: comparing y[n] directly with x[n] is invalid for a
 * delayed complex multipath channel and produced roughly 50% false errors on
 * the old VGA page. */
static void build_q20_convolution_reference(void)
{
    const float *h = (const float *)(uintptr_t)H_BUFFER;
    const float *d = (const float *)(uintptr_t)D_BUFFER;
    int32_t *reference = (int32_t *)(uintptr_t)PS_CONV_BUFFER;
    uint32_t sample;

    pl_reference_mismatches = 0u;
    pl_reference_max_error_lsb = 0u;
    for (sample = 0u; sample < waveform_length; ++sample) {
        int64_t acc_re = 0;
        int64_t acc_im = 0;
        uint32_t path;
        for (path = 0u; path < CHANNEL_GOLDEN_PATHS; ++path) {
            uint32_t delay = d[path] > 0.0f ?
                (uint32_t)(d[path] * 100000000.0f + 0.5f) : 0u;
            if (delay > sample || delay >= 1024u)
                continue;
            {
                int32_t x = packed_q20_input_get(sample - delay);
                int32_t re = model_float_to_q20(h[2u * path]);
                int32_t im = model_float_to_q20(h[2u * path + 1u]);
                acc_re += (int64_t)x * re;
                acc_im += (int64_t)x * im;
            }
        }
        acc_re = (acc_re + (acc_re >= 0 ? 524288 : 524287)) >> 20;
        acc_im = (acc_im + (acc_im >= 0 ? 524288 : 524287)) >> 20;
        if (acc_re > 1048575) acc_re = 1048575;
        if (acc_re < -1048576) acc_re = -1048576;
        if (acc_im > 1048575) acc_im = 1048575;
        if (acc_im < -1048576) acc_im = -1048576;
        reference[2u * sample] = (int32_t)acc_re;
        reference[2u * sample + 1u] = (int32_t)acc_im;
    }
}

static uint32_t hash_model_word(uint32_t hash, uint32_t word)
{
    uint32_t byte_index;
    for (byte_index = 0u; byte_index < 4u; ++byte_index) {
        hash ^= (word >> (byte_index * 8u)) & 0xffu;
        hash *= 16777619u;
    }
    return hash;
}

static int valid_realtime_model_config(const struct channel_model_config *cfg)
{
    uint32_t generated_snapshots;
    if (cfg == 0 || cfg->receiver_track_type < 0 ||
        cfg->receiver_track_type > 4 || cfg->transmitter_track_type < 0 ||
        cfg->transmitter_track_type > 4 || cfg->track_length < 1 ||
        cfg->sample_rate < 1 || cfg->receiver_speed < 0 ||
        cfg->receiver_speed > 100 || cfg->transmitter_speed < 0 ||
        cfg->transmitter_speed > 100 ||
        cfg->output_paths != (int32_t)CHANNEL_GOLDEN_PATHS ||
        cfg->initial_clusters != 20 ||
        cfg->carrier_frequency_hz < 1000000 ||
        cfg->carrier_frequency_hz > 2000000000)
        return 0;
    generated_snapshots = (uint32_t)cfg->track_length *
                          (uint32_t)cfg->sample_rate + 1u;
    return generated_snapshots >= 2u &&
           generated_snapshots <= CHANNEL_GOLDEN_SNAPSHOTS;
}

/*
 * Validate and compact H/D as pairs. The old generated reference table
 * compacted coefficient and delay arrays independently, which could pair the
 * LoS coefficient with another path's delay. This commit path never separates
 * the two fields.
 */
static int commit_arm_model_output(const struct channel_model_output *output)
{
    float *h_buffer = (float *)(uintptr_t)H_BUFFER;
    float *d_buffer = (float *)(uintptr_t)D_BUFFER;
    uint32_t snapshot;
    uint32_t hash = 2166136261u;

    if (output == 0 || output->source != CHANNEL_MODEL_SOURCE_ARM ||
        output->snapshots < 2u ||
        output->snapshots > CHANNEL_GOLDEN_SNAPSHOTS ||
        output->paths < CHANNEL_GOLDEN_PATHS ||
        output->row_stride < output->paths ||
        output->cluster_scene_bytes > (WAVE_BUFFER - CLUSTER_BUFFER))
        return -1;

    /* Clear the complete hardware-visible bank first.  Short real-time
     * windows use fewer than 41 snapshots and must not expose stale rows from
     * a previous, longer model job. */
    for (snapshot = 0u; snapshot < CHANNEL_GOLDEN_SNAPSHOTS; ++snapshot) {
        uint32_t path;
        uint32_t row = snapshot * CHANNEL_GOLDEN_PATHS;
        for (path = 0u; path < CHANNEL_GOLDEN_PATHS; ++path) {
            h_buffer[2u * (row + path)] = 0.0f;
            h_buffer[2u * (row + path) + 1u] = 0.0f;
            d_buffer[row + path] = 0.0f;
        }
    }

    for (snapshot = 0u; snapshot < output->snapshots; ++snapshot) {
        uint32_t source_path;
        uint32_t compact_path = 0u;
        uint32_t source_row = snapshot * output->row_stride;
        uint32_t destination_row = snapshot * 80u;

        for (source_path = 0u; source_path < output->paths &&
                              compact_path < 80u; ++source_path) {
            struct channel_complex_f32 h =
                output->h[source_row + source_path];
            float delay = output->delay_seconds[source_row + source_path];
            uint32_t delay_samples;
            uint32_t destination;

            if (!valid_model_path(h, delay))
                continue;
            delay_samples = (uint32_t)(delay * 100000000.0f + 0.5f);
            if (delay_samples >= 1024u)
                continue;
            destination = destination_row + compact_path;
            h_buffer[2u * destination] = h.real;
            h_buffer[2u * destination + 1u] = h.imag;
            d_buffer[destination] = delay;
            hash = hash_model_word(hash, float_word(h.real));
            hash = hash_model_word(hash, float_word(h.imag));
            hash = hash_model_word(hash, float_word(delay));
            ++compact_path;
        }

        while (compact_path < 80u) {
            uint32_t destination = destination_row + compact_path;
            h_buffer[2u * destination] = 0.0f;
            h_buffer[2u * destination + 1u] = 0.0f;
            d_buffer[destination] = 0.0f;
            ++compact_path;
        }
    }

    simulation_running = 0u;
    accel[1] = 0u;
    for (snapshot = 0u;
         snapshot < CHANNEL_GOLDEN_SNAPSHOTS; ++snapshot) {
        uint32_t path;
        uint32_t row = snapshot * 80u;
        for (path = 0u; path < 80u; ++path) {
            uint32_t index = row + path;
            float h_real = h_buffer[2u * index];
            float h_imag = h_buffer[2u * index + 1u];
            float delay = d_buffer[index];
            uint32_t delay_samples =
                delay > 0.0f ?
                    (uint32_t)(delay * 100000000.0f + 0.5f) : 0u;
            int32_t re = model_float_to_q20(h_real);
            int32_t im = model_float_to_q20(h_imag);
            accel[3] = (snapshot << 9) | path;
            accel[4] = delay_samples;
            accel[5] = (uint32_t)re & 0x1fffffu;
            accel[26] = (uint32_t)im & 0x1fffffu;
        }
    }

    if (output->cluster_scene != 0 &&
        output->cluster_scene_bytes != 0u) {
        copy_bytes((uint8_t *)(uintptr_t)CLUSTER_BUFFER,
                   output->cluster_scene, output->cluster_scene_bytes);
        cluster_length = output->cluster_scene_bytes;
    } else {
        cluster_length = 0u;
    }
    snapshots = output->snapshots;
    realtime_frames = output->snapshots - 1u;
    paths = CHANNEL_GOLDEN_PATHS;
    arm_model_result_hash = hash;
    channel_data_source = CHANNEL_MODEL_SOURCE_ARM;
    prime_snapshot_sequencer();
    return 0;
}

static void run_arm_model_job(void)
{
    struct channel_model_output output;
    uint32_t *clear = &__model_bss_start__;
    uint32_t *clear_end = &__model_bss_end__;
    uint32_t clear_words = 0u;
    uint32_t clear_bytes =
        (uint32_t)((uintptr_t)clear_end - (uintptr_t)clear);
    int status;

    arm_model_job_state = ARM_MODEL_RUNNING;
    model_activity_counter = 0u;
    model_activity_x = 390u;
    runtime_mailbox[11] = arm_model_job_state;
    arm_model_error = 0u;

    /*
     * A dual run uses one binary and resets the exact same BSS/random streams
     * before each pass. States 1/2 run libm then PL; states 3/4 reverse that
     * order so validation can distinguish a CORDIC difference from hidden
     * first-pass/second-pass state in the mechanically ported Vitis model.
     */
dual_pass:
    if (de1soc_model_pl_zero(clear, clear_bytes) != 0) {
        while (clear < clear_end) {
            *clear++ = 0u;
            if ((++clear_words & 0x3ffffu) == 0u)
                network_poll();
        }
    }
    /* Random-stream generation itself evaluates sin/cos.  Select and reset
     * the CORDIC transaction path before constructing those streams; doing
     * this afterwards lets the first model job after a cold FPGA reset read
     * stale/empty batch-FIFO state, while a second job happens to work only
     * because the first job finally reset the engine. */
    de1soc_model_set_hw_cordic(arm_model_dual_requested != 1u &&
                               arm_model_dual_requested != 4u);
    de1soc_model_reset_pl_pipeline_stats();
    de1soc_model_set_pl_pipeline(arm_model_dual_requested != 5u &&
                                 arm_model_dual_requested != 8u);
    channel_random_streams_init();
    de1soc_model_profile_reset();
    status = channel_model_generate_vitis(&arm_model_config, &output);
    if (status != 0) {
        arm_model_error = (uint32_t)status;
        arm_model_job_state = ARM_MODEL_ERROR | 1u;
        runtime_mailbox[11] = arm_model_job_state;
        return;
    }
    if (commit_arm_model_output(&output) != 0) {
        arm_model_error = 2u;
        arm_model_job_state = ARM_MODEL_ERROR | 2u;
        runtime_mailbox[11] = arm_model_job_state;
        return;
    }
    if (arm_model_dual_requested == 1u ||
        arm_model_dual_requested == 3u ||
        arm_model_dual_requested == 5u ||
        arm_model_dual_requested == 7u) {
        copy_bytes((uint8_t *)(uintptr_t)REFERENCE_H_BUFFER,
                   (const uint8_t *)(uintptr_t)H_BUFFER,
                   41u * 80u * 2u * sizeof(float));
        copy_bytes((uint8_t *)(uintptr_t)REFERENCE_D_BUFFER,
                   (const uint8_t *)(uintptr_t)D_BUFFER,
                   41u * 80u * sizeof(float));
        ++arm_model_dual_requested;
        clear = &__model_bss_start__;
        clear_words = 0u;
        goto dual_pass;
    }
    arm_model_dual_requested = 0u;
    /* Freeze the complete generated data set.  The thesis UI is an experiment
     * viewer: changing a trajectory creates one deterministic H/D data set,
     * and KEY2/KEY3 browse its valid states.  Repeated sample-clock playback
     * made it impossible to compare a chosen state or prove that edited
     * parameters had actually produced a new result. */
    samples_per_snapshot =
        (4000u + (uint32_t)arm_model_config.sample_rate / 2u) /
        (uint32_t)arm_model_config.sample_rate;
    if (samples_per_snapshot == 0u)
        samples_per_snapshot = 1u;
    simulation_mode = 1u;
    simulation_running = 0u;
    snapshot_index = 0u;
    rendered_cir_snapshot = 0xffffffffu;
    rendered_vga_snapshot = 0u;
    realtime_frame_sequence = 0u;
    prime_snapshot_sequencer();
    active_model_config = arm_model_config;
    trajectory_config_dirty = 0u;
    ++model_dataset_generation;
    arm_model_job_state = ARM_MODEL_DONE;
    runtime_mailbox[11] = arm_model_job_state;
    current_page = 0u;
    render_current_page();
    /* Produce one deterministic 512-point PL convolution for the newly
     * frozen H/D bank.  It is independent of CIR browsing and fills the
     * page-5/page-6 output buffers without restarting cyclic playback. */
    start_demo_convolution();
}

static void run_selected_scenario_suite(void)
{
    uint32_t first = selected_scenario;
    uint32_t last = selected_scenario;
    uint32_t scenario;

    if (selected_scenario == CHANNEL_SCENARIO_ALL) {
        first = 0u;
        last = CHANNEL_SCENARIOS - 1u;
    }
    scenario_suite_active = 1u;
    for (scenario = first; scenario <= last; ++scenario) {
        running_scenario = scenario;
        arm_model_config = channel_scenarios[scenario].config;
        arm_model_dual_requested = 0u;
        run_arm_model_job();
        scenario_result_state[scenario] = arm_model_job_state;
        scenario_result_hash[scenario] = arm_model_result_hash;
        runtime_mailbox[13u + scenario] = arm_model_result_hash;
        if (arm_model_job_state & ARM_MODEL_ERROR)
            break;
    }
    running_scenario = 0xffffffffu;
    runtime_mailbox[12] = selected_scenario;
    scenario_suite_active = 0u;
    /* run_arm_model_job() leaves the final scenario as one immutable H/D data
     * set and starts exactly one convolution job for it. */
}

void *memcpy(void *destination, const void *source, uint32_t count)
{
    uint8_t *dst = (uint8_t *)destination;
    const uint8_t *src = (const uint8_t *)source;
    while (count-- != 0u)
        *dst++ = *src++;
    return destination;
}

void *memset(void *destination, int value, uint32_t count)
{
    uint8_t *dst = (uint8_t *)destination;
    while (count-- != 0u)
        *dst++ = (uint8_t)value;
    return destination;
}

static inline uint32_t read32(uint32_t address)
{
    return *(volatile uint32_t *)(uintptr_t)address;
}

static inline void write32(uint32_t address, uint32_t value)
{
    *(volatile uint32_t *)(uintptr_t)address = value;
}

static inline void barrier(void)
{
    __asm__ volatile("dsb sy" ::: "memory");
}

static uint16_t get_be16(const uint8_t *p)
{
    const volatile uint8_t *v = p;
    uint32_t b0 = v[0];
    uint32_t b1 = v[1];
    return (uint16_t)((b0 << 8) | b1);
}

static uint32_t get_be32(const uint8_t *p)
{
    const volatile uint8_t *v = p;
    uint32_t b0 = v[0];
    uint32_t b1 = v[1];
    uint32_t b2 = v[2];
    uint32_t b3 = v[3];
    return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3;
}

static uint16_t get_le16(const uint8_t *p)
{
    const volatile uint8_t *v = p;
    uint32_t b0 = v[0];
    uint32_t b1 = v[1];
    return (uint16_t)(b0 | (b1 << 8));
}

static uint32_t get_le32(const uint8_t *p)
{
    const volatile uint8_t *v = p;
    uint32_t b0 = v[0];
    uint32_t b1 = v[1];
    uint32_t b2 = v[2];
    uint32_t b3 = v[3];
    return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24);
}

static float get_le_float(const uint8_t *p)
{
    union {
        uint32_t bits;
        float value;
    } converted;
    converted.bits = get_le32(p);
    return converted.value;
}

static void put_be16(uint8_t *p, uint16_t value)
{
    volatile uint8_t *v = p;
    v[0] = (uint8_t)(value >> 8);
    v[1] = (uint8_t)value;
}

static void put_be32(uint8_t *p, uint32_t value)
{
    volatile uint8_t *v = p;
    v[0] = (uint8_t)(value >> 24);
    v[1] = (uint8_t)(value >> 16);
    v[2] = (uint8_t)(value >> 8);
    v[3] = (uint8_t)value;
}

static void put_le16(uint8_t *p, uint16_t value)
{
    volatile uint8_t *v = p;
    v[0] = (uint8_t)value;
    v[1] = (uint8_t)(value >> 8);
}

static void put_le32(uint8_t *p, uint32_t value)
{
    volatile uint8_t *v = p;
    v[0] = (uint8_t)value;
    v[1] = (uint8_t)(value >> 8);
    v[2] = (uint8_t)(value >> 16);
    v[3] = (uint8_t)(value >> 24);
}

static void copy_bytes(uint8_t *dst, const uint8_t *src, uint32_t count)
{
    while (count-- != 0u)
        *dst++ = *src++;
}

static uint32_t string_length(const char *text)
{
    uint32_t n = 0;
    while (text[n] != '\0')
        ++n;
    return n;
}

static int starts_with(const uint8_t *data, uint32_t length,
                       const char *text)
{
    uint32_t n = string_length(text);
    uint32_t i;
    if (length < n)
        return 0;
    for (i = 0; i < n; ++i)
        if (data[i] != (uint8_t)text[i])
            return 0;
    return 1;
}

static uint32_t crc32(const uint8_t *data, uint32_t length)
{
    uint32_t crc = 0xffffffffu;
    uint32_t bit;
    while (length-- != 0u) {
        crc ^= *data++;
        for (bit = 0; bit < 8u; ++bit)
            crc = (crc >> 1) ^ (0xedb88320u & (0u - (crc & 1u)));
    }
    return crc ^ 0xffffffffu;
}

static uint16_t checksum(const uint8_t *data, uint32_t length)
{
    uint32_t sum = 0;
    while (length > 1u) {
        sum += get_be16(data);
        data += 2;
        length -= 2;
    }
    if (length)
        sum += (uint16_t)data[0] << 8;
    while (sum >> 16)
        sum = (sum & 0xffffu) + (sum >> 16);
    return (uint16_t)~sum;
}

static int wait_reg(volatile uint32_t *reg, uint32_t mask,
                    uint32_t expected)
{
    uint32_t timeout = I2C_POLL_LIMIT;
    while (timeout-- != 0u)
        if ((*reg & mask) == expected)
            return 1;
    return 0;
}

static int ltc2607_init(void)
{
    volatile uint32_t *const permodrst =
        (volatile uint32_t *)RSTMGR_PERMODRST;
    volatile uint32_t *const gpio_data =
        (volatile uint32_t *)GPIO1_SWPORTA_DR;
    volatile uint32_t *const gpio_direction =
        (volatile uint32_t *)GPIO1_SWPORTA_DDR;

    *(volatile uint32_t *)SYSMGR_GENERALIO3 = 1u;
    *(volatile uint32_t *)SYSMGR_GENERALIO4 = 1u;
    *(volatile uint32_t *)SYSMGR_FLASHIO4 = 0u;
    *(volatile uint32_t *)SYSMGR_GPLMUX40 = 1u;
    *(volatile uint32_t *)SYSMGR_I2C1_USEFPGA = 0u;
    *permodrst &= ~(1u << 26);
    *gpio_data |= HPS_LTC_GPIO_MASK;
    *gpio_direction |= HPS_LTC_GPIO_MASK;
    *permodrst &= ~(1u << 13);
    barrier();

    i2c1[IC_ENABLE >> 2] = 0u;
    if (!wait_reg(&i2c1[IC_ENABLE_STATUS >> 2], 1u, 0u))
        return -1;
    i2c1[IC_CON >> 2] = 0x65u;
    i2c1[IC_TAR >> 2] = LTC2607_ADDRESS;
    i2c1[IC_SS_SCL_HCNT >> 2] = 400u;
    i2c1[IC_SS_SCL_LCNT >> 2] = 470u;
    i2c1[IC_FS_SCL_HCNT >> 2] = 90u;
    i2c1[IC_FS_SCL_LCNT >> 2] = 160u;
    i2c1[IC_RX_TL >> 2] = 0u;
    i2c1[IC_TX_TL >> 2] = 0u;
    i2c1[IC_INTR_MASK >> 2] = 0u;
    (void)i2c1[IC_CLR_INTR >> 2];
    i2c1[IC_ENABLE >> 2] = 1u;
    return wait_reg(&i2c1[IC_ENABLE_STATUS >> 2], 1u, 1u) ? 0 : -2;
}

static int ltc2607_write(uint8_t channel, uint16_t code)
{
    uint32_t raw;
    uint32_t timeout = I2C_POLL_LIMIT;
    while ((i2c1[IC_STATUS >> 2] & 1u) && timeout-- != 0u) {}
    if (timeout == 0u)
        return -1;
    (void)i2c1[IC_CLR_TX_ABRT >> 2];
    (void)i2c1[IC_CLR_STOP_DET >> 2];
    i2c1[IC_DATA_CMD >> 2] = 0x30u | (channel & 1u);
    i2c1[IC_DATA_CMD >> 2] = code >> 8;
    i2c1[IC_DATA_CMD >> 2] = (code & 0xffu) | 0x200u;
    timeout = I2C_POLL_LIMIT;
    do {
        raw = i2c1[IC_RAW_INTR_STAT >> 2];
        if (raw & (1u << 6)) {
            (void)i2c1[IC_TX_ABRT_SOURCE >> 2];
            (void)i2c1[IC_CLR_TX_ABRT >> 2];
            return -2;
        }
        if (raw & (1u << 9)) {
            (void)i2c1[IC_CLR_STOP_DET >> 2];
            return 0;
        }
    } while (--timeout != 0u);
    return -3;
}

static void fill_rect(uint32_t x0, uint32_t y0, uint32_t x1,
                      uint32_t y1, uint16_t color)
{
    uint32_t x, y;
    if (x1 >= FB_WIDTH) x1 = FB_WIDTH - 1u;
    if (y1 >= FB_HEIGHT) y1 = FB_HEIGHT - 1u;
    for (y = y0; y <= y1; ++y)
        for (x = x0; x <= x1; ++x)
            framebuffer[y * FB_WIDTH + x] = color;
}

static void sw_line(int32_t x0, int32_t y0, int32_t x1,
                    int32_t y1, uint16_t color)
{
    int32_t dx = x1 > x0 ? x1 - x0 : x0 - x1;
    int32_t sx = x0 < x1 ? 1 : -1;
    int32_t dy_abs = y1 > y0 ? y1 - y0 : y0 - y1;
    int32_t dy = -dy_abs;
    int32_t sy = y0 < y1 ? 1 : -1;
    int32_t error = dx + dy;
    for (;;) {
        int32_t twice_error;
        if (x0 >= 0 && x0 < (int32_t)FB_WIDTH &&
            y0 >= 0 && y0 < (int32_t)FB_HEIGHT)
            framebuffer[(uint32_t)y0 * FB_WIDTH + (uint32_t)x0] = color;
        if (x0 == x1 && y0 == y1)
            break;
        twice_error = error * 2;
        if (twice_error >= dy) {
            error += dy;
            x0 += sx;
        }
        if (twice_error <= dx) {
            error += dx;
            y0 += sy;
        }
    }
}

static void hw_line(uint32_t x0, uint32_t y0, uint32_t x1,
                    uint32_t y1, uint16_t color)
{
    uint32_t timeout = 2000000u;
    while ((display[3] & 1u) && timeout-- != 0u) {}
    display[4] = (y0 << 16) | x0;
    display[5] = (y1 << 16) | x1;
    display[6] = (1u << 24) | (1u << 16) | color;
}

static void draw_text(uint32_t x, uint32_t y, const char *text,
                      uint16_t color)
{
    uint32_t glyph, row, col, width;
    while (*text != '\0' && x < FB_WIDTH) {
        uint8_t ch = (uint8_t)*text++;
        if (ch >= 'a' && ch <= 'z')
            ch = (uint8_t)(ch - 'a' + 'A');
        if (ch < SCOPE_FONT_FIRST || ch > SCOPE_FONT_LAST)
            ch = ' ';
        glyph = ch - SCOPE_FONT_FIRST;
        width = scope_font_small_width[glyph];
        for (row = 0; row < SCOPE_FONT_SMALL_H; ++row)
            for (col = 0; col < width; ++col)
                if (scope_font_small[glyph][row * SCOPE_FONT_SMALL_W +
                                             col] != 0u &&
                    x + col < FB_WIDTH && y + row < FB_HEIGHT)
                    framebuffer[(y + row) * FB_WIDTH + x + col] = color;
        x += width + 1u;
    }
}

static const uint16_t *find_chinese_glyph(uint16_t codepoint)
{
    uint32_t low = 0u;
    uint32_t high = CHINESE_FONT_16_COUNT;
    while (low < high) {
        uint32_t middle = low + (high - low) / 2u;
        if (chinese_font_16[middle].codepoint < codepoint)
            low = middle + 1u;
        else
            high = middle;
    }
    return low < CHINESE_FONT_16_COUNT &&
           chinese_font_16[low].codepoint == codepoint ?
           chinese_font_16[low].rows : 0;
}

static void draw_ui_text(uint32_t x, uint32_t y, const char *text,
                         uint16_t color)
{
    const uint8_t *input = (const uint8_t *)text;
    while (*input != 0u && x < FB_WIDTH) {
        if (*input < 0x80u) {
            uint8_t ch = *input++;
            uint32_t glyph;
            uint32_t width;
            char one[2];
            if (ch >= 'a' && ch <= 'z')
                ch = (uint8_t)(ch - 'a' + 'A');
            if (ch < SCOPE_FONT_FIRST || ch > SCOPE_FONT_LAST)
                ch = ' ';
            glyph = ch - SCOPE_FONT_FIRST;
            width = scope_font_small_width[glyph];
            one[0] = (char)ch;
            one[1] = '\0';
            draw_text(x, y, one, color);
            x += width + 1u;
        } else if ((input[0] & 0xf0u) == 0xe0u && input[1] != 0u &&
                   input[2] != 0u) {
            uint16_t codepoint = (uint16_t)(((input[0] & 0x0fu) << 12) |
                ((input[1] & 0x3fu) << 6) | (input[2] & 0x3fu));
            const uint16_t *rows = find_chinese_glyph(codepoint);
            uint32_t row;
            if (rows != 0) {
                for (row = 0u; row < 16u; ++row) {
                    uint32_t column;
                    for (column = 0u; column < 16u; ++column)
                        if ((rows[row] & (1u << (15u - column))) != 0u &&
                            x + column < FB_WIDTH && y + row < FB_HEIGHT)
                            framebuffer[(y + row) * FB_WIDTH + x + column] =
                                color;
                }
            }
            x += 17u;
            input += 3;
        } else {
            ++input;
        }
    }
}

static void draw_ui_header(uint32_t active_page, const char *title)
{
    static const char *const tabs[UI_PAGE_COUNT] = {
        "总览", "PDP", "三维", "统计", "频响", "卷积", "参数"
    };
    static const uint16_t tab_x[UI_PAGE_COUNT] =
        {12u, 84u, 151u, 223u, 295u, 367u, 439u};
    uint32_t page;
    fill_rect(0, 0, 639, 51, 0x020fu);
    for (page = 0u; page < UI_PAGE_COUNT; ++page) {
        uint16_t color = page == active_page ? 0xffffu : 0x8410u;
        if (page == active_page)
            fill_rect(tab_x[page] - 5u, 4u, tab_x[page] + 56u, 29u,
                      0x1295u);
        draw_ui_text(tab_x[page], 8u, tabs[page], color);
    }
    draw_ui_text(12u, 32u, title, 0xcfffu);
    draw_ui_text(493u, 32u, "KEY0/1 页面", 0x7befu);
}

static void u32_text(uint32_t value, char *buffer)
{
    char reverse[11];
    uint32_t count = 0u, index;
    if (value == 0u) {
        buffer[0] = '0';
        buffer[1] = '\0';
        return;
    }
    while (value != 0u && count < 10u) {
        reverse[count++] = (char)('0' + value % 10u);
        value /= 10u;
    }
    for (index = 0u; index < count; ++index)
        buffer[index] = reverse[count - index - 1u];
    buffer[count] = '\0';
}

static void s32_text(int32_t value, char *buffer)
{
    if (value < 0) {
        buffer[0] = '-';
        u32_text((uint32_t)(-(int64_t)value), buffer + 1);
    } else {
        u32_text((uint32_t)value, buffer);
    }
}

static void hex32_text(uint32_t value, char *buffer)
{
    static const char digits[] = "0123456789ABCDEF";
    uint32_t index;
    for (index = 0u; index < 8u; ++index)
        buffer[index] = digits[(value >> ((7u - index) * 4u)) & 15u];
    buffer[8] = '\0';
}

static void scope_grid(uint32_t x0, uint32_t y0,
                       uint32_t x1, uint32_t y1)
{
    uint32_t x;
    fill_rect(x0, y0, x1, y1, 0x1082u);
    for (x = x0; x <= x1; x += 40u)
        sw_line((int32_t)x, (int32_t)y0,
                (int32_t)x, (int32_t)y1, 0x18e3u);
    sw_line((int32_t)x0, (int32_t)((y0 + y1) / 2u),
            (int32_t)x1, (int32_t)((y0 + y1) / 2u), 0x18e3u);
}

static void reset_scope_traces(void)
{
    uint32_t channel;
    for (channel = 0u; channel < 2u; ++channel) {
        adc_trace[channel].x = channel == 0u ? 20u : 335u;
        adc_trace[channel].min_sample = 4095u;
        adc_trace[channel].max_sample = 0u;
        adc_trace[channel].last_span = 0u;
        adc_trace[channel].peak = 8u;
        adc_trace[channel].center_q8 = 0;
        adc_trace[channel].previous_y = 0;
        adc_trace[channel].initialized = 0u;
        adc_trace[channel].have_previous = 0u;
    }
    status_sample_divider = 0u;
}

static void plot_scope_sample(uint32_t channel, uint16_t sample)
{
    struct scope_trace *trace = &adc_trace[channel];
    uint32_t x0 = channel == 0u ? 20u : 335u;
    uint32_t x1 = channel == 0u ? 303u : 616u;
    uint32_t y0 = 86u;
    uint32_t y1 = 205u;
    int32_t centered;
    int32_t magnitude;
    int32_t y;

    if (!trace->initialized) {
        trace->center_q8 = (int32_t)sample << 8;
        trace->initialized = 1u;
    }
    trace->center_q8 +=
        ((((int32_t)sample << 8) - trace->center_q8) >> 6);
    centered = (int32_t)sample - (trace->center_q8 >> 8);
    magnitude = centered < 0 ? -centered : centered;
    if ((uint32_t)magnitude > trace->peak)
        trace->peak = (uint32_t)magnitude;
    else if (trace->peak > 8u && (trace->x & 31u) == 0u)
        --trace->peak;

    if (sample < trace->min_sample) trace->min_sample = sample;
    if (sample > trace->max_sample) trace->max_sample = sample;

    if (trace->x > x1) {
        trace->last_span = trace->max_sample - trace->min_sample;
        trace->min_sample = 4095u;
        trace->max_sample = 0u;
        trace->x = x0;
        trace->have_previous = 0u;
        scope_grid(x0, y0, x1, y1);
    }

    y = (int32_t)((y0 + y1) / 2u) -
        centered * (int32_t)((y1 - y0) / 2u - 3u) /
        (int32_t)trace->peak;
    if (y < (int32_t)y0) y = (int32_t)y0;
    if (y > (int32_t)y1) y = (int32_t)y1;
    if (trace->have_previous)
        hw_line(trace->x - 1u, (uint32_t)trace->previous_y,
                trace->x, (uint32_t)y,
                channel == 0u ? 0x07ffu : 0xffe0u);
    else
        hw_line(trace->x, (uint32_t)y, trace->x, (uint32_t)y,
                channel == 0u ? 0x07ffu : 0xffe0u);
    trace->previous_y = y;
    trace->have_previous = 1u;
    ++trace->x;
}

static void read_pl_path(uint32_t snapshot, uint32_t path,
                         uint16_t *delay, int32_t *re, int32_t *im)
{
    /* Word 3 selects the PL snapshot RAM observation port.  Multiple MMIO
     * reads cover the registered selector, M10K output, and CSR return. */
    accel[3] = (snapshot << 9) | path;
    barrier();
    (void)accel[23];
    (void)accel[24];
    (void)accel[26];
    *delay = (uint16_t)(accel[23] & 0x3ffu);
    *re = (int32_t)accel[24];
    *im = (int32_t)accel[26];
}

static uint64_t coefficient_power(int32_t re, int32_t im)
{
    uint64_t abs_re = (uint64_t)(re < 0 ? -re : re);
    uint64_t abs_im = (uint64_t)(im < 0 ? -im : im);
    return abs_re * abs_re + abs_im * abs_im;
}

static uint8_t power_db_level(uint64_t power)
{
    uint64_t shifted;
    uint32_t fraction;
    uint32_t msb = 0u;
    int32_t db_tenths;
    if (power == 0u)
        return 0u;
    shifted = power;
    while (shifted > 1u) {
        shifted >>= 1;
        ++msb;
    }
    shifted = power << (63u - msb);
    fraction = (uint32_t)((shifted >> 55) & 0xffu);
    /* 10*log10(2) = 3.0103 dB.  Linear interpolation within one
     * log2 octave has less than 0.3 dB display error. */
    db_tenths = ((int32_t)msb - 40) * 30 +
                (int32_t)(fraction * 30u / 256u);
    if (db_tenths <= -1200)
        return 0u;
    if (db_tenths >= 0)
        return 255u;
    return (uint8_t)((db_tenths + 1200) * 255 / 1200);
}

static uint32_t delay_axis_ceiling(uint32_t maximum_delay)
{
    uint32_t ceiling;
    if (maximum_delay <= 500u)
        ceiling = ((maximum_delay + 49u) / 50u) * 50u;
    else
        ceiling = ((maximum_delay + 99u) / 100u) * 100u;
    if (ceiling < 50u)
        ceiling = 50u;
    if (ceiling > LIVE_PDP_MAX_DELAY)
        ceiling = LIVE_PDP_MAX_DELAY;
    return ceiling;
}

static uint16_t jet_color(uint32_t level)
{
    int32_t t = (int32_t)(level > 255u ? 255u : level) * 4;
    int32_t red = 383 - (t > 765 ? t - 765 : 765 - t);
    int32_t green = 383 - (t > 510 ? t - 510 : 510 - t);
    int32_t blue = 383 - (t > 255 ? t - 255 : 255 - t);
    if (red < 0) red = 0; else if (red > 255) red = 255;
    if (green < 0) green = 0; else if (green > 255) green = 255;
    if (blue < 0) blue = 0; else if (blue > 255) blue = 255;
    return (uint16_t)(((uint32_t)red >> 3) << 11 |
                      ((uint32_t)green >> 2) << 5 |
                      ((uint32_t)blue >> 3));
}

static void capture_live_pl_pdp(void)
{
    uint8_t *levels = (uint8_t *)(uintptr_t)LIVE_PDP_BUFFER;
    volatile uint64_t *power =
        (volatile uint64_t *)(uintptr_t)PDP_POWER_BUFFER;
    uint32_t snapshot;
    uint32_t maximum_delay = 1u;
    for (snapshot = 0u; snapshot < realtime_frames; ++snapshot) {
        uint32_t path;
        uint32_t bin;
        for (bin = 0u; bin < LIVE_PDP_BINS; ++bin)
            power[bin] = 0u;
        for (path = 0u; path < CHANNEL_GOLDEN_PATHS; ++path) {
            uint16_t delay;
            int32_t re, im;
            uint64_t path_power;
            read_pl_path(snapshot, path, &delay, &re, &im);
            if (delay > LIVE_PDP_MAX_DELAY)
                continue;
            if (delay > maximum_delay)
                maximum_delay = delay;
            path_power = coefficient_power(re, im);
            if (UINT64_MAX - power[delay] < path_power)
                power[delay] = UINT64_MAX;
            else
                power[delay] += path_power;
        }
        for (bin = 0u; bin < LIVE_PDP_BINS; ++bin)
            levels[snapshot * LIVE_PDP_BINS + bin] =
                power_db_level(power[bin]);
    }
    for (; snapshot < CHANNEL_GOLDEN_SNAPSHOTS; ++snapshot) {
        uint32_t bin;
        for (bin = 0u; bin < LIVE_PDP_BINS; ++bin)
            levels[snapshot * LIVE_PDP_BINS + bin] = 0u;
    }
    live_pdp_max_delay = delay_axis_ceiling(maximum_delay);
}

static void draw_snapshot_cir(void)
{
    volatile uint64_t *delay_power =
        (volatile uint64_t *)(uintptr_t)PDP_POWER_BUFFER;
    uint32_t frame_count = realtime_frames != 0u ? realtime_frames : 1u;
    uint32_t selected = snapshot_index % frame_count;
    uint32_t path;
    uint32_t grid;
    uint32_t maximum_delay = 1u;
    uint32_t axis_max;
    char value[12];

    for (grid = 0u; grid < LIVE_PDP_BINS; ++grid)
        delay_power[grid] = 0u;
    for (path = 0u; path < CHANNEL_GOLDEN_PATHS; ++path) {
        uint16_t delay;
        int32_t re, im;
        uint64_t power;
        read_pl_path(selected, path, &delay, &re, &im);
        if (delay > LIVE_PDP_MAX_DELAY)
            continue;
        power = coefficient_power(re, im);
        if (power == 0u)
            continue;
        if (delay > maximum_delay)
            maximum_delay = delay;
        if (UINT64_MAX - delay_power[delay] < power)
            delay_power[delay] = UINT64_MAX;
        else
            delay_power[delay] += power;
    }
    axis_max = delay_axis_ceiling(maximum_delay);

    /* MATLAB-like axes: white canvas and the default MATLAB blue trace. */
    fill_rect(20, 270, 401, 456, 0xffffu);
    sw_line(30, 440, 396, 440, 0x0000u);
    sw_line(30, 278, 30, 440, 0x0000u);
    for (grid = 0u; grid <= 4u; ++grid) {
        uint32_t x = 30u + grid * 91u;
        uint32_t y = 280u + grid * 40u;
        sw_line((int32_t)x, 278, (int32_t)x, 440, 0xdefbu);
        sw_line(30, (int32_t)y, 396, (int32_t)y, 0xdefbu);
    }
    for (path = 0u; path <= axis_max; ++path) {
        uint64_t power = delay_power[path];
        uint32_t level;
        uint32_t x;
        uint32_t y;
        if (power == 0u)
            continue;
        level = power_db_level(power);
        x = 30u + path * 366u / axis_max;
        y = 280u + (255u - level) * 160u / 255u;
        sw_line((int32_t)x, 439, (int32_t)x, (int32_t)y, 0x0397u);
        fill_rect(x > 30u ? x - 1u : x, y, x + 1u, y + 2u,
                  0x0397u);
    }
    draw_text(32, 448, "0 NS", 0xcfffu);
    u32_text(axis_max * 10u, value);
    draw_text(316, 448, value, 0xcfffu);
    draw_text(364, 448, "NS", 0xcfffu);
    draw_text(34, 282, "0 DB", 0x0000u);
    draw_text(34, 424, "-120", 0x0000u);
    rendered_cir_snapshot = selected;
}

static void draw_realtime_header(void)
{
    char value[12];
    uint32_t frame_count = realtime_frames != 0u ? realtime_frames : 1u;
    uint32_t selected = snapshot_index % frame_count;
    uint32_t elapsed_ms = arm_model_config.sample_rate > 0 ?
        selected * 1000u / (uint32_t)arm_model_config.sample_rate : 0u;

    fill_rect(500, 4, 637, 29, 0x020fu);
    draw_ui_text(504, 8, "帧", 0x07ffu);
    u32_text(selected + 1u, value);
    draw_text(524, 8, value, 0xffffu);
    draw_text(548, 8, "/", 0x7befu);
    u32_text(frame_count, value);
    draw_text(560, 8, value, 0xffffu);
    draw_text(592, 8, "T", 0xffe0u);
    u32_text(elapsed_ms, value);
    draw_text(610, 8, value, 0xffffu);
}

static void render_status_panel(void)
{
    char value[12];
    fill_rect(430, 266, 619, 456, 0x1082u);
    draw_ui_text(432, 274, "ADC0 幅度", 0x07ffu);
    u32_text(adc_trace[0].last_span, value);
    draw_text(548, 274, value, 0xffffu);
    draw_ui_text(432, 304, "ADC1 幅度", 0xffe0u);
    u32_text(adc_trace[1].last_span, value);
    draw_text(548, 304, value, 0xffffu);
    draw_ui_text(432, 334, "采样点", 0xcfffu);
    u32_text(adc[5], value);
    draw_text(530, 334, value, 0xffffu);
    draw_ui_text(432, 364, "DAC 错误", dac_errors ? 0xf800u : 0x07e0u);
    u32_text(dac_errors, value);
    draw_text(530, 364, value, 0xffffu);
    draw_ui_text(432, 394, "H/D 数据已固定", 0x07e0u);
    draw_ui_text(432, 424,
              simulation_running ? "卷积运行中" : "系统就绪", 0xffffu);
    draw_ui_text(432, 444,
              channel_data_source ==
                      CHANNEL_MODEL_SOURCE_REFERENCE_PLAYBACK ?
                  "测试数据回放" : "板端模型 H/D",
              channel_data_source ==
                      CHANNEL_MODEL_SOURCE_REFERENCE_PLAYBACK ?
                  0xffe0u : 0x07e0u);
}

struct scene_bounds3d {
    float min_x, max_x;
    float min_y, max_y;
    float min_z, max_z;
};

static void scene_bounds_add(struct scene_bounds3d *bounds,
                             float x, float y, float z)
{
    if (x < bounds->min_x) bounds->min_x = x;
    if (x > bounds->max_x) bounds->max_x = x;
    if (y < bounds->min_y) bounds->min_y = y;
    if (y > bounds->max_y) bounds->max_y = y;
    if (z < bounds->min_z) bounds->min_z = z;
    if (z > bounds->max_z) bounds->max_z = z;
}

static void scene_bounds_finish(struct scene_bounds3d *bounds)
{
    float pad;
    if (bounds->max_x - bounds->min_x < 1.0f) {
        bounds->min_x -= 0.5f;
        bounds->max_x += 0.5f;
    }
    if (bounds->max_y - bounds->min_y < 1.0f) {
        bounds->min_y -= 0.5f;
        bounds->max_y += 0.5f;
    }
    if (bounds->max_z - bounds->min_z < 1.0f) {
        bounds->min_z -= 0.5f;
        bounds->max_z += 0.5f;
    }
    pad = (bounds->max_x - bounds->min_x) * 0.05f;
    bounds->min_x -= pad; bounds->max_x += pad;
    pad = (bounds->max_y - bounds->min_y) * 0.05f;
    bounds->min_y -= pad; bounds->max_y += pad;
    pad = (bounds->max_z - bounds->min_z) * 0.08f;
    bounds->min_z -= pad; bounds->max_z += pad;
}

static void scene_project_3d(const struct scene_bounds3d *bounds,
                             float x, float y, float z,
                             int32_t *screen_x, int32_t *screen_y)
{
    float nx = (x - bounds->min_x) /
               (bounds->max_x - bounds->min_x) - 0.5f;
    float ny = (y - bounds->min_y) /
               (bounds->max_y - bounds->min_y) - 0.5f;
    float nz = (z - bounds->min_z) /
               (bounds->max_z - bounds->min_z);
    int32_t sx = 320 + (int32_t)(nx * 430.0f - ny * 250.0f);
    int32_t sy = 366 + (int32_t)((nx + ny) * 118.0f - nz * 250.0f);
    if (sx < 28) sx = 28;
    if (sx > 612) sx = 612;
    if (sy < 64) sy = 64;
    if (sy > 410) sy = 410;
    *screen_x = sx;
    *screen_y = sy;
}

static void render_page_zero(void)
{
    fill_rect(0, 0, 639, 479, 0x0841u);
    fill_rect(12, 58, 314, 218, 0x1082u);
    fill_rect(326, 58, 627, 218, 0x1082u);
    fill_rect(12, 232, 410, 466, 0x1082u);
    fill_rect(422, 232, 627, 466, 0x1082u);
    scope_grid(20, 86, 303, 205);
    scope_grid(335, 86, 616, 205);
    draw_ui_header(0u, "实时总览 / CIR 与模拟闭环");
    draw_ui_text(20, 66, "ADC0 输入", 0x07ffu);
    draw_ui_text(336, 66, "ADC1 输出", 0xffe0u);
    draw_ui_text(20, 240, "当前快照 CIR |H| (dB)", 0x7fffu);
    draw_ui_text(250, 240, "KEY2/3 切换快照", 0xcfffu);
    draw_ui_text(432, 240, "运行状态", 0xffffu);
    draw_snapshot_cir();
    draw_realtime_header();
    reset_scope_traces();
    render_status_panel();
}

static void render_page_one(void)
{
    uint8_t *levels = (uint8_t *)(uintptr_t)LIVE_PDP_BUFFER;
    uint32_t row, col;
    fill_rect(0, 0, 639, 479, 0x0021u);
    draw_ui_header(1u, "时变功率时延分布 / 全部快照");
    draw_ui_text(356, 32,
              channel_data_source ==
                      CHANNEL_MODEL_SOURCE_REFERENCE_PLAYBACK ?
                  "测试数据" : "板端模型 H/D",
              channel_data_source ==
                      CHANNEL_MODEL_SOURCE_REFERENCE_PLAYBACK ?
                  0xffe0u : 0x07e0u);
    uint32_t frame_count = realtime_frames != 0u ? realtime_frames : 1u;
    capture_live_pl_pdp();
    for (row = 0u; row < 380u; ++row) {
        uint32_t source_y = (379u - row) *
                            ((frame_count - 1u) << 8) / 379u;
        uint32_t y0 = source_y >> 8;
        uint32_t y1 = y0 + 1u < frame_count ? y0 + 1u : y0;
        uint32_t fy = source_y & 0xffu;
        for (col = 0u; col < 550u; ++col) {
            uint32_t source_x = col *
                                (live_pdp_max_delay << 8) / 549u;
            uint32_t x0 = source_x >> 8;
            uint32_t x1 = x0 + 1u < LIVE_PDP_BINS ? x0 + 1u : x0;
            uint32_t fx = source_x & 0xffu;
            int32_t top;
            int32_t bottom;
            uint32_t level;
            top = levels[y0 * LIVE_PDP_BINS + x0] +
                ((int32_t)levels[y0 * LIVE_PDP_BINS + x1] -
                 levels[y0 * LIVE_PDP_BINS + x0]) * (int32_t)fx / 256;
            bottom = levels[y1 * LIVE_PDP_BINS + x0] +
                ((int32_t)levels[y1 * LIVE_PDP_BINS + x1] -
                 levels[y1 * LIVE_PDP_BINS + x0]) * (int32_t)fx / 256;
            level = (uint32_t)(top +
                (bottom - top) * (int32_t)fy / 256);
            framebuffer[(60u + row) * FB_WIDTH + 28u + col] =
                jet_color(level);
        }
    }
    for (row = 0u; row < 380u; ++row) {
        uint32_t level = 255u - row * 255u / 379u;
        fill_rect(590, 60u + row, 607, 60u + row,
                  jet_color(level));
    }
    draw_text(28, 448, "0 NS", 0xcfffu);
    {
        char delay_label[12];
        u32_text(live_pdp_max_delay * 10u, delay_label);
        draw_text(510, 448, delay_label, 0xcfffu);
        draw_text(562, 448, "NS", 0xcfffu);
    }
    {
        char value[12];
        uint32_t duration_s = arm_model_config.sample_rate > 0 ?
            (frame_count - 1u) / (uint32_t)arm_model_config.sample_rate :
            frame_count - 1u;
        u32_text(duration_s, value);
        draw_text(3, 62, value, 0xcfffu);
        draw_text(23, 62, "S", 0xcfffu);
    }
    draw_text(3, 426, "0 S", 0xcfffu);
    draw_ui_text(3, 236, "时间", 0xcfffu);
    draw_text(610, 62, "0 DB", 0xffffu);
    draw_text(610, 244, "-60", 0xffffu);
    draw_text(610, 426, "-120", 0xffffu);
    draw_text(610, 444, "DB", 0xcfffu);
}

static void render_page_two(void)
{
    const uint8_t *scene = channel_data_source == CHANNEL_MODEL_SOURCE_ARM &&
                           cluster_length >= 32u ?
                           (const uint8_t *)(uintptr_t)CLUSTER_BUFFER :
                           channel_cluster_scene_payload;
    uint32_t scene_snapshots = get_le16(scene + 12u);
    uint32_t snapshot_offset = get_le32(scene + 20u);
    uint32_t record_offset = get_le32(scene + 24u);
    uint32_t snapshot_bytes = get_le16(scene + 8u);
    uint32_t record_bytes = get_le16(scene + 10u);
    uint32_t snap;
    uint32_t selected;
    int32_t prior_tx_x = 0, prior_tx_y = 0;
    int32_t prior_rx_x = 0, prior_rx_y = 0;
    int32_t current_tx_x = 0, current_tx_y = 0;
    int32_t current_rx_x = 0, current_rx_y = 0;
    uint32_t selected_base;
    uint32_t record_start;
    uint32_t record_count;
    uint32_t scene_records;
    uint32_t record;
    struct scene_bounds3d bounds = {
        1.0e30f, -1.0e30f, 1.0e30f, -1.0e30f,
        1.0e30f, -1.0e30f
    };
    char value[12];
    if (get_le32(scene) != 0x55534c43u || scene_snapshots == 0u ||
        snapshot_bytes < 48u || record_bytes < 32u) {
        scene = channel_cluster_scene_payload;
        scene_snapshots = CHANNEL_CLUSTER_SNAPSHOTS;
        snapshot_offset = 32u;
        record_offset = 32u + CHANNEL_CLUSTER_SNAPSHOTS * 48u;
        snapshot_bytes = 48u;
        record_bytes = 32u;
    }
    selected = snapshot_index % scene_snapshots;
    selected_base = snapshot_offset + selected * snapshot_bytes;
    record_start = get_le16(scene + selected_base + 10u);
    record_count = get_le16(scene + selected_base + 12u);
    scene_records = get_le16(scene + 14u);
    for (snap = 0u; snap < scene_snapshots; ++snap) {
        uint32_t base = snapshot_offset + snap * snapshot_bytes;
        float tx_x = get_le_float(scene + base + 16u);
        float tx_y = get_le_float(scene + base + 20u);
        float tx_z = get_le_float(scene + base + 24u);
        float rx_x = get_le_float(scene + base + 28u);
        float rx_y = get_le_float(scene + base + 32u);
        float rx_z = get_le_float(scene + base + 36u);
        scene_bounds_add(&bounds, tx_x, tx_y, tx_z);
        scene_bounds_add(&bounds, rx_x, rx_y, rx_z);
    }
    for (record = 0u; record < scene_records; ++record) {
        uint32_t base = record_offset + record * record_bytes;
        float x = get_le_float(scene + base + 12u);
        float y = get_le_float(scene + base + 16u);
        float z = get_le_float(scene + base + 20u);
        scene_bounds_add(&bounds, x, y, z);
    }
    scene_bounds_finish(&bounds);
    {
        int32_t ox, oy, xx, xy, yx, yy, zx, zy;
        scene_project_3d(&bounds, bounds.min_x, bounds.min_y,
                         bounds.min_z, &ox, &oy);
        scene_project_3d(&bounds, bounds.max_x, bounds.min_y,
                         bounds.min_z, &xx, &xy);
        scene_project_3d(&bounds, bounds.min_x, bounds.max_y,
                         bounds.min_z, &yx, &yy);
        scene_project_3d(&bounds, bounds.min_x, bounds.min_y,
                         bounds.max_z, &zx, &zy);
        fill_rect(0, 0, 639, 479, 0x0841u);
        draw_ui_header(2u, "三维轨迹与簇生灭");
        sw_line(ox, oy, xx, xy, 0xf800u);
        sw_line(ox, oy, yx, yy, 0x07e0u);
        sw_line(ox, oy, zx, zy, 0x07ffu);
        draw_text((uint32_t)xx, (uint32_t)xy, "X(m)", 0xf800u);
        draw_text((uint32_t)yx, (uint32_t)yy, "Y(m)", 0x07e0u);
        draw_text((uint32_t)zx, (uint32_t)zy, "Z(m)", 0x07ffu);
    }
    for (snap = 0u; snap < scene_snapshots; ++snap) {
        uint32_t base = snapshot_offset + snap * snapshot_bytes;
        int32_t tx_x, tx_y, rx_x, rx_y;
        scene_project_3d(&bounds,
                         get_le_float(scene + base + 16u),
                         get_le_float(scene + base + 20u),
                         get_le_float(scene + base + 24u), &tx_x, &tx_y);
        scene_project_3d(&bounds,
                         get_le_float(scene + base + 28u),
                         get_le_float(scene + base + 32u),
                         get_le_float(scene + base + 36u), &rx_x, &rx_y);
        if (snap != 0u) {
            sw_line(prior_tx_x, prior_tx_y, tx_x, tx_y, 0x07ffu);
            sw_line(prior_rx_x, prior_rx_y, rx_x, rx_y, 0x07e0u);
        }
        if (snap == selected) {
            current_tx_x = tx_x; current_tx_y = tx_y;
            current_rx_x = rx_x; current_rx_y = rx_y;
        }
        prior_tx_x = tx_x;
        prior_tx_y = tx_y;
        prior_rx_x = rx_x;
        prior_rx_y = rx_y;
    }
    for (record = 0u; record < record_count; ++record) {
        uint32_t base = record_offset +
                        (record_start + record) * record_bytes;
        int32_t x, y;
        uint16_t kind = get_le16(scene + base + 4u);
        uint16_t state = get_le16(scene + base + 6u);
        uint16_t color = state == 1u ? 0x07e0u :
                         state == 3u ? 0xf800u :
                         kind == 2u ? 0xffe0u : 0xf81fu;
        scene_project_3d(&bounds,
                         get_le_float(scene + base + 12u),
                         get_le_float(scene + base + 16u),
                         get_le_float(scene + base + 20u), &x, &y);
        if (state == 3u) {
            sw_line(x - 3, y - 3, x + 3, y + 3, color);
            sw_line(x - 3, y + 3, x + 3, y - 3, color);
        } else {
            fill_rect((uint32_t)(x - 2), (uint32_t)(y - 2),
                      (uint32_t)(x + 2), (uint32_t)(y + 2), color);
        }
    }
    fill_rect((uint32_t)(current_tx_x - 4), (uint32_t)(current_tx_y - 4),
              (uint32_t)(current_tx_x + 4), (uint32_t)(current_tx_y + 4),
              0x07ffu);
    fill_rect((uint32_t)(current_rx_x - 4), (uint32_t)(current_rx_y - 4),
              (uint32_t)(current_rx_x + 4), (uint32_t)(current_rx_y + 4),
              0x07e0u);
    draw_ui_text(24, 418, "TX 青色  RX 绿色  新生 绿色  消亡 红色X", 0xffffu);
    draw_ui_text(24, 442, "簇固定(m)  新生/消亡  KEY2/3 切换快照", 0xffffu);
    draw_text(440, 52, "N", 0xcfffu);
    u32_text(get_le16(scene + selected_base + 2u), value);
    draw_text(458, 52, value, 0xffffu);
    draw_text(492, 52, "D", 0xcfffu);
    u32_text(get_le16(scene + selected_base + 4u), value);
    draw_text(510, 52, value, 0xffffu);
    draw_text(544, 52, "B", 0x07e0u);
    u32_text(get_le16(scene + selected_base + 6u), value);
    draw_text(562, 52, value, 0xffffu);
    draw_text(596, 52, "X", 0xf800u);
    u32_text(get_le16(scene + selected_base + 8u), value);
    draw_text(612, 52, value, 0xffffu);
    draw_realtime_header();
}

static void graph_panel(uint32_t x0, uint32_t y0, uint32_t x1,
                        uint32_t y1, const char *title)
{
    uint32_t x, y;
    fill_rect(x0, y0, x1, y1, 0x1082u);
    for (x = x0 + 40u; x < x1 - 8u; x += 64u)
        sw_line((int32_t)x, (int32_t)(y0 + 30u),
                (int32_t)x, (int32_t)(y1 - 25u), 0x18e3u);
    for (y = y0 + 30u; y < y1 - 20u; y += 38u)
        sw_line((int32_t)(x0 + 38u), (int32_t)y,
                (int32_t)(x1 - 8u), (int32_t)y, 0x18e3u);
    sw_line((int32_t)(x0 + 38u), (int32_t)(y1 - 25u),
            (int32_t)(x1 - 8u), (int32_t)(y1 - 25u), 0x7befu);
    sw_line((int32_t)(x0 + 38u), (int32_t)(y0 + 30u),
            (int32_t)(x0 + 38u), (int32_t)(y1 - 25u), 0x7befu);
    draw_ui_text(x0 + 10u, y0 + 8u, title, 0xffffu);
}

static void render_page_three(void)
{
    const float *h = (const float *)(uintptr_t)H_BUFFER;
    const float *d = (const float *)(uintptr_t)D_BUFFER;
    float mean_h[41];
    float mean_d_ns[41];
    float max_h = 0.0f;
    float max_d = 0.0f;
    uint32_t snap;
    uint32_t frame_count = realtime_frames != 0u ? realtime_frames : 1u;
    uint32_t available = frame_count;

    fill_rect(0, 0, 639, 479, 0x0841u);
    draw_ui_header(3u, "全时段 H/D 统计");
    graph_panel(12, 56, 627, 245, "平均 |H| (线性幅度)，横轴时间 (s)");
    graph_panel(12, 258, 627, 466, "平均有效时延 (ns)，横轴时间 (s)");
    for (snap = 0u; snap < available; ++snap) {
        uint32_t path;
        uint32_t valid = 0u;
        float sum_h = 0.0f;
        float sum_d = 0.0f;
        for (path = 0u; path < 80u; ++path) {
            uint32_t index = snap * 80u + path;
            float re = h[2u * index];
            float im = h[2u * index + 1u];
            if (d[index] <= 0.0f)
                continue;
            sum_h += sqrtf(re * re + im * im);
            sum_d += d[index] * 1000000000.0f;
            ++valid;
        }
        mean_h[snap] = valid ? sum_h / (float)valid : 0.0f;
        mean_d_ns[snap] = valid ? sum_d / (float)valid : 0.0f;
        if (mean_h[snap] > max_h) max_h = mean_h[snap];
        if (mean_d_ns[snap] > max_d) max_d = mean_d_ns[snap];
    }
    if (max_h <= 0.0f) max_h = 1.0f;
    if (max_d <= 0.0f) max_d = 1.0f;
    for (snap = 1u; snap < available; ++snap) {
        uint32_t denominator = frame_count > 1u ? frame_count - 1u : 1u;
        int32_t x0 = 50 + (int32_t)((snap - 1u) * 565u / denominator);
        int32_t x1 = 50 + (int32_t)(snap * 565u / denominator);
        int32_t yh0 = 220 - (int32_t)(mean_h[snap - 1u] * 145.0f / max_h);
        int32_t yh1 = 220 - (int32_t)(mean_h[snap] * 145.0f / max_h);
        int32_t yd0 = 441 - (int32_t)(mean_d_ns[snap - 1u] * 150.0f / max_d);
        int32_t yd1 = 441 - (int32_t)(mean_d_ns[snap] * 150.0f / max_d);
        sw_line(x0, yh0, x1, yh1, 0x07ffu);
        sw_line(x0, yd0, x1, yd1, 0xffe0u);
    }
    draw_text(48, 224, "0 s", 0xcfffu);
    {
        char value[12];
        uint32_t duration_s = arm_model_config.sample_rate > 0 ?
            (frame_count - 1u) / (uint32_t)arm_model_config.sample_rate :
            frame_count - 1u;
        u32_text(duration_s, value);
        draw_text(592, 224, value, 0xcfffu);
        draw_text(592, 445, value, 0xcfffu);
    }
    draw_text(48, 445, "0 s", 0xcfffu);
}

static void render_page_four(void)
{
    const float *h = (const float *)(uintptr_t)H_BUFFER;
    const float *d = (const float *)(uintptr_t)D_BUFFER;
    float phase_re[80], phase_im[80], step_re[80], step_im[80];
    float response_db[512];
    float min_db = 1.0e30f, max_db = -1.0e30f;
    uint32_t frame_count = realtime_frames != 0u ? realtime_frames : 1u;
    uint32_t selected = snapshot_index % frame_count;
    uint32_t path, point;
    const float pi = 3.14159265358979323846f;

    fill_rect(0, 0, 639, 479, 0x0841u);
    draw_ui_header(4u, "信道频率响应 H(f)");
    graph_panel(12, 58, 627, 455, "|H(f)| (dB) / 当前快照");
    for (path = 0u; path < 80u; ++path) {
        float delay = d[selected * 80u + path];
        float phase0 = 2.0f * pi * 50000000.0f * delay;
        float delta = -2.0f * pi * (100000000.0f / 511.0f) * delay;
        phase_re[path] = cosf(phase0);
        phase_im[path] = sinf(phase0);
        step_re[path] = cosf(delta);
        step_im[path] = sinf(delta);
    }
    for (point = 0u; point < 512u; ++point) {
        float sum_re = 0.0f, sum_im = 0.0f;
        for (path = 0u; path < 80u; ++path) {
            uint32_t index = selected * 80u + path;
            float re = h[2u * index];
            float im = h[2u * index + 1u];
            float next_re;
            sum_re += re * phase_re[path] - im * phase_im[path];
            sum_im += re * phase_im[path] + im * phase_re[path];
            next_re = phase_re[path] * step_re[path] -
                      phase_im[path] * step_im[path];
            phase_im[path] = phase_re[path] * step_im[path] +
                             phase_im[path] * step_re[path];
            phase_re[path] = next_re;
        }
        response_db[point] = 10.0f * log10f(sum_re * sum_re +
                                            sum_im * sum_im + 1.0e-20f);
        if (response_db[point] < min_db) min_db = response_db[point];
        if (response_db[point] > max_db) max_db = response_db[point];
    }
    if (max_db - min_db < 1.0f) max_db = min_db + 1.0f;
    for (point = 1u; point < 512u; ++point) {
        int32_t x0 = 50 + (int32_t)((point - 1u) * 565u / 511u);
        int32_t x1 = 50 + (int32_t)(point * 565u / 511u);
        int32_t y0 = 425 - (int32_t)((response_db[point - 1u] - min_db) *
                                     330.0f / (max_db - min_db));
        int32_t y1 = 425 - (int32_t)((response_db[point] - min_db) *
                                     330.0f / (max_db - min_db));
        sw_line(x0, y0, x1, y1, 0x07ffu);
    }
    draw_text(46, 434, "200 MHZ", 0xcfffu);
    draw_text(294, 434, "250", 0xcfffu);
    draw_text(550, 434, "300 MHZ", 0xcfffu);
    draw_realtime_header();
}

static void render_page_five(void)
{
    const float *input = (const float *)(uintptr_t)PS_BUFFER;
    const float *output = (const float *)(uintptr_t)PL_BUFFER;
    uint32_t point;
    uint32_t length = ps_length < 512u ? ps_length : 512u;
    float input_peak = 0.0f;
    float output_peak = 0.0f;
    float input_scale;
    float output_scale;
    fill_rect(0, 0, 639, 479, 0x0841u);
    draw_ui_header(5u, "PL 卷积输入与复数输出");
    graph_panel(12, 56, 627, 245, "2ASK 输入：归一化幅度，横轴采样点 n");
    graph_panel(12, 258, 627, 466, "PL 输出：归一化幅度；Re 青 / Im 黄；横轴 n");
    if (length < 2u) {
        draw_ui_text(166, 220, "没有输入波形", 0xf800u);
        return;
    }
    for (point = 0u; point < length; ++point) {
        float magnitude = input[2u * point] < 0.0f ?
                          -input[2u * point] : input[2u * point];
        if (magnitude > input_peak) input_peak = magnitude;
        if (pl_length >= length) {
            float re = output[2u * point] < 0.0f ?
                       -output[2u * point] : output[2u * point];
            float im = output[2u * point + 1u] < 0.0f ?
                       -output[2u * point + 1u] : output[2u * point + 1u];
            if (re > output_peak) output_peak = re;
            if (im > output_peak) output_peak = im;
        }
    }
    if (input_peak < 1.0e-12f) input_peak = 1.0f;
    if (output_peak < 1.0e-12f) output_peak = 1.0f;
    input_scale = 72.0f / input_peak;
    output_scale = 78.0f / output_peak;
    for (point = 1u; point < length; ++point) {
        uint32_t denominator = length - 1u;
        int32_t x0 = 50 + (int32_t)((point - 1u) * 565u / denominator);
        int32_t x1 = 50 + (int32_t)(point * 565u / denominator);
        int32_t yi0 = 150 - (int32_t)(input[2u * (point - 1u)] * input_scale);
        int32_t yi1 = 150 - (int32_t)(input[2u * point] * input_scale);
        int32_t yr0 = 360 - (int32_t)(output[2u * (point - 1u)] * output_scale);
        int32_t yr1 = 360 - (int32_t)(output[2u * point] * output_scale);
        int32_t yq0 = 360 - (int32_t)(output[2u * (point - 1u) + 1u] * output_scale);
        int32_t yq1 = 360 - (int32_t)(output[2u * point + 1u] * output_scale);
        sw_line(x0, yi0, x1, yi1, 0xffe0u);
        if (pl_length >= length) {
            sw_line(x0, yr0, x1, yr1, 0x07ffu);
            sw_line(x0, yq0, x1, yq1, 0xffe0u);
        }
    }
    draw_ui_text(412, 32, pl_length >= length ?
              "卷积完成" : "卷积运行中", pl_length >= length ?
              0x07e0u : 0xffe0u);
    draw_ui_text(345, 440, "KEY3 重新运行  ", 0xcfffu);
    draw_ui_text(478, 440,
                 pl_reference_mismatches == 0u ? "自检通过" : "自检失败",
                 pl_reference_mismatches == 0u ? 0x07e0u : 0xf800u);
}

static void __attribute__((unused)) render_page_six(void)
{
    const float *output = (const float *)(uintptr_t)PL_BUFFER;
    const int32_t *reference =
        (const int32_t *)(uintptr_t)PS_CONV_BUFFER;
    uint32_t symbol;
    uint32_t correct = 0u;
    char value[12];
    fill_rect(0, 0, 639, 479, 0x0841u);
    fill_rect(0, 0, 639, 43, 0x020fu);
    draw_text(16, 14, "PL CONVOLUTION SELF CHECK", 0xffffu);
    graph_panel(12, 58, 627, 420, "64 PL VS Q20 MODEL SAMPLE POINTS");
    sw_line(50, 235, 615, 235, 0xffffu);
    if (pl_length < 512u) {
        draw_text(160, 220, "PRESS KEY3 TO GENERATE LIVE DATA", 0xffe0u);
        return;
    }
    for (symbol = 0u; symbol < 64u; ++symbol) {
        uint32_t sample = symbol * 8u + 4u;
        float decision = output[2u * sample];
        int32_t actual_re = (int32_t)(decision * 1048576.0f);
        int32_t actual_im =
            (int32_t)(output[2u * sample + 1u] * 1048576.0f);
        int32_t error_re = actual_re - reference[2u * sample];
        int32_t error_im = actual_im - reference[2u * sample + 1u];
        uint32_t magnitude_re =
            (uint32_t)(error_re < 0 ? -error_re : error_re);
        uint32_t magnitude_im =
            (uint32_t)(error_im < 0 ? -error_im : error_im);
        uint32_t magnitude = magnitude_re > magnitude_im ?
                             magnitude_re : magnitude_im;
        int32_t x = 50 + (int32_t)(symbol * 565u / 63u);
        int32_t y = 235 - (int32_t)(decision * 205.0f);
        uint16_t color = magnitude <= 1u ? 0x07e0u : 0xf800u;
        if (color == 0x07e0u) ++correct;
        fill_rect((uint32_t)(x - 2), (uint32_t)(y - 2),
                  (uint32_t)(x + 2), (uint32_t)(y + 2), color);
    }
    draw_text(24, 438, "MATCH", 0xcfffu);
    u32_text(correct, value);
    draw_text(112, 438, value, correct == 64u ? 0x07e0u : 0xffe0u);
    draw_text(190, 438, "ALL ERR", 0xcfffu);
    u32_text(pl_reference_mismatches, value);
    draw_text(270, 438, value,
              pl_reference_mismatches == 0u ? 0x07e0u : 0xf800u);
    draw_text(350, 438, "MAX LSB", 0xcfffu);
    u32_text(pl_reference_max_error_lsb, value);
    draw_text(438, 438, value,
              pl_reference_max_error_lsb <= 1u ? 0x07e0u : 0xf800u);
}

static void __attribute__((unused)) render_page_seven(void)
{
    char value[12];
    uint32_t bar;
    fill_rect(0, 0, 639, 479, 0x0841u);
    fill_rect(0, 0, 639, 43, 0x020fu);
    draw_text(16, 14, "SCENARIO CONTROL AND PERFORMANCE", 0xffffu);
    draw_text(390, 44, "MODEL ACTIVITY", 0xcfffu);
    fill_rect(390, 58, 617, 65, 0x1082u);
    draw_text(28, 76, "ADC SAMPLES", 0xcfffu);
    u32_text(adc[5], value);
    draw_text(210, 76, value, 0xffffu);
    draw_text(28, 108, "PL OUTPUTS", 0xcfffu);
    u32_text(accel[10], value);
    draw_text(210, 108, value, 0xffffu);
    draw_text(28, 140, "DAC ERRORS", 0xcfffu);
    u32_text(dac_errors, value);
    draw_text(210, 140, value, dac_errors ? 0xf800u : 0x07e0u);
    draw_text(28, 172, "MODEL CYCLES", 0xcfffu);
    u32_text(model[13], value);
    draw_text(210, 172, value, 0xffffu);
    draw_text(28, 220, "DIGITAL THROUGHPUT 100 MSPS", 0x07e0u);
    draw_text(28, 252, "ANALOG CLOSED LOOP 4 KSPS", 0x07ffu);
    draw_text(28, 284, "CIR NMSE TARGET BELOW -100 DB", 0xffe0u);
    draw_text(350, 252, "DATASET", 0xcfffu);
    u32_text(model_dataset_generation, value);
    draw_text(445, 252, value, 0xffffu);
    draw_text(350, 280, "ACTIVE RX TX", 0xcfffu);
    u32_text((uint32_t)active_model_config.receiver_track_type, value);
    draw_text(490, 280, value, 0x07e0u);
    u32_text((uint32_t)active_model_config.transmitter_track_type, value);
    draw_text(540, 280, value, 0x07ffu);
    draw_text(28, 316, "KEY0 NEXT KEY1 PREV KEY2 SCENARIO", 0xffffu);
    draw_text(28, 340, "KEY3 RUN ONCE  SELECTED", 0xffffu);
    draw_text(310, 340,
              selected_scenario == CHANNEL_SCENARIO_ALL ? "ALL FOUR" :
              channel_scenarios[selected_scenario].name, 0xffe0u);
    bar = accel[9] > 600u ? 0u : 560u - accel[9];
    fill_rect(40, 370, 599, 400, 0x2104u);
    if (bar != 0u)
        fill_rect(40, 370, 39u + bar, 400, 0x07e0u);
    draw_text(42, 410, "LOW STALL COUNT IS BETTER", 0xcfffu);
    if (scenario_suite_active || scenario_suite_pending ||
        arm_model_job_state == ARM_MODEL_QUEUED ||
        arm_model_job_state == ARM_MODEL_RUNNING) {
        draw_text(390, 76, "MODEL RUNNING", 0xffe0u);
    } else {
        uint32_t scenario;
        for (scenario = 0u; scenario < CHANNEL_SCENARIOS; ++scenario) {
            char hash_text[9];
            uint32_t y = 76u + scenario * 30u;
            draw_text(350, y, channel_scenarios[scenario].name,
                      scenario_result_state[scenario] == ARM_MODEL_DONE ?
                      0x07e0u : 0x7befu);
            hex32_text(scenario_result_hash[scenario], hash_text);
            draw_text(500, y, hash_text, 0xcfffu);
        }
    }
}

static const char *trajectory_name(int32_t type)
{
    static const char *const names[5] = {
        "STATIC", "LINEAR", "CIRCLE", "SEMICIRCLE", "MARKOV"
    };
    return type >= 0 && type <= 4 ? names[type] : "INVALID";
}

static void draw_trajectory_preview(uint32_t type, uint16_t color)
{
    uint32_t i;
    fill_rect(360, 92, 615, 326, 0x1082u);
    sw_line(380, 292, 594, 292, 0x39e7u);
    sw_line(380, 112, 380, 292, 0x39e7u);
    if (type == 0u) {
        fill_rect(482, 198, 490, 206, color);
    } else if (type == 1u) {
        sw_line(398, 270, 580, 132, color);
    } else if (type == 2u) {
        static const int16_t px[13] =
            {490, 532, 563, 574, 563, 532, 490, 448, 417, 406, 417, 448, 490};
        static const int16_t py[13] =
            {126, 136, 164, 202, 240, 268, 278, 268, 240, 202, 164, 136, 126};
        for (i = 1u; i < 13u; ++i)
            sw_line(px[i - 1u], py[i - 1u], px[i], py[i], color);
    } else if (type == 3u) {
        static const int16_t px[7] = {406, 417, 448, 490, 532, 563, 574};
        static const int16_t py[7] = {202, 164, 136, 126, 136, 164, 202};
        for (i = 1u; i < 7u; ++i)
            sw_line(px[i - 1u], py[i - 1u], px[i], py[i], color);
    } else {
        static const int16_t px[7] = {398, 430, 458, 487, 520, 548, 580};
        static const int16_t py[7] = {266, 220, 242, 174, 202, 146, 124};
        for (i = 1u; i < 7u; ++i)
            sw_line(px[i - 1u], py[i - 1u], px[i], py[i], color);
    }
    draw_text(394, 304, "TX TRAJECTORY PREVIEW", 0xcfffu);
}

static void render_page_nine(void)
{
    char value[12];
    uint32_t field;
    static const char *const labels[10] = {
        "接收轨迹", "发射轨迹", "仿真时长", "模型采样率",
        "接收速度", "发射速度", "载波频率",
        "运行新模型", "恢复默认参数", "返回总览"
    };
    fill_rect(0, 0, 639, 479, 0x0841u);
    draw_ui_header(6u, "模型参数设置 / 修改后重新生成 H/D");
    draw_ui_text(18, 54, "KEY0/1 选择  KEY2 减少  KEY3 增加/确认", 0x7fffu);
    for (field = 0u; field < 10u; ++field) {
        uint32_t y = 82u + field * 32u;
        uint16_t color = field == trajectory_edit_field ? 0xffe0u : 0xcfffu;
        if (field == trajectory_edit_field)
            fill_rect(18, y - 4u, 338, y + 23u, 0x2104u);
        draw_ui_text(26, y, labels[field], color);
        if (field == 0u)
            draw_text(178, y,
                      trajectory_name(arm_model_config.receiver_track_type),
                      0xffffu);
        else if (field == 1u)
            draw_text(178, y,
                      trajectory_name(arm_model_config.transmitter_track_type),
                      0xffffu);
        else if (field >= 2u && field <= 5u) {
            uint32_t number = field == 2u ?
                (uint32_t)arm_model_config.track_length : field == 3u ?
                (uint32_t)arm_model_config.sample_rate : field == 4u ?
                (uint32_t)arm_model_config.receiver_speed :
                (uint32_t)arm_model_config.transmitter_speed;
            u32_text(number, value);
            draw_text(194, y, value, 0xffffu);
            if (field == 2u) draw_text(246, y, "s", 0x7befu);
            if (field == 3u) draw_text(246, y, "Hz", 0x7befu);
            if (field == 4u || field == 5u)
                draw_text(246, y, "m/s", 0x7befu);
        } else if (field == 6u) {
            u32_text((uint32_t)arm_model_config.carrier_frequency_hz /
                     1000000u, value);
            draw_text(194, y, value, 0xffffu);
            draw_text(246, y, "MHz", 0x7befu);
        }
    }
    draw_trajectory_preview(
        (uint32_t)arm_model_config.transmitter_track_type, 0x07ffu);
    draw_ui_text(365, 348, "轨迹点", 0xcfffu);
    u32_text((uint32_t)arm_model_config.track_length *
             (uint32_t)arm_model_config.sample_rate + 1u, value);
    draw_text(450, 348, value, 0xffffu);
    draw_ui_text(365, 378, "有效 H/D 快照", 0xcfffu);
    u32_text((uint32_t)arm_model_config.track_length *
             (uint32_t)arm_model_config.sample_rate, value);
    draw_text(500, 378, value, 0xffffu);
    draw_ui_text(365, 410, "CIR 使用板端实时生成数据", 0x07e0u);
    draw_ui_text(365, 426, "初始簇数固定为 20", 0x7befu);
    draw_ui_text(365, 446, trajectory_config_dirty ?
              "参数待应用" : "参数已应用",
              trajectory_config_dirty ? 0xffe0u : 0x07e0u);
    fill_rect(390, 462, 617, 469, 0x1082u);
}

static void change_trajectory_parameter(int32_t direction)
{
    if (trajectory_edit_field == 0u) {
        arm_model_config.receiver_track_type =
            (arm_model_config.receiver_track_type + direction + 5) % 5;
        trajectory_config_dirty = 1u;
    } else if (trajectory_edit_field == 1u) {
        arm_model_config.transmitter_track_type =
            (arm_model_config.transmitter_track_type + direction + 5) % 5;
        trajectory_config_dirty = 1u;
    } else if (trajectory_edit_field == 2u) {
        int32_t next = arm_model_config.track_length + direction;
        if (next >= 1 && next * arm_model_config.sample_rate <= 40) {
            arm_model_config.track_length = next;
            trajectory_config_dirty = 1u;
        }
    } else if (trajectory_edit_field == 3u) {
        int32_t next = arm_model_config.sample_rate + direction;
        if (next >= 1 && next <= 4 &&
            next * arm_model_config.track_length <= 40) {
            arm_model_config.sample_rate = next;
            trajectory_config_dirty = 1u;
        }
    } else if (trajectory_edit_field == 4u) {
        int32_t next = arm_model_config.receiver_speed + direction;
        if (next >= 0 && next <= 100) {
            arm_model_config.receiver_speed = next;
            trajectory_config_dirty = 1u;
        }
    } else if (trajectory_edit_field == 5u) {
        int32_t next = arm_model_config.transmitter_speed + direction;
        if (next >= 0 && next <= 100) {
            arm_model_config.transmitter_speed = next;
            trajectory_config_dirty = 1u;
        }
    } else if (trajectory_edit_field == 6u) {
        int32_t step = direction * 25000000;
        int32_t next = arm_model_config.carrier_frequency_hz + step;
        if (next >= 50000000 && next <= 2000000000) {
            arm_model_config.carrier_frequency_hz = next;
            trajectory_config_dirty = 1u;
        }
    }
}

static void __attribute__((unused)) render_page_eight(void)
{
    char value[16];
    char hash_text[9];
    uint16_t pass_color = (pc_compare_flags & 1u) ? 0x07e0u : 0xf800u;
    fill_rect(0, 0, 639, 479, 0x0841u);
    fill_rect(0, 0, 639, 43, 0x020fu);
    draw_text(16, 14, "PC REFERENCE VS LIVE PL RESULT", 0xffffu);
    if ((pc_compare_flags & 2u) == 0u) {
        draw_text(110, 220, "RUN PC COMPARISON TOOL", 0xffe0u);
        return;
    }
    draw_text(32, 76, "H NMSE MILLIDB", 0xcfffu);
    s32_text(pc_h_nmse_mdb, value);
    draw_text(300, 76, value, pass_color);
    draw_text(32, 124, "CONV NMSE MILLIDB", 0xcfffu);
    s32_text(pc_conv_nmse_mdb, value);
    draw_text(300, 124, value, pass_color);
    draw_text(32, 172, "MAX D ERROR Q16 SAMPLE", 0xcfffu);
    u32_text(pc_delay_error_q16, value);
    draw_text(300, 172, value, pass_color);
    draw_text(32, 230, "PC CRC32", 0xcfffu);
    hex32_text(pc_reference_crc, hash_text);
    draw_text(300, 230, hash_text, 0xffffu);
    draw_text(32, 278, "BOARD CRC32", 0xcfffu);
    hex32_text(board_result_crc, hash_text);
    draw_text(300, 278, hash_text, 0xffffu);
    draw_text(32, 350, (pc_compare_flags & 1u) ?
              "NUMERICAL CONTRACT PASS" : "NUMERICAL CONTRACT FAIL",
              pass_color);
    draw_text(32, 410, "VALUES ARE RECEIVED FROM PC UDP CHECK", 0x07ffu);
}

static void render_current_page(void)
{
    framebuffer = (volatile uint16_t *)(uintptr_t)draw_fb_base;
    if (current_page == 0u)
        render_page_zero();
    else if (current_page == 1u)
        render_page_one();
    else if (current_page == 2u)
        render_page_two();
    else if (current_page == 3u)
        render_page_three();
    else if (current_page == 4u)
        render_page_four();
    else if (current_page == 5u)
        render_page_five();
    else
        render_page_nine();
    barrier();
    visible_fb_base = draw_fb_base;
    draw_fb_base = draw_fb_base == FB_BASE ? FB_ALT_BASE : FB_BASE;
    display[2] = visible_fb_base;
    display[1] = 1u;
    framebuffer = (volatile uint16_t *)(uintptr_t)visible_fb_base;
}

static int mdio_wait(void)
{
    uint32_t timeout = 1000000u;
    while ((read32(MAC_BASE + 0x10u) & 1u) != 0u)
        if (--timeout == 0u)
            return -1;
    return 0;
}

static uint16_t mdio_read(uint32_t reg)
{
    if (mdio_wait() != 0)
        return 0xffffu;
    write32(MAC_BASE + 0x10u,
            (PHY_ADDR << 11) | ((reg & 31u) << 6) | 0x11u);
    if (mdio_wait() != 0)
        return 0xffffu;
    return (uint16_t)read32(MAC_BASE + 0x14u);
}

static int mdio_write(uint32_t reg, uint16_t value)
{
    if (mdio_wait() != 0)
        return -1;
    write32(MAC_BASE + 0x14u, value);
    write32(MAC_BASE + 0x10u,
            (PHY_ADDR << 11) | ((reg & 31u) << 6) | 0x13u);
    return mdio_wait();
}

static int phy_extended_write(uint16_t reg, uint16_t value)
{
    return mdio_write(11u, reg | 0x8000u) != 0 ?
           -1 : mdio_write(12u, value);
}

static int gmac_init(void)
{
    uint32_t i, timeout = 10000000u, configuration;
    uint16_t phy_status = 0;

    write32(DMA_BASE, read32(DMA_BASE) | 1u);
    while ((read32(DMA_BASE) & 1u) && --timeout != 0u) {}
    if (timeout == 0u)
        return -1;
    write32(MAC_BASE + 0x40u,
            board_mac[4] | ((uint32_t)board_mac[5] << 8));
    write32(MAC_BASE + 0x44u,
            board_mac[0] | ((uint32_t)board_mac[1] << 8) |
            ((uint32_t)board_mac[2] << 16) |
            ((uint32_t)board_mac[3] << 24));
    write32(MAC_BASE + 0x04u, 0u);
    for (i = 0; i < DESC_COUNT; ++i) {
        rx_desc[i].address = RX_BUFFER_BASE + i * BUFFER_SIZE;
        rx_desc[i].next = RX_DESC_BASE +
            ((i + 1u) % DESC_COUNT) * sizeof(struct dma_desc);
        rx_desc[i].control = RX_CHAIN | 1600u;
        rx_desc[i].status = DMA_OWN;
        tx_desc[i].address = TX_BUFFER_BASE + i * BUFFER_SIZE;
        tx_desc[i].next = TX_DESC_BASE +
            ((i + 1u) % DESC_COUNT) * sizeof(struct dma_desc);
        tx_desc[i].control = 0u;
        tx_desc[i].status = TX_CHAIN;
    }
    barrier();
    write32(DMA_BASE + 0x0cu, RX_DESC_BASE);
    write32(DMA_BASE + 0x10u, TX_DESC_BASE);
    write32(DMA_BASE, (1u << 16) | (3u << 14) | (8u << 8));
    write32(DMA_BASE + 0x18u, (1u << 20) | (1u << 21));
    if (phy_extended_write(0x105u, 0x3333u) != 0 ||
        phy_extended_write(0x104u, 0xe3f0u) != 0)
        return -2;
    timeout = 300000000u;
    while (timeout-- != 0u)
        if ((mdio_read(1u) & 4u) != 0u) {
            phy_status = mdio_read(31u);
            break;
        }
    if ((phy_status & 0x70u) == 0u)
        return -3;
    configuration = (1u << 21) | (1u << 13);
    if (!(phy_status & (1u << 6))) configuration |= 1u << 15;
    if (phy_status & (1u << 5)) configuration |= 1u << 14;
    if (phy_status & (1u << 3)) configuration |= 1u << 11;
    write32(MAC_BASE, configuration | (1u << 3) | (1u << 2));
    write32(DMA_BASE + 0x18u,
            read32(DMA_BASE + 0x18u) | (1u << 13) | (1u << 1));
    write32(DMA_BASE + 0x08u, 0xffffffffu);
    return 0;
}

static int gmac_send(const uint8_t *frame, uint32_t length)
{
    volatile struct dma_desc *descriptor = &tx_desc[tx_index];
    uint8_t *buffer = (uint8_t *)(uintptr_t)descriptor->address;
    uint32_t timeout = 10000000u;
    while ((descriptor->status & DMA_OWN) && --timeout != 0u) {}
    if (timeout == 0u || length > BUFFER_SIZE)
        return -1;
    copy_bytes(buffer, frame, length);
    while (length < 60u)
        buffer[length++] = 0;
    descriptor->control = length & 0x1fffu;
    barrier();
    descriptor->status = DMA_OWN | TX_CHAIN | TX_FIRST | TX_LAST;
    barrier();
    write32(DMA_BASE + 0x04u, 0xffffffffu);
    tx_index = (tx_index + 1u) % DESC_COUNT;
    return 0;
}

static void swap_mac(uint8_t *frame)
{
    uint32_t i;
    for (i = 0; i < 6u; ++i) {
        frame[i] = frame[6u + i];
        frame[6u + i] = board_mac[i];
    }
}

static void process_arp(uint8_t *frame, uint32_t length)
{
    uint8_t *arp = frame + 14u;
    uint32_t i;
    if (length < 42u || get_be16(arp + 6u) != 1u ||
        get_be32(arp + 24u) != BOARD_IP)
        return;
    swap_mac(frame);
    put_be16(arp + 6u, 2u);
    copy_bytes(arp + 18u, arp + 8u, 6u);
    put_be32(arp + 24u, get_be32(arp + 14u));
    for (i = 0; i < 6u; ++i)
        arp[8u + i] = board_mac[i];
    put_be32(arp + 14u, BOARD_IP);
    (void)gmac_send(frame, 42u);
}

static int send_udp(const uint8_t *request, const uint8_t *payload,
                    uint32_t payload_length)
{
    uint8_t frame[14u + 20u + 8u + BULK_HEADER_BYTES +
                  BULK_PAYLOAD_BYTES];
    const uint8_t *request_ip = request + 14u;
    const uint8_t *request_udp = request_ip + 20u;
    uint8_t *ip = frame + 14u;
    uint8_t *udp = ip + 20u;
    uint32_t total = 14u + 20u + 8u + payload_length;
    uint32_t i;
    if (payload_length > BULK_HEADER_BYTES + BULK_PAYLOAD_BYTES)
        return -1;
    for (i = 0; i < 6u; ++i) {
        frame[i] = request[6u + i];
        frame[6u + i] = board_mac[i];
    }
    put_be16(frame + 12u, 0x0800u);
    ip[0] = 0x45u; ip[1] = 0;
    put_be16(ip + 2u, 20u + 8u + payload_length);
    put_be16(ip + 4u, (uint16_t)session_id);
    put_be16(ip + 6u, 0x4000u);
    ip[8] = 64; ip[9] = 17;
    put_be16(ip + 10u, 0);
    put_be32(ip + 12u, BOARD_IP);
    put_be32(ip + 16u, get_be32(request_ip + 12u));
    put_be16(ip + 10u, checksum(ip, 20u));
    put_be16(udp, UDP_PORT);
    put_be16(udp + 2u, get_be16(request_udp));
    put_be16(udp + 4u, 8u + payload_length);
    put_be16(udp + 6u, 0u);
    copy_bytes(udp + 8u, payload, payload_length);
    return gmac_send(frame, total);
}

static void bulk_header(uint8_t *header, uint16_t type, uint32_t session,
                        uint16_t sequence, uint16_t total_packets,
                        uint32_t offset, uint16_t length,
                        const uint8_t *payload)
{
    put_le32(header, BULK_MAGIC);
    put_le16(header + 4u, BULK_VERSION);
    put_le16(header + 6u, type);
    put_le16(header + 8u, 0u);
    put_le16(header + 10u, BULK_HEADER_BYTES);
    put_le32(header + 12u, session);
    put_le16(header + 16u, sequence);
    put_le16(header + 18u, total_packets);
    put_le32(header + 20u, offset);
    put_le16(header + 24u, length);
    put_le16(header + 26u, 0u);
    put_le32(header + 28u, crc32(payload, length));
}

static void send_bulk(const uint8_t *request, uint16_t type,
                      const uint8_t *source, uint32_t bytes)
{
    uint8_t packet[BULK_HEADER_BYTES + BULK_PAYLOAD_BYTES];
    uint32_t session = session_id++;
    uint16_t total = (uint16_t)((bytes + BULK_PAYLOAD_BYTES - 1u) /
                                BULK_PAYLOAD_BYTES);
    uint16_t seq;
    if (total == 0u)
        total = 1u;
    for (seq = 0; seq < total; ++seq) {
        uint32_t offset = (uint32_t)seq * BULK_PAYLOAD_BYTES;
        uint32_t remain = bytes > offset ? bytes - offset : 0u;
        uint16_t chunk = (uint16_t)(remain > BULK_PAYLOAD_BYTES ?
                                    BULK_PAYLOAD_BYTES : remain);
        copy_bytes(packet + BULK_HEADER_BYTES, source + offset, chunk);
        bulk_header(packet, type, session, seq, total, offset, chunk,
                    packet + BULK_HEADER_BYTES);
        (void)send_udp(request, packet, BULK_HEADER_BYTES + chunk);
    }
}

static int parse_hd_frame_snapshot(const uint8_t *payload, uint32_t length,
                                   uint32_t *snapshot)
{
    uint32_t position = 12u; /* strlen("GET_HD_FRAME") */
    uint32_t value = 0u;
    uint32_t digits = 0u;
    while (position < length &&
           (payload[position] == ' ' || payload[position] == '=' ||
            payload[position] == ':'))
        ++position;
    while (position < length && payload[position] >= '0' &&
           payload[position] <= '9') {
        value = value * 10u + (uint32_t)(payload[position] - '0');
        ++position;
        ++digits;
    }
    while (position < length &&
           (payload[position] == ' ' || payload[position] == '\r' ||
            payload[position] == '\n' || payload[position] == '\0'))
        ++position;
    if (digits == 0u || position != length || value >=
        (snapshots > 1u ? snapshots - 1u : snapshots))
        return -1;
    *snapshot = value;
    return 0;
}

static uint32_t prepare_hd_frame(uint32_t snapshot)
{
    uint8_t *frame = (uint8_t *)(uintptr_t)REALTIME_FRAME_BUFFER;
    const float *h = (const float *)(uintptr_t)H_BUFFER;
    const float *d = (const float *)(uintptr_t)D_BUFFER;
    uint32_t path;
    uint32_t row = snapshot * paths;
    uint32_t frame_sequence = ++realtime_frame_sequence;

    put_le32(frame + 0u, REALTIME_FRAME_MAGIC);
    put_le16(frame + 4u, 1u);
    put_le16(frame + 6u, REALTIME_FRAME_HEADER_BYTES);
    put_le32(frame + 8u, frame_sequence);
    put_le16(frame + 12u, (uint16_t)snapshot);
    put_le16(frame + 14u, (uint16_t)paths);
    put_le32(frame + 16u,
             (uint32_t)(((uint64_t)snapshot * 1000000u) /
                        (uint32_t)arm_model_config.sample_rate));
    put_le32(frame + 20u, arm_model_result_hash);
    put_le32(frame + 24u, (uint32_t)channel_data_source);
    put_le32(frame + 28u, snapshots > 1u ? snapshots - 1u : snapshots);
    for (path = 0u; path < paths; ++path) {
        uint32_t destination = REALTIME_FRAME_HEADER_BYTES +
                               path * REALTIME_FRAME_ENTRY_BYTES;
        uint32_t source = row + path;
        put_le32(frame + destination + 0u,
                 float_word(h[2u * source]));
        put_le32(frame + destination + 4u,
                 float_word(h[2u * source + 1u]));
        put_le32(frame + destination + 8u,
                 float_word(d[source]));
    }
    return REALTIME_FRAME_HEADER_BYTES +
           paths * REALTIME_FRAME_ENTRY_BYTES;
}

static uint32_t append_text(uint8_t *destination, uint32_t position,
                            const char *text)
{
    while (*text != '\0')
        destination[position++] = (uint8_t)*text++;
    return position;
}

static uint32_t append_decimal(uint8_t *destination, uint32_t position,
                               uint32_t value)
{
    uint8_t digits[10];
    uint32_t count = 0u;
    do {
        digits[count++] = (uint8_t)('0' + value % 10u);
        value /= 10u;
    } while (value != 0u);
    while (count != 0u)
        destination[position++] = digits[--count];
    return position;
}

static void send_meta(const uint8_t *request)
{
    uint8_t packet[256];
    uint8_t *text = packet + BULK_HEADER_BYTES;
    uint32_t n = 0u;
    n = append_text(text, n, "snapshots=");
    n = append_decimal(text, n, snapshots);
    n = append_text(text, n, " paths=");
    n = append_decimal(text, n, paths);
    n = append_text(text, n, " row_stride=80 mode=de1soc_hw source=");
    if (channel_data_source == CHANNEL_MODEL_SOURCE_REFERENCE_PLAYBACK)
        n = append_text(text, n,
                        "reference_playback model_generated=0 ");
    else
        n = append_text(text, n, "board_model model_generated=1 ");
    n = append_text(text, n,
                    "sample_rate=100000000 analog_rate=4000 "
                    "delay_depth=1024 model_time_rate=");
    n = append_decimal(text, n, (uint32_t)arm_model_config.sample_rate);
    bulk_header(packet, 1u, session_id++, 0u, 1u, 0u, n,
                packet + BULK_HEADER_BYTES);
    (void)send_udp(request, packet, BULK_HEADER_BYTES + n);
}

static void send_realtime_status(const uint8_t *request)
{
    uint8_t text[256];
    uint32_t n = 0u;
    n = append_text(text, n, "active_frame=");
    n = append_decimal(text, n, snapshot_index);
    n = append_text(text, n, " total_frames=");
    n = append_decimal(text, n, realtime_frames);
    n = append_text(text, n, " interval_samples=");
    n = append_decimal(text, n, samples_per_snapshot);
    n = append_text(text, n, " model_rate_hz=");
    n = append_decimal(text, n, (uint32_t)arm_model_config.sample_rate);
    n = append_text(text, n, " vga_refreshes=");
    n = append_decimal(text, n, vga_realtime_refreshes);
    n = append_text(text, n, " vga_scan_frames=");
    n = append_decimal(text, n, display[7]);
    n = append_text(text, n, " current_page=");
    n = append_decimal(text, n, current_page);
    n = append_text(text, n, " model_state=");
    n = append_decimal(text, n, arm_model_job_state);
    n = append_text(text, n, " dataset_generation=");
    n = append_decimal(text, n, model_dataset_generation);
    n = append_text(text, n, " playback=frozen");
    (void)send_udp(request, text, n);
}

static void send_pipeline_status(const uint8_t *request)
{
    uint8_t text[320];
    uint32_t n = 0u;
    struct de1soc_model_pipeline_stats stats;
    de1soc_model_get_pl_pipeline_stats(&stats);
    n = append_text(text, n, "core_id=");
    n = append_decimal(text, n, stats.core_id);
    n = append_text(text, n, " filter_attempts=");
    n = append_decimal(text, n, stats.filter_attempts);
    n = append_text(text, n, " filter_completions=");
    n = append_decimal(text, n, stats.filter_completions);
    n = append_text(text, n, " altitude_attempts=");
    n = append_decimal(text, n, stats.altitude_attempts);
    n = append_text(text, n, " altitude_completions=");
    n = append_decimal(text, n, stats.altitude_completions);
    n = append_text(text, n, " failures=");
    n = append_decimal(text, n, stats.failures);
    n = append_text(text, n, " last_status=");
    n = append_decimal(text, n, stats.last_status);
    n = append_text(text, n, " last_cycles=");
    n = append_decimal(text, n, stats.last_cycles);
    n = append_text(text, n, " last_outputs=");
    n = append_decimal(text, n, stats.last_outputs);
    (void)send_udp(request, text, n);
}

static void send_error(const uint8_t *request, const char *message)
{
    uint8_t packet[192];
    uint16_t n = (uint16_t)string_length(message);
    copy_bytes(packet + BULK_HEADER_BYTES, (const uint8_t *)message, n);
    bulk_header(packet, 0xeeeeu, session_id++, 0u, 1u, 0u, n,
                packet + BULK_HEADER_BYTES);
    (void)send_udp(request, packet, BULK_HEADER_BYTES + n);
}

static void process_control(const uint8_t *request, const uint8_t *payload,
                            uint32_t length)
{
    uint8_t response[56];
    uint16_t version, command, sequence, payload_bytes;
    uint32_t expected_crc;
    if (length < 16u || payload[0] != 'U' || payload[1] != 'A' ||
        payload[2] != 'V' || payload[3] != 'C') {
        send_error(request, "BAD_CONTROL_HEADER");
        return;
    }
    version = get_le16(payload + 4u);
    command = get_le16(payload + 6u);
    sequence = get_le16(payload + 8u);
    payload_bytes = get_le16(payload + 10u);
    expected_crc = get_le32(payload + 12u);
    if (version != 1u || payload_bytes + 16u != length ||
        crc32(payload + 16u, payload_bytes) != expected_crc) {
        send_error(request, "BAD_CONTROL_CRC");
        return;
    }
    if (command == 1u && payload_bytes >= 4u) {
        simulation_running = payload[16u] ? 1u : 0u;
        simulation_mode = payload[17u] ? 1u : 0u;
        if (get_le16(payload + 18u) != 0u)
            samples_per_snapshot = get_le16(payload + 18u);
        waveform_cursor = 0u;
        output_cursor = 0u;
        samples_in_snapshot = 0u;
        snapshot_index = 0u;
        if (!simulation_mode && (samples_per_snapshot & 7u) != 0u)
            samples_per_snapshot = 512u;
        accel[13] = samples_per_snapshot;
        accel[14] = realtime_frames != 0u ? realtime_frames : 1u;
        accel[1] = (simulation_running ? 1u : 0u) |
                   (simulation_mode ? 2u : 0u) |
                   (simulation_running ? 4u : 0u);
        if (!simulation_running) {
            accel[19] = 2u;
        } else if (!simulation_mode) {
            if (waveform_length == 0u) {
                send_error(request, "NO_WAVEFORM");
                simulation_running = 0u;
                accel[1] = 0u;
                return;
            }
            pl_length = 0u;
            start_digital_segment();
        }
    } else if (command == 2u && payload_bytes >= 8u) {
        uint8_t snapshot = payload[16u];
        uint8_t path = payload[17u];
        uint16_t delay = get_le16(payload + 18u);
        int32_t re;
        int32_t im;
        if (payload_bytes >= 12u) {
            re = (int32_t)get_le32(payload + 20u);
            im = (int32_t)get_le32(payload + 24u);
        } else {
            re = (int32_t)(int16_t)get_le16(payload + 20u) << 5;
            im = (int32_t)(int16_t)get_le16(payload + 22u) << 5;
        }
        if (snapshot >= CHANNEL_GOLDEN_SNAPSHOTS ||
            path >= 80u || delay >= 1024u) {
            send_error(request, "BAD_COEFFICIENT");
            return;
        }
        accel[3] = ((uint32_t)snapshot << 9) | path;
        accel[4] = delay;
        accel[5] = (uint32_t)re & 0x1fffffu;
        accel[26] = (uint32_t)im & 0x1fffffu;
    } else if (command == 3u) {
        prime_snapshot_sequencer();
    } else if (command == 4u && payload_bytes >= 6u) {
        uint32_t offset = get_le32(payload + 16u);
        uint16_t count = get_le16(payload + 20u);
        uint32_t bytes = (uint32_t)count * 2u;
        if (offset + count > 65536u || bytes + 6u > payload_bytes) {
            send_error(request, "BAD_WAVE_RANGE");
            return;
        }
        {
            uint32_t sample;
            float *ps = (float *)(uintptr_t)PS_BUFFER;
            for (sample = 0u; sample < count; ++sample) {
                int32_t value =
                    (int32_t)(int16_t)get_le16(payload + 22u + sample * 2u)
                    << 5;
                packed_q20_input_set(offset + sample, value);
                ps[2u * (offset + sample)] = (float)value / 1048576.0f;
                ps[2u * (offset + sample) + 1u] = 0.0f;
            }
        }
        if (offset == 0u)
            waveform_length = 0u;
        if (waveform_length < offset + count)
            waveform_length = offset + count;
    } else if (command == 5u && payload_bytes >= 1u) {
        current_page = payload[16u] % UI_PAGE_COUNT;
        render_current_page();
    } else if (command == 7u && payload_bytes >= 6u) {
        model[4] = payload[16u];
        model[5] = get_le32(payload + 18u);
    } else if (command == 8u && payload_bytes >= 5u) {
        model[7] = payload[16u] & 15u;
        model[8] = get_le32(payload + 17u);
    } else if (command == 9u && payload_bytes >= 2u) {
        model[6] = ((uint32_t)payload[17u] << 8) | payload[16u];
        model[1] = 1u;
    } else if (command == 10u && payload_bytes >= 6u) {
        model[9] = ((uint32_t)(payload[16u] & 1u) << 6) |
                   (payload[17u] & 63u);
        model[10] = get_le32(payload + 18u);
    } else if (command == 11u && payload_bytes >= 3u) {
        uint8_t channel = payload[16u];
        uint16_t code = get_le16(payload + 17u);
        if (channel > 1u) {
            send_error(request, "BAD_DAC_CHANNEL");
            return;
        }
        if (!dac_online) {
            if (ltc2607_init() != 0) {
                ++dac_errors;
                send_error(request, "DAC_INIT_FAILED");
                return;
            }
            dac_online = 1u;
        }
        if (ltc2607_write(channel, code) != 0) {
            dac_online = 0u;
            ++dac_errors;
            send_error(request, "DAC_WRITE_FAILED");
            return;
        }
    } else if (command == 12u) {
        adc_capture_write = 0u;
        adc_capture_count = 0u;
    } else if (command == 13u) {
        struct channel_model_config requested = arm_model_config;
        if (arm_model_job_state == ARM_MODEL_QUEUED ||
            arm_model_job_state == ARM_MODEL_RUNNING) {
            send_error(request, "MODEL_BUSY");
            return;
        }
        if (payload_bytes >= 36u) {
            requested.receiver_track_type =
                (int32_t)get_le32(payload + 16u);
            requested.track_length =
                (int32_t)get_le32(payload + 20u);
            requested.sample_rate =
                (int32_t)get_le32(payload + 24u);
            requested.receiver_speed =
                (int32_t)get_le32(payload + 28u);
            requested.transmitter_speed =
                (int32_t)get_le32(payload + 32u);
            requested.transmitter_track_type =
                (int32_t)get_le32(payload + 36u);
            requested.output_paths =
                (int32_t)get_le32(payload + 40u);
            requested.initial_clusters =
                (int32_t)get_le32(payload + 44u);
            requested.carrier_frequency_hz =
                (int32_t)get_le32(payload + 48u);
        }
        if (!valid_realtime_model_config(&requested)) {
            send_error(request, "BAD_MODEL_CONFIG");
            return;
        }
        arm_model_config = requested;
        arm_model_job_state = ARM_MODEL_QUEUED;
    } else if (command == 14u && payload_bytes >= 24u) {
        pc_h_nmse_mdb = (int32_t)get_le32(payload + 16u);
        pc_conv_nmse_mdb = (int32_t)get_le32(payload + 20u);
        pc_delay_error_q16 = get_le32(payload + 24u);
        pc_reference_crc = get_le32(payload + 28u);
        board_result_crc = get_le32(payload + 32u);
        pc_compare_flags = get_le32(payload + 36u) | 2u;
    } else if (command == 15u && payload_bytes >= 6u) {
        uint32_t offset = get_le32(payload + 16u);
        uint16_t count = get_le16(payload + 20u);
        uint32_t bytes = (uint32_t)count * 4u;
        uint32_t sample;
        float *ps = (float *)(uintptr_t)PS_BUFFER;
        if (offset + count > 65536u || bytes + 6u > payload_bytes) {
            send_error(request, "BAD_Q20_WAVE_RANGE");
            return;
        }
        for (sample = 0u; sample < count; ++sample) {
            int32_t value =
                (int32_t)get_le32(payload + 22u + sample * 4u);
            if (value > 1048575) value = 1048575;
            if (value < -1048576) value = -1048576;
            packed_q20_input_set(offset + sample, value);
            ps[2u * (offset + sample)] = (float)value / 1048576.0f;
            ps[2u * (offset + sample) + 1u] = 0.0f;
        }
        if (offset == 0u)
            waveform_length = 0u;
        if (waveform_length < offset + count)
            waveform_length = offset + count;
    } else if (command == 16u && payload_bytes >= 2u) {
        uint32_t requested = get_le16(payload + 16u);
        if (requested >= realtime_frames) {
            send_error(request, "BAD_SNAPSHOT");
            return;
        }
        snapshot_index = requested;
        rendered_cir_snapshot = 0xffffffffu;
        rendered_vga_snapshot = snapshot_index;
        ++realtime_frame_sequence;
        ++vga_realtime_refreshes;
        if (current_page <= 4u)
            render_current_page();
    } else if (command != 6u) {
        send_error(request, "UNKNOWN_CONTROL");
        ++command_errors;
        return;
    }
    response[0] = 'U'; response[1] = 'A';
    response[2] = 'V'; response[3] = 'R';
    put_le16(response + 4u, 1u);
    put_le16(response + 6u, command);
    put_le16(response + 8u, sequence);
    put_le16(response + 10u, 40u);
    put_le32(response + 12u, 0u);
    put_le32(response + 16u, accel[2]);
    put_le32(response + 20u, accel[8]);
    put_le32(response + 24u, adc[3]);
    put_le32(response + 28u, dac_errors);
    put_le32(response + 32u, model[1]);
    put_le32(response + 36u, model[13]);
    put_le32(response + 40u,
             adc_capture_count < ADC_CAPTURE_WORDS ?
             adc_capture_count : ADC_CAPTURE_WORDS);
    put_le32(response + 44u, accel[20]);
    put_le32(response + 48u, accel[11]);
    put_le32(response + 52u, accel[12]);
    put_le32(response + 12u, crc32(response + 16u, 40u));
    (void)send_udp(request, response, sizeof(response));
}

static void process_udp(uint8_t *frame, uint32_t length)
{
    uint8_t *ip = frame + 14u;
    uint32_t ihl;
    uint8_t *udp;
    uint8_t *payload;
    uint32_t payload_length;
    if (length < 42u || ip[9] != 17u || get_be32(ip + 16u) != BOARD_IP)
        return;
    ihl = (ip[0] & 15u) * 4u;
    udp = ip + ihl;
    if (get_be16(udp + 2u) != UDP_PORT || get_be16(udp + 4u) < 8u)
        return;
    payload = udp + 8u;
    payload_length = get_be16(udp + 4u) - 8u;
    if (starts_with(payload, payload_length, "PING") ||
        starts_with(payload, payload_length, "ECHO")) {
        (void)send_udp(frame, payload, payload_length);
    } else if (starts_with(payload, payload_length, "GET_META")) {
        send_meta(frame);
    } else if (starts_with(payload, payload_length, "GET_HD_FRAME")) {
        uint32_t requested_snapshot;
        if (parse_hd_frame_snapshot(payload, payload_length,
                                    &requested_snapshot) != 0) {
            send_error(frame, "BAD_HD_FRAME");
        } else {
            uint32_t frame_bytes = prepare_hd_frame(requested_snapshot);
            send_bulk(frame, 8u,
                      (const uint8_t *)(uintptr_t)REALTIME_FRAME_BUFFER,
                      frame_bytes);
        }
    } else if (starts_with(payload, payload_length, "GET_H")) {
        send_bulk(frame, 2u, (const uint8_t *)(uintptr_t)H_BUFFER,
                  snapshots * paths * 8u);
    } else if (starts_with(payload, payload_length, "GET_D")) {
        send_bulk(frame, 3u, (const uint8_t *)(uintptr_t)D_BUFFER,
                  snapshots * paths * 4u);
    } else if (starts_with(payload, payload_length, "GET_PS_CONV")) {
        send_bulk(frame, 4u, (const uint8_t *)(uintptr_t)PS_BUFFER,
                  ps_length * 8u);
    } else if (starts_with(payload, payload_length, "GET_PL_CONV")) {
        send_bulk(frame, 5u, (const uint8_t *)(uintptr_t)PL_BUFFER,
                  pl_length * 8u);
    } else if (starts_with(payload, payload_length, "GET_CLUSTER_SCENE")) {
        send_bulk(frame, 6u, (const uint8_t *)(uintptr_t)CLUSTER_BUFFER,
                  cluster_length);
    } else if (starts_with(payload, payload_length, "GET_ADC_SAMPLES")) {
        uint32_t capture_words = prepare_adc_snapshot();
        send_bulk(frame, 7u,
                   (const uint8_t *)(uintptr_t)ADC_SNAPSHOT_BUFFER,
                   capture_words * 4u);
    } else if (starts_with(payload, payload_length, "GET_MODEL_PROFILE")) {
        send_bulk(frame, 9u,
                  (const uint8_t *)(uintptr_t)MODEL_PROFILE_BUFFER,
                  MODEL_PROFILE_BYTES);
    } else if (starts_with(payload, payload_length, "GET_FRAMEBUFFER")) {
        /* Network-only video capture path.  Read the exact RGB565 buffer
         * currently scanned by VGA without halting Cortex-A9 or touching
         * JTAG.  During a model job the progress hook updates this same
         * visible buffer in place, so successive requests are genuine live
         * operation frames rather than reconstructed UI images. */
        uint32_t capture_base = visible_fb_base;
        send_bulk(frame, 10u,
                  (const uint8_t *)(uintptr_t)capture_base,
                  FB_WIDTH * FB_HEIGHT * sizeof(uint16_t));
    } else if (starts_with(payload, payload_length, "RUN_ARM_MODEL")) {
        static const uint8_t queued[] = "MODEL_QUEUED";
        static const uint8_t busy[] = "MODEL_BUSY";
        if (arm_model_job_state == ARM_MODEL_QUEUED ||
            arm_model_job_state == ARM_MODEL_RUNNING) {
            (void)send_udp(frame, busy, sizeof(busy) - 1u);
        } else {
            arm_model_job_state = ARM_MODEL_QUEUED;
            (void)send_udp(frame, queued, sizeof(queued) - 1u);
        }
    } else if (starts_with(payload, payload_length, "GET_MODEL_STATUS")) {
        static const uint8_t idle[] = "MODEL_IDLE";
        static const uint8_t queued[] = "MODEL_QUEUED";
        static const uint8_t running[] = "MODEL_RUNNING";
        static const uint8_t done[] = "MODEL_DONE";
        static const uint8_t error[] = "MODEL_ERROR";
        const uint8_t *text = idle;
        uint32_t text_length = sizeof(idle) - 1u;
        if (arm_model_job_state == ARM_MODEL_QUEUED) {
            text = queued; text_length = sizeof(queued) - 1u;
        } else if (arm_model_job_state == ARM_MODEL_RUNNING) {
            text = running; text_length = sizeof(running) - 1u;
        } else if (arm_model_job_state == ARM_MODEL_DONE) {
            text = done; text_length = sizeof(done) - 1u;
        } else if ((arm_model_job_state & ARM_MODEL_ERROR) != 0u) {
            text = error; text_length = sizeof(error) - 1u;
        }
        (void)send_udp(frame, text, text_length);
    } else if (starts_with(payload, payload_length,
                           "GET_REALTIME_STATUS")) {
        send_realtime_status(frame);
    } else if (starts_with(payload, payload_length,
                           "GET_PIPELINE_STATUS")) {
        send_pipeline_status(frame);
    } else if (payload_length >= 4u && payload[0] == 'U' &&
               payload[1] == 'A' && payload[2] == 'V' &&
               payload[3] == 'C') {
        process_control(frame, payload, payload_length);
    } else {
        send_error(frame, "UNKNOWN_CMD");
        ++command_errors;
    }
}

static void process_ipv4(uint8_t *frame, uint32_t length)
{
    uint8_t *ip = frame + 14u;
    uint8_t *icmp;
    uint32_t ip_length;
    uint32_t icmp_length;
    uint32_t source_ip;
    if (length < 34u || get_be32(ip + 16u) != BOARD_IP)
        return;
    if (ip[9] == 17u) {
        process_udp(frame, length);
        return;
    }
    if (ip[9] != 1u)
        return;
    ip_length = (ip[0] & 15u) * 4u;
    icmp = ip + ip_length;
    icmp_length = get_be16(ip + 2u) - ip_length;
    if (icmp_length < 8u || icmp[0] != 8u)
        return;
    swap_mac(frame);
    source_ip = get_be32(ip + 12u);
    put_be32(ip + 12u, BOARD_IP);
    put_be32(ip + 16u, source_ip);
    put_be16(ip + 10u, 0u);
    put_be16(ip + 10u, checksum(ip, ip_length));
    icmp[0] = 0u;
    put_be16(icmp + 2u, 0u);
    put_be16(icmp + 2u, checksum(icmp, icmp_length));
    (void)gmac_send(frame, 14u + get_be16(ip + 2u));
}

static void network_poll(void)
{
    volatile struct dma_desc *descriptor = &rx_desc[rx_index];
    uint32_t status = descriptor->status;
    if ((status & DMA_OWN) == 0u) {
        uint32_t length = (status >> 16) & 0x3fffu;
        uint8_t *frame = (uint8_t *)(uintptr_t)descriptor->address;
        if (!(status & RX_ERROR) &&
            (status & (RX_FIRST | RX_LAST)) == (RX_FIRST | RX_LAST) &&
            length >= 14u) {
            uint16_t type = get_be16(frame + 12u);
            if (type == 0x0806u)
                process_arp(frame, length);
            else if (type == 0x0800u)
                process_ipv4(frame, length);
        } else {
            ++packet_errors;
        }
        barrier();
        descriptor->status = DMA_OWN;
        barrier();
        rx_index = (rx_index + 1u) % DESC_COUNT;
        write32(DMA_BASE + 0x08u, 0xffffffffu);
    }
}

static uint16_t q20_to_dac(int32_t value)
{
    int32_t code = 32768 + (value >> 5);
    if (code < 3277) code = 3277;
    if (code > 58982) code = 58982;
    return (uint16_t)code;
}

void stage1_main(void)
{
    uint32_t phase = 0;
    uint32_t last_buttons = 15u;
    uint32_t button_candidate = 15u;
    uint32_t button_stable_count = 0u;
    uint32_t heartbeat_divider = 0u;
    uint32_t heartbeat = 0u;
    static const uint16_t sine32[32] = {
        32768, 39160, 45307, 50972, 55938, 60013, 63041, 64905,
        65535, 64905, 63041, 60013, 55938, 50972, 45307, 39160,
        32768, 26376, 20229, 14564, 9598, 5523, 2495, 631,
        0, 631, 2495, 5523, 9598, 14564, 20229, 26376
    };

    if (display[0] != 0x44324431u || adc[0] != 0x41447932u ||
        accel[0] != 0x55415631u || accel[25] != 0x52444231u ||
        model[0] != 0x4d4f4431u)
        for (;;) {}

    runtime_mailbox[0] = 0x55415643u; /* "UAVC" */
    /*
     * Publish liveness before probing optional external hardware.  A missing
     * LTC2607 must not make the JTAG loader misdiagnose a dead runtime.
     */
    runtime_mailbox[1] = 1u;
    runtime_mailbox[2] = 0u;
    runtime_mailbox[3] = BOARD_IP;
    runtime_mailbox[8] = 0u;
    runtime_mailbox[9] = 0u;
    runtime_mailbox[10] = 0u;
    runtime_mailbox[11] = 0u;
    runtime_mailbox[12] = 0u;
    runtime_mailbox[13] = 0u;
    runtime_mailbox[14] = 0u;
    runtime_mailbox[15] = 0u;
    runtime_mailbox[16] = 0u;
    initialize_reference_playback_buffers();
    prepare_demo_waveform();
    current_page = 0u;
    render_current_page();
    adc[1] = (1u << 16) | (1u << 12) | (1u << 3) | 1u;
    adc[2] = 25000u; /* 200 MHz / 8 kconversions/s */
    simulation_running = 1u;
    simulation_mode = 1u;
    accel[1] = 3u;

    if (ltc2607_init() == 0 &&
        ltc2607_write(0u, 32768u) == 0 &&
        ltc2607_write(1u, 32768u) == 0) {
        dac_online = 1u;
    } else {
        dac_online = 0u;
        ++dac_errors;
    }
    (void)gmac_init();

    for (;;) {
        uint32_t sample_word;
        uint32_t output_word;
        uint32_t buttons;
        network_poll();
        if (runtime_mailbox[8] == JTAG_COMMAND_MAGIC) {
            uint32_t command = runtime_mailbox[9];
            uint32_t argument = runtime_mailbox[10];
            runtime_mailbox[8] = 0u;
            barrier();
            if (command == JTAG_RENDER_PAGE) {
                current_page = argument % UI_PAGE_COUNT;
                render_current_page();
                runtime_mailbox[11] = current_page;
            } else if (command == JTAG_RUN_ARM_MODEL &&
                       arm_model_job_state != ARM_MODEL_QUEUED &&
                       arm_model_job_state != ARM_MODEL_RUNNING) {
                arm_model_dual_requested = 0u;
                arm_model_job_state = ARM_MODEL_QUEUED;
                runtime_mailbox[11] = arm_model_job_state;
            } else if (command == JTAG_RUN_DUAL_MODEL &&
                       arm_model_job_state != ARM_MODEL_QUEUED &&
                       arm_model_job_state != ARM_MODEL_RUNNING) {
                arm_model_dual_requested = 1u;
                arm_model_job_state = ARM_MODEL_QUEUED;
                runtime_mailbox[11] = arm_model_job_state;
            } else if (command == JTAG_RUN_DUAL_REVERSE_MODEL &&
                       arm_model_job_state != ARM_MODEL_QUEUED &&
                       arm_model_job_state != ARM_MODEL_RUNNING) {
                arm_model_dual_requested = 3u;
                arm_model_job_state = ARM_MODEL_QUEUED;
                runtime_mailbox[11] = arm_model_job_state;
            } else if (command == JTAG_RUN_SCENARIO_SUITE &&
                       arm_model_job_state != ARM_MODEL_QUEUED &&
                       arm_model_job_state != ARM_MODEL_RUNNING) {
                selected_scenario = argument <= CHANNEL_SCENARIO_ALL ?
                                    argument : CHANNEL_SCENARIO_ALL;
                scenario_suite_pending = 1u;
                arm_model_job_state = ARM_MODEL_QUEUED;
                runtime_mailbox[11] = arm_model_job_state;
            } else if (command == JTAG_RUN_DUAL_PIPELINE_MODEL &&
                       arm_model_job_state != ARM_MODEL_QUEUED &&
                       arm_model_job_state != ARM_MODEL_RUNNING) {
                arm_model_dual_requested = 5u;
                arm_model_job_state = ARM_MODEL_QUEUED;
                runtime_mailbox[11] = arm_model_job_state;
            } else if (command == JTAG_RUN_DUAL_PIPELINE_REVERSE_MODEL &&
                       arm_model_job_state != ARM_MODEL_QUEUED &&
                       arm_model_job_state != ARM_MODEL_RUNNING) {
                arm_model_dual_requested = 7u;
                arm_model_job_state = ARM_MODEL_QUEUED;
                runtime_mailbox[11] = arm_model_job_state;
            } else {
                runtime_mailbox[11] = 0xffffffffu;
            }
            barrier();
            runtime_mailbox[8] = JTAG_COMMAND_ACK;
        }
        if (++heartbeat_divider == 1024u) {
            heartbeat_divider = 0u;
            runtime_mailbox[1] = ++heartbeat;
            runtime_mailbox[2] =
                (simulation_running & 1u) |
                ((simulation_mode & 1u) << 1) |
                ((dac_errors & 0x3ffu) << 8) |
                ((packet_errors & 0x3ffu) << 18);
            runtime_mailbox[3] = adc[5];
            runtime_mailbox[4] = accel[2];
            runtime_mailbox[5] = display[7];
            runtime_mailbox[6] = model[2];
            runtime_mailbox[7] = BOARD_IP;
            /* snapshot_index is deliberately not copied from the PL sample
             * sequencer.  A generated experiment is immutable and pages 0--4
             * browse it explicitly with KEY2/KEY3.  This also prevents ADC
             * activity or a short convolution job from changing the CIR that
             * the user is inspecting. */
        }

        if (arm_model_job_state == ARM_MODEL_QUEUED) {
            if (scenario_suite_pending) {
                scenario_suite_pending = 0u;
                run_selected_scenario_suite();
                if (current_page == 7u)
                    render_current_page();
            } else {
                run_arm_model_job();
            }
        }

        sample_word = adc[4];
        if (!(sample_word & 0x80000000u)) {
            uint32_t channel = (sample_word >> 12) & 7u;
            uint16_t sample = sample_word & 0xfffu;
            volatile uint32_t *capture =
                (volatile uint32_t *)(uintptr_t)ADC_CAPTURE_BUFFER;
            capture[adc_capture_write] =
                (adc_capture_count << 16) | (sample_word & 0xffffu);
            adc_capture_write =
                (adc_capture_write + 1u) & (ADC_CAPTURE_WORDS - 1u);
            ++adc_capture_count;
            if (channel == 0u) {
                /*
                 * Leave DAC-A under explicit command control while the
                 * simulation is stopped.  This is required for real board
                 * offset/gain calibration and low/high-code loopback tests.
                 */
                if (simulation_running && simulation_mode) {
                    if (dac_online &&
                        ltc2607_write(0u, sine32[phase & 31u]) != 0) {
                        dac_online = 0u;
                        ++dac_errors;
                    }
                    ++phase;
                }
                if (current_page == 0u)
                    plot_scope_sample(0u, sample);
            } else {
                if (current_page == 0u)
                    plot_scope_sample(1u, sample);
            }
            if (current_page == 0u &&
                ++status_sample_divider >= 2048u) {
                status_sample_divider = 0u;
                render_status_panel();
            }
        }

        if (accel[2] & (1u << 4)) {
            output_word = accel[7];
            if (!(output_word & 0x80000000u)) {
                if (simulation_mode) {
                    if (dac_online && ltc2607_write(1u,
                        q20_to_dac((int32_t)(output_word << 11) >> 11)) != 0) {
                        dac_online = 0u;
                        ++dac_errors;
                    }
                }
            }
        }

        if (simulation_running && !simulation_mode &&
            (accel[19] & 2u)) {
            float *pl = (float *)(uintptr_t)PL_BUFFER;
            uint32_t segment_end =
                waveform_cursor + digital_segment_length;
            for (output_cursor = waveform_cursor;
                 output_cursor < segment_end; ++output_cursor) {
                pl[2u * output_cursor] =
                    (float)packed_q20_output_get(output_cursor, 0u) /
                    1048576.0f;
                pl[2u * output_cursor + 1u] =
                    (float)packed_q20_output_get(output_cursor, 1u) /
                    1048576.0f;
            }
            waveform_cursor = segment_end;
            simulation_running = 0u;
            pl_length = waveform_length;
            accel[1] = 0u;
            build_q20_convolution_reference();
            {
                const int32_t *reference =
                    (const int32_t *)(uintptr_t)PS_CONV_BUFFER;
                uint32_t sample;
                pl_reference_mismatches = 0u;
                pl_reference_max_error_lsb = 0u;
                for (sample = 0u; sample < pl_length; ++sample) {
                    int32_t actual_re =
                        (int32_t)(pl[2u * sample] * 1048576.0f);
                    int32_t actual_im =
                        (int32_t)(pl[2u * sample + 1u] * 1048576.0f);
                    int32_t error_re = actual_re - reference[2u * sample];
                    int32_t error_im = actual_im - reference[2u * sample + 1u];
                    uint32_t magnitude_re =
                        (uint32_t)(error_re < 0 ? -error_re : error_re);
                    uint32_t magnitude_im =
                        (uint32_t)(error_im < 0 ? -error_im : error_im);
                    uint32_t magnitude = magnitude_re > magnitude_im ?
                                         magnitude_re : magnitude_im;
                    if (magnitude > pl_reference_max_error_lsb)
                        pl_reference_max_error_lsb = magnitude;
                    if (magnitude > 1u)
                        ++pl_reference_mismatches;
                }
            }
            if (current_page == 5u)
                render_current_page();
        }

        buttons = (display[1] >> 1) & 15u;
        if (buttons != button_candidate) {
            button_candidate = buttons;
            button_stable_count = 0u;
        } else if (button_stable_count < 2049u) {
            ++button_stable_count;
        }
        /* Accept one transition only after 2048 identical samples.  This
         * prevents KEY contact bounce/noise from walking across pages and
         * silently restoring or editing a model configuration. */
        if (button_stable_count == 2048u && buttons != last_buttons) {
            uint32_t pressed = last_buttons & ~buttons;
            if (current_page == UI_PARAMETER_PAGE) {
                if (pressed & 1u) {
                    trajectory_edit_field = trajectory_edit_field == 0u ?
                                            9u : trajectory_edit_field - 1u;
                    render_current_page();
                }
                if (pressed & 2u) {
                    trajectory_edit_field =
                        (trajectory_edit_field + 1u) % 10u;
                    render_current_page();
                }
                if ((pressed & 4u) && trajectory_edit_field <= 6u &&
                    arm_model_job_state != ARM_MODEL_RUNNING) {
                    change_trajectory_parameter(-1);
                    render_current_page();
                }
                if ((pressed & 8u) &&
                    arm_model_job_state != ARM_MODEL_RUNNING) {
                    if (trajectory_edit_field <= 6u) {
                        change_trajectory_parameter(1);
                        render_current_page();
                    } else if (trajectory_edit_field == 7u &&
                               arm_model_job_state != ARM_MODEL_QUEUED) {
                        phase = 0u;
                        scenario_suite_pending = 0u;
                        arm_model_job_state = ARM_MODEL_QUEUED;
                        render_current_page();
                    } else if (trajectory_edit_field == 8u) {
                        arm_model_config.receiver_track_type = 3;
                        arm_model_config.track_length = 20;
                        arm_model_config.sample_rate = 2;
                        arm_model_config.receiver_speed = 1;
                        arm_model_config.transmitter_speed = 5;
                        arm_model_config.transmitter_track_type = 4;
                        arm_model_config.output_paths = 80;
                        arm_model_config.initial_clusters = 20;
                        arm_model_config.carrier_frequency_hz = 250000000;
                        trajectory_config_dirty = 1u;
                        render_current_page();
                    } else if (trajectory_edit_field == 9u) {
                        current_page = 0u;
                        render_current_page();
                    }
                }
            } else {
                if (pressed & 1u) {
                    current_page = (current_page + 1u) % UI_PAGE_COUNT;
                    render_current_page();
                }
                if (pressed & 2u) {
                    current_page = current_page == 0u ?
                                   UI_PAGE_COUNT - 1u : current_page - 1u;
                    render_current_page();
                }
                if (current_page == 0u || current_page == 2u ||
                    current_page == 4u) {
                    if (pressed & 4u) {
                        select_frozen_snapshot(-1);
                        render_current_page();
                    }
                    if (pressed & 8u) {
                        select_frozen_snapshot(1);
                        render_current_page();
                    }
                } else if (current_page == 5u) {
                    if ((pressed & 8u) && !simulation_running &&
                        arm_model_job_state != ARM_MODEL_RUNNING) {
                        start_demo_convolution();
                        render_current_page();
                    }
                }
            }
            last_buttons = buttons;
            ++button_stable_count;
        }
    }
}
