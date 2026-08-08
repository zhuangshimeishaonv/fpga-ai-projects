
/******************************************************************************
* Copyright (C) 2023 Advanced Micro Devices, Inc. All Rights Reserved.
* SPDX-License-Identifier: MIT
******************************************************************************/
/*
 * helloworld.c: simple test application
 *
 * This application configures UART 16550 to baud rate 9600.
 * PS7 UART (Zynq) is not initialized by this application, since
 * bootrom/bsp configures it to baud rate 115200
 *
 * ------------------------------------------------
 * | UART TYPE   BAUD RATE                        |
 * ------------------------------------------------
 *   uartns550   9600
 *   uartlite    Configurable only in HW design
 *   ps7_uart    115200 (configured by bootrom/bsp)
 */
 

#include <stdio.h>
#include <stdlib.h>
#include <math.h>
#include <time.h>
#include <string.h>
#include "platform.h"
#include "sleep.h"
#include "channel_convolution.h"
#include "pl_channel_convolution.h"
#include "eth_bulk.h"
#include "xparameters.h"
#include "xil_printf.h"
#include "xaxidma.h"
#include "xuartps_hw.h"
#include "channel_model_port.h"
void de1soc_model_progress_hook(void);
int de1soc_model_pl_exp_filter(const float *input, int rows, int cols,
                               float correlation_distance,
                               float grid_distance, float *output);
int de1soc_model_pl_corr_altitudes(const float *low, const float *high,
                                    int rows, int cols, int layers,
                                    float *output);
#define EXP 2.71828
#define _CRT_SECURE_NO_WARNINGS 1
#define DMA_DEV_ID		XPAR_AXIDMA_0_DEVICE_ID
#if defined(XPAR_AXIDMA_1_DEVICE_ID)
#define PL_DMA_DEV_ID XPAR_AXIDMA_1_DEVICE_ID
#elif defined(XPAR_AXI_DMA_CONV_DEVICE_ID)
#define PL_DMA_DEV_ID XPAR_AXI_DMA_CONV_DEVICE_ID
#elif defined(XPAR_AXI_DMA_CONV_0_DEVICE_ID)
#define PL_DMA_DEV_ID XPAR_AXI_DMA_CONV_0_DEVICE_ID
#endif
#define XAXIDMA_RESET_TIMEOUT   500
#define MAX_PKT_LEN 1600 //一次突发传输的数据个数

#define pi 3.141592653589793

#define MAX_CLUSTERS 20  //Nc0
#define ADD_CLUSTERS 200  //新簇的预分配 消失的簇数量不减
#define CLUSTER_RAYS 10// n[k] = (int)(1/ Nc0 / sum_weightT * para.NumRay); Nc0=20  para.NumRay=200  sum_weightT=1
#define TOTAL_CLUSTERS (MAX_CLUSTERS + ADD_CLUSTERS)
#define OUTPUT_NORMAL_CLUSTERS 39
#define CLUSTER_SCENE_MAX_SNAPSHOTS 40
#define CLUSTER_SCENE_MAX_RECORDS (CLUSTER_SCENE_MAX_SNAPSHOTS * TOTAL_CLUSTERS * 2)
#define CLUSTER_SCENE_MAX_BYTES (sizeof(eth_cluster_scene_header_t) + \
    CLUSTER_SCENE_MAX_SNAPSHOTS * sizeof(eth_cluster_scene_snapshot_t) + \
    CLUSTER_SCENE_MAX_RECORDS * sizeof(eth_cluster_scene_record_t))
#define MAX_TIME 141//T_length
#define MAX_MT  1 //发射天线数量
#define MAX_MR  1
#define LSP_GRID_CELLS (200 * 200)
#define LSP_ALT_CELLS  (200 * 200 * 20)

    extern float randn_gen_number [1600000];
    int  randn_gen_count = 0;
     extern float rand_gen_number [160000];
    int  rand_gen_count = 0;
     extern float P1t [62];
     extern float randp[42];
    float sin_array[40][40];    // 存储所有 sin_val（fix32_30→float）
    float cos_array[40][40];    // 存储所有 cos_val（fix32_30→float）
    uint32_t delay_array[40][40];// 存储所有 delay_fix（原始 uint32_t）
    XAxiDma_Config *CfgPtr;//dma驱动句柄
    XAxiDma AxiDma;
#ifdef PL_DMA_DEV_ID
    XAxiDma_Config *PlCfgPtr;
    XAxiDma PlAxiDma;
#endif
static int wait_dma_reset_done(XAxiDma *dma, const char *name)
{
    int timeout = XAXIDMA_RESET_TIMEOUT;
    while (timeout > 0) {
        eth_bulk_poll();
        if (!XAxiDma_ResetIsDone(dma)) {
            timeout--;
            continue;
        }
        return XST_SUCCESS;
    }
    printf("ERROR: %s reset timeout\n", name);
    fflush(stdout);
    return XST_FAILURE;
}

static int wait_dma_idle(XAxiDma *dma, int direction, const char *name)
{
    int timeout = 10000000;
    while (XAxiDma_Busy(dma, direction)) {
        eth_bulk_poll();
        if (--timeout <= 0) {
            printf("ERROR: %s busy timeout dir=%d\n", name, direction);
            fflush(stdout);
            return XST_FAILURE;
        }
    }
    return XST_SUCCESS;
}

static void eth_poll_periodic(void)
{
    static unsigned int counter;
    counter++;
    if ((counter & 0x3fffu) == 0u) {
        eth_bulk_poll();
    }
}

static void chdbg(const char *msg)
{
    printf("CHDBG: %s\n", msg);
    fflush(stdout);
}

static int init_dma_checked(XAxiDma *dma, XAxiDma_Config *cfg, const char *name)
{
    int status;
    if (cfg == NULL) {
        printf("ERROR: %s config not found\n", name);
        fflush(stdout);
        return XST_FAILURE;
    }
    status = XAxiDma_CfgInitialize(dma, cfg);
    if (status != XST_SUCCESS) {
        printf("ERROR: %s CfgInitialize failed status=%d\n", name, status);
        fflush(stdout);
        return XST_FAILURE;
    }
    XAxiDma_Reset(dma);
    return wait_dma_reset_done(dma, name);
}
    typedef struct {
    	float real;
    	float image;
    } complex;
complex H_FPGA[MAX_TIME][220];//存储响应
complex H_FPGA_duct[MAX_TIME][220];//存储响应
complex H[MAX_TIME][220];//存储响应
static float g_D[MAX_TIME][220];
static uint8_t g_cluster_scene_payload[CLUSTER_SCENE_MAX_BYTES] __attribute__((aligned(4)));
static uint32_t g_cluster_scene_payload_len;
static int g_cluster_scene_snapshots;
static int g_cluster_scene_records;
static float g_cluster_centers_normal[TOTAL_CLUSTERS * 3];
static float g_cluster_centers_duct[TOTAL_CLUSTERS * 3];
typedef struct {
    int M_T;
    int nLayer;
    int M_R;
    float fc;
    int c;
    float lambda;
    int rand_seed;
    int randn_seed;
    float D_g;
    int square[2];
    int altitudes;
    int delet_altitude;
    // char r_track_type[10];
    int r_track_type;    
    float r_track_length;
    float r_speed;
    float r_accel;
    float r_samp_rate;
    float r_ini_pos[3];
    float r_ini_dir[3];
    // char t_track_type[10];
    int t_track_type;
    float t_track_length;
    float t_speed;
    float t_accel;
    float t_samp_rate;
    float t_ini_pos[3];
    float t_ini_dir[3];
    float t_distance;
    //float D_pr;
    float Corr_distance;
    float nu_A_T;
    float nu_E_T;
    float nu_A_R;
    float nu_E_R;
    float theta_v_R;
    float xi_v_R;
    float theta_v_T;
    float xi_v_T;
    float delta_tx;
    float delta_rx;
    float K_ricean_db_h_M;
    float K_ricean_db_l_M;
    float K_ricean_lin;
    float lambdaG;
    float lambdaR;
    float DS_miu_h;
    float DS_sigma_h;
    float DS_miu_l;
    float DS_sigma_l;
    float DS_r;
    float d_Rx_min;
    float d_Rx_mean;
    float d_Tx_min;
    float d_Tx_mean;
    float tau_tilder_mean;
    float tau_tilder_min;
    float mean_num_subpath;
    float mean_delay_subpath;
    float angular_variance_subpath;
    float A_Corr_distance;
    float T_Corr_distance;
    float T0;
    float Tend;
    float dT;
    float TimeLine[MAX_TIME];
    int T_length;
    float P_F;
    float v_F;
    float v_c;
    float v_R;
    float v_T;
    float Per_cluster_shadowing;
    float Polarization_Tx;
    float Polarization_Rx;
    float Polar_kappa;
    float Polar_kappa_linear;
    float (*FieldPatternTx)(float, float);
    float (*FieldPatternRx)(float, float);
    float Tx_Rot_x;
    float Tx_Rot_y;
    float Tx_Rot_z;
    float Rx_Rot_x;
    float Rx_Rot_y;
    float Rx_Rot_z;
    float Tsigmax;
    float Tsigmay;
    float Tsigmaz;
    float Rsigmax;
    float Rsigmay;
    float Rsigmaz;
    float sigmaxvar;
    float sigmayvar;
    float sigmazvar;
    float DS_l;
    float DS_h;
} Parameters;
typedef struct {
    int32_t cos_fix;
    int32_t sin_fix;
} sin_cos_64_t;  // 64位：[sin_fix(31:0)][cos_fix(31:0)]，CORDIC输出的格式
// 声明全局变量 para
Parameters para;

static int32_t val1[MAX_TIME*(MAX_CLUSTERS + ADD_CLUSTERS)*CLUSTER_RAYS];
static sin_cos_64_t val3[MAX_TIME*(MAX_CLUSTERS + ADD_CLUSTERS)*CLUSTER_RAYS];
float InitPhi[(MAX_CLUSTERS + ADD_CLUSTERS) * CLUSTER_RAYS];
float InitPhi_duct[(MAX_CLUSTERS + ADD_CLUSTERS) * CLUSTER_RAYS];
float new_InitPhi[MAX_TIME][(MAX_CLUSTERS + ADD_CLUSTERS) * CLUSTER_RAYS];
float new_InitPhi_duct[MAX_TIME][(MAX_CLUSTERS + ADD_CLUSTERS) * CLUSTER_RAYS];
float Pow_FPGA[MAX_TIME][(MAX_CLUSTERS + ADD_CLUSTERS)];
float Pow_FPGA_duct[MAX_TIME][(MAX_CLUSTERS + ADD_CLUSTERS)];
float p1[(MAX_CLUSTERS + ADD_CLUSTERS)];//簇功率
float p1_duct[(MAX_CLUSTERS + ADD_CLUSTERS)];//簇功率
float iniphi[(MAX_CLUSTERS + ADD_CLUSTERS)][10];
float iniphi_duct[(MAX_CLUSTERS + ADD_CLUSTERS)][10];
float P1[MAX_TIME][(MAX_CLUSTERS + ADD_CLUSTERS)];
float P1_duct[MAX_TIME][(MAX_CLUSTERS + ADD_CLUSTERS)];
static float exp_filter_weight_lut[17 * 17];
static float exp_filter_sum_a_lut[CHANNEL_MODEL_GRID_ROWS *
                                  CHANNEL_MODEL_GRID_COLS];
static int exp_filter_cached_rows;
static int exp_filter_cached_cols;
static int exp_filter_cached_corr_num = -1;
static float exp_filter_cached_corr_d;
static float exp_filter_cached_D_g;

/*
 * The original Vitis application was normally started once after reset, so
 * its BSS-backed work arrays began at zero.  The DE1-SoC service can submit
 * more than one model job without resetting the HPS; explicitly restore that
 * same initial condition before every job.
 */
static void reset_channel_model_working_state(void)
{
    exp_filter_cached_rows = 0;
    exp_filter_cached_cols = 0;
    exp_filter_cached_corr_num = -1;
    memset(H_FPGA, 0, sizeof(H_FPGA));
    memset(H_FPGA_duct, 0, sizeof(H_FPGA_duct));
    memset(H, 0, sizeof(H));
    memset(g_D, 0, sizeof(g_D));
    memset(InitPhi, 0, sizeof(InitPhi));
    memset(InitPhi_duct, 0, sizeof(InitPhi_duct));
    memset(new_InitPhi, 0, sizeof(new_InitPhi));
    memset(new_InitPhi_duct, 0, sizeof(new_InitPhi_duct));
    memset(Pow_FPGA, 0, sizeof(Pow_FPGA));
    memset(Pow_FPGA_duct, 0, sizeof(Pow_FPGA_duct));
    memset(p1, 0, sizeof(p1));
    memset(p1_duct, 0, sizeof(p1_duct));
    memset(iniphi, 0, sizeof(iniphi));
    memset(iniphi_duct, 0, sizeof(iniphi_duct));
    memset(P1, 0, sizeof(P1));
    memset(P1_duct, 0, sizeof(P1_duct));
}

static int cluster_scene_alive(const float *powers, int time_idx, int cluster_id)
{
    if (time_idx < 0 || time_idx >= MAX_TIME ||
        cluster_id < 0 || cluster_id >= TOTAL_CLUSTERS) {
        return 0;
    }
    if (cluster_id == 0) {
        return 1;
    }
    float power = powers[time_idx * TOTAL_CLUSTERS + cluster_id];
    return isfinite(power) && power > 0.0f;
}

static float cluster_scene_delay_at(const float *delay, int time_idx, int col)
{
    if (time_idx < 0 || time_idx >= MAX_TIME || col < 0 || col >= TOTAL_CLUSTERS) {
        return 0.0f;
    }
    float v = delay[time_idx * TOTAL_CLUSTERS + col];
    return (isfinite(v) && v > 0.0f && v < 1.0f) ? v : 0.0f;
}

/*
 * The original model stores the terminal position at the cluster birth
 * instant together with a fixed polar scatterer vector for every ray.
 * TravelLength3DSim() is subsequently called with v_c == 0, therefore the
 * scatterers are stationary in the global coordinate system.  Only the TX/RX
 * terminals move and clusters can be born or die.
 *
 * The old UI-only implementation estimated a centre from the *current*
 * TX/RX line and the path delay.  That made a stationary cluster appear to
 * drift every snapshot and was not a model quantity.  Export the midpoint of
 * the Tx-side and Rx-side ray centroids instead.  It is calculated solely
 * from the parameters captured at birth and is consequently invariant for a
 * cluster's complete lifetime.
 */
static void cluster_scene_fixed_center(const float *ini_t,
                                       const float *ini_r,
                                       const float *azimuth_t,
                                       const float *elevation_t,
                                       const float *radius_t,
                                       const float *azimuth_r,
                                       const float *elevation_r,
                                       const float *radius_r,
                                       int cluster_id,
                                       float *x,
                                       float *y,
                                       float *z)
{
    int ray;
    int valid_t = 0;
    int valid_r = 0;
    float tx = 0.0f, ty = 0.0f, tz = 0.0f;
    float rx = 0.0f, ry = 0.0f, rz = 0.0f;
    const int ray_base = cluster_id * CLUSTER_RAYS;
    const int pos_base = cluster_id * 3;

    for (ray = 0; ray < CLUSTER_RAYS; ++ray) {
        const int i = ray_base + ray;
        const float rt = radius_t[i];
        const float rr = radius_r[i];
        if (isfinite(rt) && rt > 0.0f && isfinite(azimuth_t[i]) &&
            isfinite(elevation_t[i])) {
            const float ce = cosf(elevation_t[i]);
            tx += ini_t[pos_base] + ce * cosf(azimuth_t[i]) * rt;
            ty += ini_t[pos_base + 1] + ce * sinf(azimuth_t[i]) * rt;
            tz += ini_t[pos_base + 2] + sinf(elevation_t[i]) * rt;
            ++valid_t;
        }
        if (isfinite(rr) && rr > 0.0f && isfinite(azimuth_r[i]) &&
            isfinite(elevation_r[i])) {
            const float ce = cosf(elevation_r[i]);
            rx += ini_r[pos_base] + ce * cosf(azimuth_r[i]) * rr;
            ry += ini_r[pos_base + 1] + ce * sinf(azimuth_r[i]) * rr;
            rz += ini_r[pos_base + 2] + sinf(elevation_r[i]) * rr;
            ++valid_r;
        }
    }
    if (valid_t > 0) {
        tx /= (float)valid_t; ty /= (float)valid_t; tz /= (float)valid_t;
    } else {
        tx = ini_t[pos_base]; ty = ini_t[pos_base + 1]; tz = ini_t[pos_base + 2];
    }
    if (valid_r > 0) {
        rx /= (float)valid_r; ry /= (float)valid_r; rz /= (float)valid_r;
    } else {
        rx = ini_r[pos_base]; ry = ini_r[pos_base + 1]; rz = ini_r[pos_base + 2];
    }
    *x = 0.5f * (tx + rx);
    *y = 0.5f * (ty + ry);
    *z = 0.5f * (tz + rz);
}

static void cluster_scene_add_record(eth_cluster_scene_record_t *records,
                                     int *record_count,
                                     int snapshot,
                                     int cluster_id,
                                     int kind,
                                     int state,
                                     int path_col,
                                     const float *centers,
                                     float power,
                                     float delay)
{
    if (*record_count >= CLUSTER_SCENE_MAX_RECORDS) {
        return;
    }
    eth_cluster_scene_record_t *rec = &records[*record_count];
    rec->snapshot = (uint16_t)snapshot;
    rec->cluster_id = (uint16_t)cluster_id;
    rec->kind = (uint16_t)kind;
    rec->state = (uint16_t)state;
    rec->path_col = (uint16_t)path_col;
    rec->reserved = 0u;

    rec->x = centers[cluster_id * 3];
    rec->y = centers[cluster_id * 3 + 1];
    rec->z = centers[cluster_id * 3 + 2];
    rec->power = isfinite(power) ? power : 0.0f;
    rec->delay = isfinite(delay) ? delay : 0.0f;
    *record_count += 1;
}

static void build_cluster_scene_payload(const float *t_track,
                                        const float *r_track,
                                        const float *sea_h,
                                        int time_points,
                                        int output_paths,
                                        const int *normal_total,
                                        const int *duct_total,
                                        const float *normal_power,
                                        const float *duct_power,
                                        const float *normal_delay,
                                        const float *duct_delay,
                                        const float *normal_centers,
                                        const float *duct_centers,
                                        float sample_rate_hz)
{
    int snapshots = time_points - 1;
    if (snapshots < 0) {
        snapshots = 0;
    }
    if (snapshots > CLUSTER_SCENE_MAX_SNAPSHOTS) {
        snapshots = CLUSTER_SCENE_MAX_SNAPSHOTS;
    }

    eth_cluster_scene_header_t *hdr = (eth_cluster_scene_header_t *)g_cluster_scene_payload;
    eth_cluster_scene_snapshot_t *snap =
        (eth_cluster_scene_snapshot_t *)(g_cluster_scene_payload + sizeof(eth_cluster_scene_header_t));
    eth_cluster_scene_record_t *records =
        (eth_cluster_scene_record_t *)(g_cluster_scene_payload + sizeof(eth_cluster_scene_header_t) +
                                       (uint32_t)snapshots * sizeof(eth_cluster_scene_snapshot_t));

    int record_count = 0;
    for (int t = 0; t < snapshots; ++t) {
        int normal_limit = normal_total[t];
        int duct_limit = duct_total[t];
        if (t > 0) {
            if (normal_total[t - 1] > normal_limit) normal_limit = normal_total[t - 1];
            if (duct_total[t - 1] > duct_limit) duct_limit = duct_total[t - 1];
        }
        if (normal_limit > TOTAL_CLUSTERS) normal_limit = TOTAL_CLUSTERS;
        if (duct_limit > TOTAL_CLUSTERS) duct_limit = TOTAL_CLUSTERS;
        if (normal_limit < 0) normal_limit = 0;
        if (duct_limit < 0) duct_limit = 0;

        int normal_alive_count = 0;
        int duct_alive_count = 0;
        int born_count = 0;
        int dead_count = 0;
        const int record_start = record_count;

        int normal_path_col = 0;
        for (int c = 0; c < normal_limit; ++c) {
            const int alive = cluster_scene_alive(normal_power, t, c);
            const int prev_alive = (t > 0) ? cluster_scene_alive(normal_power, t - 1, c) : 0;
            int state = 0;
            int point_time = t;
            float power = normal_power[t * TOTAL_CLUSTERS + c];
            int path_col = normal_path_col;
            float delay = cluster_scene_delay_at(normal_delay, t, c);
            if (alive) {
                state = (c == 0 || prev_alive) ? 2 : 1;
                normal_alive_count++;
                if (state == 1) born_count++;
            } else if (prev_alive) {
                state = 3;
                point_time = t - 1;
                power = normal_power[(t - 1) * TOTAL_CLUSTERS + c];
                delay = cluster_scene_delay_at(normal_delay, t - 1, c);
                dead_count++;
            }
            if (delay == 0.0f) {
                delay = cluster_scene_delay_at(normal_delay, point_time, path_col);
            }
            if (path_col >= OUTPUT_NORMAL_CLUSTERS) {
                path_col = OUTPUT_NORMAL_CLUSTERS - 1;
            }
            if (path_col >= output_paths) {
                path_col = output_paths - 1;
            }
            if (path_col < 0) {
                path_col = 0;
            }
            if (state != 0) {
                cluster_scene_add_record(records, &record_count, t, c, 1, state, path_col,
                                         normal_centers, power, delay);
            }
            if (alive) {
                normal_path_col++;
            }
        }

        int duct_path_col = OUTPUT_NORMAL_CLUSTERS;
        for (int c = 0; c < duct_limit; ++c) {
            const int alive = cluster_scene_alive(duct_power, t, c);
            const int prev_alive = (t > 0) ? cluster_scene_alive(duct_power, t - 1, c) : 0;
            int state = 0;
            int point_time = t;
            float power = duct_power[t * TOTAL_CLUSTERS + c];
            int path_col = duct_path_col;
            float delay = cluster_scene_delay_at(duct_delay, t, c);
            if (alive) {
                state = (c == 0 || prev_alive) ? 2 : 1;
                duct_alive_count++;
                if (state == 1) born_count++;
            } else if (prev_alive) {
                state = 3;
                point_time = t - 1;
                power = duct_power[(t - 1) * TOTAL_CLUSTERS + c];
                delay = cluster_scene_delay_at(duct_delay, t - 1, c);
                dead_count++;
            }
            if (delay == 0.0f) {
                delay = cluster_scene_delay_at(duct_delay, point_time, c);
            }
            if (path_col >= output_paths) {
                path_col = output_paths - 1;
            }
            if (path_col < 0) {
                path_col = 0;
            }
            if (state != 0) {
                cluster_scene_add_record(records, &record_count, t, c, 2, state, path_col,
                                         duct_centers, power, delay);
            }
            if (alive) {
                duct_path_col++;
            }
        }

        snap[t].snapshot = (uint16_t)t;
        snap[t].normal_count = (uint16_t)normal_alive_count;
        snap[t].duct_count = (uint16_t)duct_alive_count;
        snap[t].born_count = (uint16_t)born_count;
        snap[t].dead_count = (uint16_t)dead_count;
        snap[t].record_start = (uint16_t)record_start;
        snap[t].record_count = (uint16_t)(record_count - record_start);
        snap[t].reserved = 0u;
        snap[t].tx_x = t_track[t * 3];
        snap[t].tx_y = t_track[t * 3 + 1];
        snap[t].tx_z = t_track[t * 3 + 2];
        snap[t].rx_x = r_track[t * 3];
        snap[t].rx_y = r_track[t * 3 + 1];
        snap[t].rx_z = r_track[t * 3 + 2];
        snap[t].sea_h = sea_h[t];
        snap[t].time_s = (sample_rate_hz > 0.0f) ? ((float)t / sample_rate_hz) : (float)t;
    }

    hdr->magic = ETH_CLUSTER_SCENE_MAGIC;
    hdr->version = ETH_CLUSTER_SCENE_VERSION;
    hdr->header_bytes = (uint16_t)sizeof(eth_cluster_scene_header_t);
    hdr->snapshot_bytes = (uint16_t)sizeof(eth_cluster_scene_snapshot_t);
    hdr->record_bytes = (uint16_t)sizeof(eth_cluster_scene_record_t);
    hdr->snapshots = (uint16_t)snapshots;
    hdr->records = (uint16_t)record_count;
    hdr->flags = 1u; /* bit 0: records contain fixed global coordinates, metres */
    hdr->reserved = 0u;
    hdr->snapshot_offset = (uint32_t)sizeof(eth_cluster_scene_header_t);
    hdr->record_offset = (uint32_t)(sizeof(eth_cluster_scene_header_t) +
                                    (uint32_t)snapshots * sizeof(eth_cluster_scene_snapshot_t));
    hdr->total_bytes = hdr->record_offset +
        (uint32_t)record_count * sizeof(eth_cluster_scene_record_t);

    g_cluster_scene_payload_len = hdr->total_bytes;
    g_cluster_scene_snapshots = snapshots;
    g_cluster_scene_records = record_count;
}

static float g_K_ricean_db_l_input[LSP_GRID_CELLS];
static float g_K_ricean_db_h_input[LSP_GRID_CELLS];
static float g_K_ricean_db_l[LSP_GRID_CELLS];
static float g_K_ricean_db_h[LSP_GRID_CELLS];
static float g_K_ricean_db[LSP_ALT_CELLS];
static float g_K_ricean_lin[LSP_ALT_CELLS];

static float g_DS_l_input[LSP_GRID_CELLS];
static float g_DS_h_input[LSP_GRID_CELLS];
static float g_DS_l[LSP_GRID_CELLS];
static float g_DS_h[LSP_GRID_CELLS];
static float g_DS[LSP_ALT_CELLS];

static float g_AAoA_variance_l_input[LSP_GRID_CELLS];
static float g_AAoD_variance_l_input[LSP_GRID_CELLS];
static float g_EAoA_variance_l_input[LSP_GRID_CELLS];
static float g_EAoD_variance_l_input[LSP_GRID_CELLS];
static float g_AAoA_variance_h_input[LSP_GRID_CELLS];
static float g_AAoD_variance_h_input[LSP_GRID_CELLS];
static float g_EAoA_variance_h_input[LSP_GRID_CELLS];
static float g_EAoD_variance_h_input[LSP_GRID_CELLS];
static float g_AAoA_variance_l[LSP_GRID_CELLS];
static float g_AAoD_variance_l[LSP_GRID_CELLS];
static float g_EAoA_variance_l[LSP_GRID_CELLS];
static float g_EAoD_variance_l[LSP_GRID_CELLS];
static float g_AAoA_variance_h[LSP_GRID_CELLS];
static float g_AAoD_variance_h[LSP_GRID_CELLS];
static float g_EAoA_variance_h[LSP_GRID_CELLS];
static float g_EAoD_variance_h[LSP_GRID_CELLS];
static float g_AAoA_variance[LSP_ALT_CELLS];
static float g_AAoD_variance[LSP_ALT_CELLS];
static float g_EAoA_variance[LSP_ALT_CELLS];
static float g_EAoD_variance[LSP_ALT_CELLS];
/* Only cells touched by the configured transmitter trajectory can affect
 * H/D. Keep generating the authoritative full random input planes (so every
 * subsequent random-stream index remains identical), but avoid filtering
 * and altitude-expanding the other ~40k grid cells. */
static uint8_t g_lsp_needed_cells[LSP_GRID_CELLS];
static uint8_t g_lsp_input_cells[LSP_GRID_CELLS];
static uint16_t g_lsp_input_indices[LSP_GRID_CELLS];
static int g_lsp_input_count;
static int g_lsp_sparse_enabled;
int pto;//有效功率簇索引
int cto;//有效相位簇索引
int pto_duct;//有效功率簇索引
int cto_duct;//有效相位簇索引
int32_t radian_to_fix32_29(float radian) {
    // 步骤1：归一化到0~2π（处理大角度）
    float radian_mod = fmod(radian, 2*pi);  // 浮点数取模，结果范围：[-2π, 2π]
    if (radian_mod < 0.0f) {
        radian_mod += 2*pi;
    }

    // 步骤2：映射到-π~+π（CORDIC要求范围）1QX，1位符号位，2位整数位，剩下的都视为浮点数
    float radian_pi_pi;
    if (radian_mod <= pi) {
        radian_pi_pi = radian_mod;  // 0~π → 0~+π
    } else {
        radian_pi_pi = radian_mod - 2*pi;  // π~2π → -π~0
    }

    // 步骤3：float→fix32_29定点数（带符号，缩放因子=2^29）
    const float scale = (1 << 29);  // 2^29 = 536870912.0f
    float fixed_float = radian_pi_pi * scale;
    return (int32_t)(fixed_float + (fixed_float >= 0 ? 0.5f : -0.5f));
}
// fix32_30定点数 → float（CORDIC输出解析），cos和sin是-1到1，所以1位符号位，1位数据位，剩下小数位
float fix32_30_to_float(int32_t fix_val) {
    const float SCALE_Q1_30 = 1.0f/ (1 << 30);
    return (float)fix_val * SCALE_Q1_30;
}
// 初始化参数
#include <math.h>
#include <stdlib.h>
#include <stdio.h>

// 假设这些外部变量存在，与原环境保持一致
extern float rand_gen_number[];
extern int rand_gen_count;

void Angle(float* h_t_track, float* h_r_track, int num_points, float* Theta_LoS) {
    for (int i = 0; i < num_points; i++) {
    	float x1 = h_r_track[i * 3];    // 接收机轨迹的 x 坐标
    	float y1 = h_r_track[i * 3 + 1]; // 接收机轨迹的 y 坐标
    	float x2 = h_t_track[i * 3];    // 发射机轨迹的 x 坐标
    	float y2 = h_t_track[i * 3 + 1]; // 发射机轨迹的 y 坐标

        // 计算角度
        Theta_LoS[i] = atan2(y2 - y1, x2 - x1);
    }
}
float PJ_Model(float z_look, float Ta, float Ts, float U) {
    // 1. 计算 Rib (使用输入参数 Ta, Ts, U)
    // MATLAB: Rib = (98*z_look*(Ta-Ts))/((U^2)*Ta);
    float Rib = (98.0f * z_look * (Ta - Ts)) / ((U * U) * Ta);

    // 2. 计算 Hd (分段函数)
    float Hd = 0.0f;
    if (Rib <= -3.75f) {
        Hd = 0.05f;
    } else if (Rib > -3.75f && Rib <= -0.12f) {
        Hd = 0.065f + 0.004f + Rib;
    } else if (Rib > -0.12f && Rib <= 0.14f) {
        Hd = 0.109f + 0.367f * Rib;
    } else { // Rib > 0.14
        Hd = 0.155f + 0.021f * Rib;
    }

    // 3. 计算 L 和 x
    // MATLAB: L = (10*z_look*Hd)/Rib;
    float L = (10.0f * z_look * Hd) / Rib;
    float x = z_look / L;
    float z0 = 1.5e-4f;

    // 4. 计算空气和海表参数
    // 严格按照 MATLAB 代码硬编码这些值，覆盖/不使用输入的 Ta/Ts 计算这部分
    float Rh = 70.0f;
    float Tok = 273.2f + 25.3f;
    float Tsk = 273.2f + 20.0f;

    // 计算 e
    // MATLAB: e = (Rh/100)*(6.105*exp(25.22*((Tok-273.2)/Tok)-5.31*log(Tok/273.2)));
    float term_e_exp = 25.22f * ((Tok - 273.2f) / Tok) - 5.31f * logf(Tok / 273.2f);
    float e = (Rh / 100.0f) * (6.105f * expf(term_e_exp));

    // 计算 Na
    // MATLAB: Na = (77.6/Tok)*(1000+4810*(e/Tok));
    float Na = (77.6f / Tok) * (1000.0f + 4810.0f * (e / Tok));

    // 计算 es
    // MATLAB: es = 6.105*exp(25.22*((Tsk-273.2)/Tsk)-5.31*log(Tsk/273.2));
    float term_es_exp = 25.22f * ((Tsk - 273.2f) / Tsk) - 5.31f * logf(Tsk / 273.2f);
    float es = 6.105f * expf(term_es_exp);

    // 计算 Ns
    // MATLAB: Ns = (77.6/Tsk)*(1000+4810*(es/Tsk));
    float Ns = (77.6f / Tsk) * (1000.0f + 4810.0f * (es / Tsk));

    // MATLAB: Np = Na-Ns;
    float Np = Na - Ns;

    // 5. 计算波导高度 zd
    // MATLAB: zd = Np/(-0.125*(log(z_look/z0)+5.2*x)-5.2*(Np/L));
    float denom_zd = -0.125f * (logf(z_look / z0) + 5.2f * x) - 5.2f * (Np / L);
    float zd = Np / denom_zd;

    // 6. 计算 dM_dz
    // MATLAB: dM_dz = 0.13-((0.13*zd)/(1+(5.2*zd/L)))*((L+5.2*z0)/(zd*L+z0*L+5.2*z0*zd));
    float term_dM_1 = (0.13f * zd) / (1.0f + (5.2f * zd / L));
    float term_dM_2 = (L + 5.2f * z0) / (zd * L + z0 * L + 5.2f * z0 * zd);
    float dM_dz = 0.13f - term_dM_1 * term_dM_2;

    // 7. 计算 dn_dz
    // MATLAB: dn_dz = (dM_dz-0.157)*10^(-6);
    float dn_dz = (dM_dz - 0.157f) * 1e-6f;

    // 8. 计算 Theta
    // MATLAB: Re = 6400000;
    float Re = 6400000.0f;

    // MATLAB: Theta = sqrt(2*((1/1.00035)*dn_dz-(1/Re))*(10-zd));
    float val_inside = 2.0f * ((1.0f / 1.00035f) * dn_dz - (1.0f / Re)) * (10.0f - zd);

    float Theta;
    // 处理负数开根号的情况（MATLAB返回复数，C返回NaN，物理上通常取0）
    if (val_inside < 0.0f) {
        Theta = 0.0f;
    } else {
        Theta = sqrtf(val_inside);
    }

    // MATLAB: Theta_duct = Theta*180/pi;
    float Theta_duct = Theta * 180.0f / M_PI;

    return Theta_duct;
}
void truncated_gaussian(float mu, float sigma, float a, float b, int Nc0, float* AAOD) {
    // ---------------------------------------------------------
    // 1. 计算截断区间的 CDF 值 (内联 normcdf)
    //    normcdf(x) = 0.5 * (1 + erf((x - mu) / (sigma * sqrt(2))))
    // ---------------------------------------------------------
    float sqrt2 = 1.41421356f;

    // 计算 cdf_a
    // 注意：使用 erff (float版本的erf)
    float arg_a = (a - mu) / (sigma * sqrt2);
    float cdf_a = 0.5f * (1.0f + erff(arg_a));

    // 计算 cdf_b
    float arg_b = (b - mu) / (sigma * sqrt2);
    float cdf_b = 0.5f * (1.0f + erff(arg_b));

    float cdf_diff = cdf_b - cdf_a;

    // ---------------------------------------------------------
    // 准备 norminv 计算系数 (全部转为 float)
    // ---------------------------------------------------------
    const float a_cof[4] = { 2.50662823f, -18.6150006f, 41.3911977f, -25.4410605f };
    const float b_cof[4] = { -8.47351093f, 23.0833674f, -21.0622410f, 3.13082910f };
    const float c_cof[9] = { 0.33747548f, 0.97616902f, 0.16079797f,
                             0.02764388f, 0.00384057f, 0.00039519f,
                             0.00003218f, 0.00000029f, 0.00000040f };

    // ---------------------------------------------------------
    // 2. 循环生成
    // ---------------------------------------------------------
    for (int i = 0; i < Nc0; i++) {
        // [关键替换] 使用外部预置的 float 随机数

        float p_rand = rand_gen_number[rand_gen_count++];

        // 计算目标累积概率
        float target_p = cdf_a + p_rand * cdf_diff;

        // 边界保护 (使用 float 精度)
        if (target_p <= 1e-7f) target_p = 1e-7f;
        if (target_p >= (1.0f - 1e-7f)) target_p = 1.0f - 1e-7f;

        // -----------------------------------------------------
        // 3. 计算标准正态分布逆函数 (内联 norminv)
        // -----------------------------------------------------
        float z_std;
        float y = target_p - 0.5f;

        if (fabsf(y) < 0.42f) {
            // 中心区域
            float r = y * y;
            z_std = y * (((a_cof[3] * r + a_cof[2]) * r + a_cof[1]) * r + a_cof[0]) /
                        ((((b_cof[3] * r + b_cof[2]) * r + b_cof[1]) * r + b_cof[0]) * r + 1.0f);
        } else {
            // 尾部区域
            float r = target_p;
            if (y > 0.0f) r = 1.0f - target_p;

            // 使用 logf (float版本)
            r = logf(-logf(r));
            z_std = c_cof[0] + r * (c_cof[1] + r * (c_cof[2] + r * (c_cof[3] + r * (c_cof[4] +
                    r * (c_cof[5] + r * (c_cof[6] + r * (c_cof[7] + r * c_cof[8])))))));

            if (y < 0.0f) z_std = -z_std;
        }

        // -----------------------------------------------------
        // 4. 转换回一般正态分布
        // -----------------------------------------------------
        AAOD[i] = mu + sigma * z_std;
    }
}
void init_parameters(int r_track_type,int r_track_length,int r_samprate,int r_speed,int t_speed,int t_track_type,int fc) {
    para.M_T = MAX_MT;
    para.nLayer = 1;
    para.M_R = MAX_MR;
    para.fc = fc;
    para.c = 300000000;
    para.lambda = para.c / para.fc;
    para.rand_seed = 48;
    para.randn_seed = para.rand_seed ;//+ 20
    para.D_g = 10;
    para.square[0] = 200;//200
    para.square[1] = 200;
    para.altitudes = 20;
    para.delet_altitude = 5;
    // //fig5
    // para.r_track_type = 00;//00静止
    // para.r_track_length = 20;
    // para.r_speed = 2;
    // para.r_accel = 0;
    // para.r_samp_rate = 2;
    // para.r_ini_pos[0] = 1.0;
    // para.r_ini_pos[1] = 1.0;
    // para.r_ini_pos[2] = 1.0;
    // para.r_ini_dir[0] = 1.0;
    // para.r_ini_dir[1] = 0.0;
    // para.r_ini_dir[2] = 0.0;
    // para.T_length = MAX_TIME;
    // para.t_track_type = 02; //02圆形
    // para.t_track_length = 20;
    // para.t_speed = 4;
    // para.t_accel = 0;
    // para.t_samp_rate = 2;
    // para.t_ini_pos[0] = 80.0;
    // para.t_ini_pos[1] = 80.0;
    // para.t_ini_pos[2] = 5.0;
    // para.t_ini_dir[0] = 1.0;
    // para.t_ini_dir[1] = 1.0;
    // para.t_ini_dir[2] = 1.0;
    //fig6
    //  para.r_track_type = 00;//00静止
    // para.r_track_length = 20;
    // para.r_speed = 2;
    // para.r_accel = 0;
    // para.r_samp_rate = 2;
    // para.r_ini_pos[0] = 1.0;
    // para.r_ini_pos[1] = 1.0;
    // para.r_ini_pos[2] = 1.0;
    // para.r_ini_dir[0] = 1.0;
    // para.r_ini_dir[1] = 0.0;
    // para.r_ini_dir[2] = 0.0;
    // para.T_length = MAX_TIME;
    // para.t_track_type = 01; //01线形
    // para.t_track_length = 20;
    // para.t_speed = 4;
    // para.t_accel = 0;
    // para.t_samp_rate = 2;
    // para.t_ini_pos[0] = 80.0;
    // para.t_ini_pos[1] = 80.0;
    // para.t_ini_pos[2] = 5.0;
    // para.t_ini_dir[0] = 0.0;
    // para.t_ini_dir[1] = 0.0;
    // para.t_ini_dir[2] = 1.0;
    //fig7
    para.r_track_type = r_track_type;//01线性
    para.r_track_length = r_track_length;
    para.r_speed = r_speed;
    para.r_accel = 0;
    para.r_samp_rate = r_samprate;
    para.r_ini_pos[0] = 0;
    para.r_ini_pos[1] = 5;
    para.r_ini_pos[2] = 10;
    para.r_ini_dir[0] = 1.0;
    para.r_ini_dir[1] = 0.0;
    para.r_ini_dir[2] = 0.0;
    para.T_length = MAX_TIME;
    para.t_track_type = t_track_type;//02螺旋
    para.t_track_length = r_track_length;
    para.t_speed =t_speed;
    para.t_accel = 0;
    para.t_samp_rate = r_samprate;
    para.t_ini_pos[0] = 200.0;
    para.t_ini_pos[1] = 5.0;
    para.t_ini_pos[2] = 20.0;
    para.t_ini_dir[0] = 1.0;
    para.t_ini_dir[1] = 0.0;
    para.t_ini_dir[2] = 0.0;
    para.t_distance = para.t_track_length * para.t_speed + para.t_track_length * para.t_accel / 2;
    //para.D = 0;
    para.Corr_distance = 40;
    para.nu_A_T = pi / 3;
    para.nu_E_T = pi / 4;
    para.nu_A_R = pi / 4;
    para.nu_E_R = pi / 4;
    para.theta_v_R = pi / 3;
    para.xi_v_R = 0;
    para.theta_v_T = pi / 3;
    para.xi_v_T = 0;
    para.delta_tx = 0.5;
    para.delta_rx = 0.5;
    // para.K_ricean_db_h_M = 0;
    // para.K_ricean_db_l_M = 0;
    // para.K_ricean_lin = 0;
    para.lambdaG = 20;
    para.lambdaR = 1;
    para.DS_miu_h = -6.5;
    para.DS_sigma_h = 0.3;
    para.DS_miu_l = -7;
    para.DS_sigma_l = 0.4;
    para.DS_r = 2.5;
    para.d_Rx_min = 10;
    para.d_Rx_mean = 15;
    para.d_Tx_min = 10;
    para.d_Tx_mean = 20;
    para.tau_tilder_mean = 44.1e-9;
    para.tau_tilder_min = 27.3e-9;
    para.mean_num_subpath = 15;
    para.mean_delay_subpath = 15e-9;
    para.angular_variance_subpath = 1;
    para.A_Corr_distance = 30;
    para.T_Corr_distance = 5;
    para.T0 = 4;
    para.Tend = 4.8;
    para.dT = 0.001;

    para.P_F = 0.3;
    para.v_F = 0.5;
    para.v_c = 0.5;
    para.v_R = 25;
    para.v_T = 25;
    para.Per_cluster_shadowing = 3;
    para.Polarization_Tx = 0;
    para.Polarization_Rx = 0;
    para.Polar_kappa = -8;
    para.Polar_kappa_linear = pow(10, para.Polar_kappa / 10);
    //para.FieldPatternTx = OmniFieldPattern;
    //para.FieldPatternRx = OmniFieldPattern;
    para.Tx_Rot_x = 0;
    para.Tx_Rot_y = 0;
    para.Tx_Rot_z = 0;
    para.Rx_Rot_x = 0;
    para.Rx_Rot_y = 0;
    para.Rx_Rot_z = 0;
    para.Tsigmax = 1;
    para.Tsigmay = 1;
    para.Tsigmaz = 1;
    para.Rsigmax = 1;
    para.Rsigmay = 1;
    para.Rsigmaz = 1;
    para.sigmaxvar = 0.1;
    para.sigmayvar = 0.1;
    para.sigmazvar = 0.1;
}
// 生成正态分布随机数
float NorDis(float mu, float sigma) {
    // srand(para.randn_seed);    
    float u1 = randn_gen_number[randn_gen_count++];

        return u1;
}
float NorDis_2(float mu, float sigma) {
    // srand(para.randn_seed);    
    float u1 = rand_gen_number[rand_gen_count++];
    float u2 = rand_gen_number[rand_gen_count++];
    // 确保 u1 和 u2 在有效范围内
    if (u1 <= 0 || u1 >= 1) {
        u1 = 1e-10; // 避免除以零或对数非法值
    }
    if (u2 <= 0 || u2 >= 1) {
        u2 = 1e-10; // 避免除以零或对数非法值
    }

    return mu + sigma * sqrt(-2 * log(u1)) * cos(2 * pi * u2);
}
float NorDis3(float mu, float sigma) {
    // srand(para.randn_seed);
    float u1 = randn_gen_number[randn_gen_count++];

        return u1*sigma+mu;
}
void generatez(float* aa, float* bb,float* cc,int t, int Numpoint, float* z) {
    int I = 10;
    float rad[Numpoint * I];
    float w[Numpoint * I];
    float p[Numpoint * I];
    float h[Numpoint];
    // float tscale [Numpoint];
    // for (int t = 0; t < Numpoint; t++) {
    //     tscale[t] = t / Numpoint;
    // }

    // // 初始化随机数生成器
    // srand(48);
 for (int i=0;i<Numpoint;i++){
	 h[i]=0;
 }
 for (int i = 0; i < I; i++) {
        for (int j = 0; j < Numpoint; j++) {
            rad[j * I + i] = (rand_gen_number[rand_gen_count++]) * 2 * M_PI;
        }
    }
            //     printf("rad0 = %.16f",rad[0]/2/pi);
            // printf("rad1 = %.16f",rad[1]/2/pi);
            // printf("rad2 = %.16f",rad[2]/2/pi);
            // printf("rad11 = %.16f",rad[11]/2/pi);
            // printf("rad202 = %.16f",rad[202]/2/pi);
    for (int i = 0; i < I; i++) {
        for (int j = 0; j < Numpoint; j++) {

            w[j * I + i] = (rand_gen_number[rand_gen_count++]) * 10;
        }
    }
    for (int i = 0; i < I; i++) {
        for (int j = 0; j < Numpoint; j++) {

            p[j * I + i] = (rand_gen_number[rand_gen_count++]) * 2 * M_PI;
        }
    }



    for (int i = 0; i < Numpoint; i++) {
        // float t = tscale[i];
    	for (int j = 0; j < I - 1; j++) {
    	            int idx = i * I + j;
    	            float S1 = (0.78 / pow(w[idx], 5)) * exp(-0.74 * pow((9.8 / (5 * w[idx])), 4));
    	            float Q = exp(-pow((w[idx] * 5 / 9.8), 4) / 2);
    	            float D = (1 / M_PI) * (1 + (0.5 + 0.82 * Q) * cos(2 * p[idx]) + 0.32 * Q * cos(4 * p[idx]));
    	            float S = S1 * D;
    	            float W = w[idx] - w[idx + 1];
    	            float P = p[idx] - p[idx + 1];
    	            float a = sqrt(fabs(2 * S * W * P));
    	            float k = pow(w[idx], 2) / 9.8;
    	            float h1 = a * cos(w[idx] * t - k * (aa[i] * cos(p[idx]) + bb[i] * sin(p[idx])) + rad[idx]);

    	            h[j] = h1;
    	        }


    	// 处理最后一个波浪分量
    	        int last_idx = i *I + I - 1;
    	        float S1 = (0.78 / pow(w[last_idx], 5)) * exp(-0.74 * pow((9.8 / (5 * w[last_idx])), 4));
    	        float Q = exp(-pow((w[last_idx] * 5 / 9.8), 4) / 2);
    	        float D = (1 / M_PI) * (1 + (0.5 + 0.82 * Q) * cos(2 * p[last_idx]) + 0.32 * Q * cos(4 * p[last_idx]));
    	        float S = S1 * D;
    	        float W = w[last_idx] - w[last_idx - 1];
    	        float P = p[last_idx] - p[last_idx - 1];
    	        float a = sqrt(fabs(2 * S * W * P));
    	        float k = pow(w[i * I], 2) / 9.8;
    	        float h1 = a * cos(w[last_idx] * t - k * (aa[i] * cos(p[last_idx]) +  bb[i] * sin(p[i * I])) + rad[i * I]);
    	        h[0] = h1;

    	        // 计算总高度
    	        float sum_h = 0.0;
    	        for (int j = 0; j < I; j++) {
    	            sum_h += h[ j];
    	        }
    	        z[i] = sum_h;

    }

}
void generateh(int num_points,int samp_rate, float* h_r_track,  float* H) {

    // float c = 300000000;
        int I = 10;
    float rad[num_points * I];
    float w[num_points * I];
    float p[num_points * I];
    /* MATLAB starts this matrix with h=zeros(x,I).  The translated last-tap
     * expression intentionally overwrites column zero, so column I-1 must
     * remain a deterministic zero.  Leaving this VLA uninitialized made the
     * generated sea height depend on the Cortex-A9 stack contents. */
    float h[num_points * I];
    memset(h, 0, sizeof(h));
    float tscale [num_points];
    for (int t = 0; t < num_points; t++) {
        tscale[t] = (float)t / samp_rate;
    }
// printf("rand_gen_count = %d",rand_gen_count);
    // 生成随机数

    for (int i = 0; i < I; i++) {
        for (int j = 0; j < num_points; j++) {
            rad[j * I + i] = (rand_gen_number[rand_gen_count++]) * 2 * M_PI;
            //printf("rad[%d][%d]=%f\n",j,i,rad[j * I + i]);
        }
    }
            //     printf("rad0 = %.16f",rad[0]/2/pi);
            // printf("rad1 = %.16f",rad[1]/2/pi);
            // printf("rad2 = %.16f",rad[2]/2/pi);
            // printf("rad11 = %.16f",rad[11]/2/pi);
            // printf("rad202 = %.16f",rad[202]/2/pi);
    for (int i = 0; i < I; i++) {
        for (int j = 0; j < num_points; j++) {

            w[j * I + i] = (rand_gen_number[rand_gen_count++]) * 10;
        }
    }
    for (int i = 0; i < I; i++) {
        for (int j = 0; j < num_points; j++) {

            p[j * I + i] = (rand_gen_number[rand_gen_count++]) * 2 * M_PI;
        }
    }


    // 计算海浪高度
    for (int i = 0; i < num_points; i++) {
        float t = tscale[i];
        for (int j = 0; j < I - 1; j++) {
            int idx = i * I + j;
            float S1 = (0.78 / pow(w[idx], 5)) * exp(-0.74 * pow((9.8 / (2 * w[idx])), 4));
            float Q = exp(-pow((w[idx] * 5 / 9.8), 4) / 2);
            float D = (1 / M_PI) * (1 + (0.5 + 0.82 * Q) * cos(2 * p[idx]) + 0.32 * Q * cos(4 * p[idx]));
            float S = S1 * D;
            float W = w[idx] - w[idx + 1];
            float P = p[idx] - p[idx + 1];
            float a = sqrt(fabs(2 * S * W * P));
            float k = pow(w[idx], 2) / 9.8;
            float h1 = a * cos(w[idx] * t - k * (h_r_track[i * 3] * cos(p[idx]) + h_r_track[i * 3 + 1] * sin(p[idx])) + rad[idx]);
            h[idx] = h1;
        }

        // 处理最后一个波浪分量
        int last_idx = i *I + I - 1;
        float S1 = (0.78 / pow(w[last_idx], 5)) * exp(-0.74 * pow((9.8 / (2 * w[last_idx])), 4));
        float Q = exp(-pow((w[last_idx] * 5 / 9.8), 4) / 2);
        float D = (1 / M_PI) * (1 + (0.5 + 0.82 * Q) * cos(2 * p[last_idx]) + 0.32 * Q * cos(4 * p[last_idx]));
        float S = S1 * D;
        float W = w[last_idx] - w[last_idx - 1];
        float P = p[last_idx] - p[last_idx - 1];
        float a = sqrt(fabs(2 * S * W * P));
        float k = pow(w[i * I], 2) / 9.8;
        float h1 = a * cos(w[last_idx] * t - k * (h_r_track[i * 3] * cos(p[last_idx]) + h_r_track[i * 3 + 1] * sin(p[i * I])) + rad[i * I]);
        h[i * I] = h1;

        // 计算总高度
        float sum_h = 0.0;
        for (int j = 0; j < I; j++) {
            sum_h += h[i * I + j];
        }
        H[i] = sum_h;
      //  printf("H[%d]=%f\n",i,H[i]);
    }
}
void markov_mine(float* p, float* p0, int length, int* chain) {
    int state = 0; // 初始状态
    float choice = rand_gen_number[rand_gen_count++];
    // int r = rand() % 100;
    // float r1 = (float)r/100;
    // printf("choice = %.16f\n",choice);
    float sum = 0.0;
        // float r1 = rand_gen_number[rand_gen_count++];
    float sum_p = 0.0;

    // 使用 p0 选择初始状态
    //temp=find(prob>=choice);%找到累积概率大于这个随机数的位置
    for (int j = 0; j < 180; j++) {
        sum += p0[j];
        // printf("sum = %.16f\n",sum);
        if (choice <= sum) {
            state = j ;
            break;
        }
    }
    float r2[length];
    chain[0] = state;
    for(int i=0;i<length-1;i++){
    	r2[i]=rand_gen_number[rand_gen_count++];
    	//printf("r2[%d]=%f\n",i,r2[i]);
    }

    for (int i = 1; i < length; i++) {

       sum_p = 0.0;
    //    float r2 = rand_gen_number[rand_gen_count++];
        // int r_tmp = rand() % 100;
            // float r2 = (float)r_tmp/100;
                //  printf("r2 = %.16f\n",r2);
           for (int j = 0; j < 180; j++) {
            sum_p += p[(chain[i - 1]) * 180 + j];
            if (r2[i - 1] <= sum_p) {
                state = j;
                break;
            }
        }
        chain[i] = state;

        // printf("chain[%d] = %d\n",i,chain[i]);
    }
}
int poissrnd(float lambda) {
    float L = exp(-lambda);
    float p = 1.0;
    int k = 0;

    do {
        p *= rand_gen_number[rand_gen_count++];
        k++;
    } while (p > L);
    return k - 1;
}
// 轨迹生成子函数 //const char* track_type
void generate_uav_track(int track_type, float track_t, float speed, float accel, float* ini_pos, float* ini_dir, float samp_rate, float* track) {
    // 归一化方向向量
    float norm = sqrt(ini_dir[0] * ini_dir[0] + ini_dir[1] * ini_dir[1] + ini_dir[2] * ini_dir[2]);
    // printf("norm=%.16f \n", norm);
    // printf("ini_dir[3]=%.16f  %.16f  %.16f\n", ini_dir[0],ini_dir[1],ini_dir[2]);
    float ini_dir1[3] ={0.0};
    if (norm != 0.0) {
        ini_dir1[0] = ini_dir[0]/norm;
        ini_dir1[1] = ini_dir[1]/norm;
        ini_dir1[2] = ini_dir[2]/norm;
    }
// printf("ini_dir1[3]=%.16f  %.16f  %.16f\n", ini_dir1[0],ini_dir1[1],ini_dir1[2]);
    int num_points = (int)(track_t * samp_rate) + 1;
    float tscale [num_points];
    for (int t = 0; t < num_points; t++) {
        tscale[t] = t / samp_rate;
    }

    if (track_type == 00) {//strcmp(track_type, "static") == 0
        for (int t = 0; t < 3 * num_points; t = t + 3) {
                track[t] = ini_pos[0];
                track[t+1] = ini_pos[1];
                track[t+2] = ini_pos[2];              
        }
    }
    else if (track_type == 01) {//strcmp(track_type, "linear") == 0
        track[0] = ini_pos[0];
        track[1] = ini_pos[1];
        track[2] = ini_pos[2];

        for (int t = 3; t < 3 * num_points; t = t + 3) {
            int i = ceil(t/3);
            float delta_t = 1.0 / samp_rate;
            float current_speed = speed + accel * (tscale[i]);
            track[t] = track[t - 3] + delta_t * current_speed * ini_dir1[0];
            track[t + 1] = track[t - 2] + delta_t * current_speed * ini_dir1[1];
            track[t + 2] = track[t - 1] + delta_t * current_speed * ini_dir1[2];
        }
    }
    else if (track_type == 02) {//strcmp(track_type, "circle") == 0

        float r_vect[3] = { ini_dir1[1], -ini_dir1[0], 0 };
        //  printf("r_vect[3]=%.16f  %.16f  %.16f\n", r_vect[0],r_vect[1],r_vect[2]);
        float track_length = track_t * (2 * speed + accel * track_t) / 2;
    //   printf("track_length=%.16f\n", track_length);        
        float radius = track_length / (2 * pi);
        // printf("radius=%.16f\n", radius); 
        float center[3];
        center[0] = ini_pos[0] + radius * r_vect[0];
        center[1] = ini_pos[1] + radius * r_vect[1];
        center[2] = ini_pos[2] + radius * r_vect[2];
// printf("center[3]=%.16f  %.16f  %.16f\n", center[0],center[1],center[2]);
        float rad_tmp[num_points];
        float rad[num_points];
        rad_tmp[0] = 0.0;
        float norm_radius= sqrt((radius * r_vect[0]) * (radius * r_vect[0]) + (radius * r_vect[1]) * (radius * r_vect[1]) + (radius * r_vect[2]) * (radius * r_vect[2]));
        // printf("norm_radius=%.16f\n", norm_radius);
        for (int t = 1; t <  num_points; t++) {
            float delta_t = 1.0 / samp_rate;
            rad_tmp[t] = (rad_tmp[t - 1] + (speed + accel * (tscale[t]) )* delta_t / norm_radius) ;
            // printf("rad_tmp[%d]=%.16f\n", t,rad_tmp[t]);
        }
        for (int t = 0; t <  num_points; t++) {
            rad[t] = rad_tmp[t]*1.6 ;
            // printf("rad[%d]=%.16f\n", t,rad[t]);
        }

        for (int t = 0; t < 3 * num_points; t = t + 3) {
            int i = ceil(t/3);
            track[t] = center[0] + (-cos(rad[i]) * radius * r_vect[0] - sin(rad[i]) * radius * r_vect[1]);
            track[t + 1] = center[1] + (sin(rad[i]) * radius * r_vect[0] - cos(rad[i]) * radius * r_vect[1]);
            track[t + 2] = center[2] + (0.2 * i);
            // printf("i = %d\n",i);
        }
    }
    else if (track_type == 03) {//strcmp(track_type, "semicircle") == 0

        float v_vertical=2;
        float r_vect[3] = { ini_dir[1], -ini_dir[0], 0 };
        float track_length = track_t * (2 * speed + accel * track_t) / 2;
        float radius = track_length / (2 * pi);
        float center[3];
        center[0] = ini_pos[0] + radius * r_vect[0];
        center[1] = ini_pos[1] + radius * r_vect[1];
        center[2] = ini_pos[2] + radius * r_vect[2];

        float rad[num_points];
        rad[0] = 0.0;
        float norm_radius= sqrt((radius * r_vect[0]) * (radius * r_vect[0]) + (radius * r_vect[1]) * (radius * r_vect[1]) + (radius * r_vect[2]) * (radius * r_vect[2]));
        for (int t = 1; t <  num_points; t++) {
            float delta_t = 1.0 / samp_rate;
            float current_speed = speed + accel * (tscale[t]);
            rad[t] = rad[t - 1] + (current_speed * delta_t) / norm_radius;
        }
        // 将角度归一化到半圆范围内并乘以 π
        float last_rad = rad[num_points - 1];
        for (int t = 0; t < num_points; t++) {
         rad[t] = (rad[t] / last_rad) * pi;
        }

        for (int t = 0; t < 3 * num_points; t = t + 3) {
            int i = ceil(t/3);
            track[t] = center[0] + (-cos(rad[i]) * radius * r_vect[0] - sin(rad[i]) * radius * r_vect[1]);
            track[t + 1] = center[1] + (sin(rad[i]) * radius * r_vect[0] - cos(rad[i]) * radius * r_vect[1]);
            track[t + 2] = center[2] + v_vertical/samp_rate;
            // printf("i = %d\n",i);
        }
    }
    else if (track_type == 04) {//strcmp(track_type, "markov") == 0
            // 初始化马尔可夫链参数
            float p0[180];
            for (int i = 0; i < 180; i++) {
              p0[i] = 1.0 / 180.0;
               // printf("p0[%d] = %.16f\n",i,p0[i]);
              }
            float r[5];
             // 生成泊松分布随机数
            for (int i = 0; i < 5; i++) {
                   // 调用泊松生成函数
                   r[i] = poissrnd(3);
//                   printf("r[%d]=%f",i,r[i]);
               }

             int sum_r = 0;
             float r_1[5];
             for (int i = 0; i < 5; i++) {
            //    r[i] = poissrnd(3);
            //    printf("r[%d] = %f\n",i,r[i]);
               sum_r += r[i];
             }
             for (int i = 0; i < 5; i++) {
               r_1[i] = r[i] / sum_r;//(float)
            //    printf("r_1[%d] = %.16f\n",i,r_1[i]);
             }

             // 初始化转移概率矩阵 p
             float p[180 * 180] = {0.0};
             p[0 * 180 + 0] = r_1[2];
             p[0 * 180 + 1] = r_1[3];
             p[0 * 180 + 2] = r_1[4];
             p[0 * 180 + 178] = r_1[0];
             p[0 * 180 + 179] = r_1[1];


        // 生成后续行
        for (int i = 1; i < 180; i++) {
            //第一列是上一行的最后一列
            p[i * 180] = p[(i - 1) * 180 + 179 ]; // 循环移位
            //其余列
            for (int j = 1; j < 180; j++) {
                p[i * 180 + j] = p[(i - 1) * 180 + (j - 1) ]; // 循环移位
                //  printf("p[%d] = %.16f\n",i * 180 + j,p[i * 180 + j]);
            }
        }


            // 生成马尔可夫链
            int chain[num_points];
            markov_mine(p, p0, num_points, chain);

            // 初始化方向向量
            float ini_dir1[num_points * 3];
            for (int i = 0; i < num_points; i++) {
            	float angle = (chain[i] + 1) / 180.0 * pi;

                ini_dir1[i * 3 + 0] = cos(angle) * sin(angle);
                ini_dir1[i * 3 + 1] = sin(angle) * sin(angle);
                ini_dir1[i * 3 + 2] = cos(angle);
            }

            // 生成轨迹点
            track[0] = ini_pos[0];
            track[1] = ini_pos[1];
            track[2] = ini_pos[2];

            for (int t = 3; t < 3 * num_points; t = t + 3) {
              track[t] = track[t - 3] + speed / samp_rate * ini_dir1[t];
              track[t + 1] = track[t - 2] + speed / samp_rate * ini_dir1[t + 1];
              track[t + 2] = track[t - 1] + speed / samp_rate * ini_dir1[t + 2];

              // 高度限制
              if (track[t + 2] > 30.0) {
                track[t + 2] = 30.0;
              } else if (track[t + 2] < 10.0) {
                track[t + 2] = 10.0;
              }
            }
        }
    else {
        printf("Error: Unknown track type\n");
        return;
    }
}
//////////////////////////////////////////////////
// 计算数组均值的函数
void calculateMean(float arr[], int size,float* mean_arr) {
    float sum = 0.0;
    for (int i = 0; i < size; i++) {
        sum += arr[i];
    }
    *mean_arr = sum / size;
}
////////////////////////////////////////////////////////////////////////////////////////////////////////////
//travellength3dsim函数//////////////////////////////////////////////////////////
void TravelLength3DSim(float* loca_0, float* loca_t, float betaE, float betaA, float delta, float* r1, float* e1, float* a1, float* Dpt, float v_c, float theta_A, float theta_E, float tb) {
    // 设置默认值
    long long fc = 5e9;
    if (v_c == 0) v_c = 0.0;
    if (theta_A == 0) theta_A = 0.0;
    if (theta_E == 0) theta_E = 0.0;
    if (tb == 0) tb = 0.0;
    if (delta == 0) delta = (1 - 1) * 299792458 / fc / 2; // 第200根天线;
    // 检查输入参数
    if (r1[0] == 0) {
        for (int i = 0; i < CLUSTER_RAYS; i++) {
            Dpt[i] = 0;
        }
        return;
    }

    // 计算m向量
    float m[CLUSTER_RAYS * 3];
    for (int i = 0; i < CLUSTER_RAYS; i++) {
        m[i * 3] = cos(e1[i]) * cos(a1[i]) * r1[i];
        m[i * 3 + 1] = cos(e1[i]) * sin(a1[i]) * r1[i];
        m[i * 3 + 2] = sin(e1[i]) * r1[i];
        // printf("e1[%d]=%.16f\n",i, e1[i]);
        // printf("m[i * 3]=%.16f\n", m[i * 3]);
    }

    // 计算v向量
    float v[3];
    v[0] = cos(theta_E) * cos(theta_A) * v_c * tb;
    v[1] = cos(theta_E) * sin(theta_A) * v_c * tb;
    v[2] = sin(theta_E) * v_c * tb;

    // 计算loca_s
    float loca_s[3 * CLUSTER_RAYS];
    for (int i = 0; i < CLUSTER_RAYS; i++) {
        loca_s[i * 3] = loca_0[0] + m[i * 3] + v[0];
        loca_s[i * 3 + 1] = loca_0[1] + m[i * 3 + 1] + v[1];
        loca_s[i * 3 + 2] = loca_0[2] + m[i * 3 + 2] + v[2];
    }

    // 计算q_loc
    float q_loc[3];
    q_loc[0] = loca_t[0] + cos(betaE) * cos(betaA) * delta;
    q_loc[1] = loca_t[1] + cos(betaE) * sin(betaA) * delta;
    q_loc[2] = loca_t[2] + sin(betaE) * delta;
        //    printf("q_loc[2]=%.16f\n", q_loc[2]);
    // 计算Dpt
    for (int i = 0; i < CLUSTER_RAYS; i++) {
        float dx = q_loc[0] - loca_s[i * 3];
        float dy = q_loc[1] - loca_s[i * 3 + 1];
        float dz = q_loc[2] - loca_s[i * 3 + 2];
        Dpt[i] = sqrt(dx * dx + dy * dy + dz * dz);
        // printf("Dpt[%d]=%.16f\n",i, Dpt[i]);
    }
}
////////////////////////////////////////////////////////////////////////////////////////////////////
// /////LengthCACZ
void LengthCACZ(int t,float loc_tx0_x, float loc_tx0_y, float loc_tx0_z, float loc_rx0_x, float loc_rx0_y, float loc_rx0_z, float* e1, float* a1, float* r1, float* e2, float* a2, float* r2, float* dm) {
    // 计算发射器点集的坐标增量
    float m1[3*CLUSTER_RAYS];
//    if(t<1){
//    for(int i=0;i<10;i++){
//    	printf("e1[%d]=%f\n",i,e1[i]);
//    }
//    }
    for (int i = 0; i < CLUSTER_RAYS; i++) {
        m1[3*i] = cos(e1[i]) * cos(a1[i]) * r1[i];
        m1[3*i+1] = cos(e1[i]) * sin(a1[i]) * r1[i];
        m1[3*i+2] = sin(e1[i]) * r1[i];
    }
//    if(t==2){
//    for(int i=0;i<10;i++){
//    	printf("m1[%d]=%f\n",i,m1[3*i+1]);
//    }
//    }
    // 计算接收器点集的坐标增量
    float m2[3*CLUSTER_RAYS];
//        if(t==2){
//        for(int i=0;i<10;i++){
//        	printf("e2[%d]=%f\n",i,e2[i]);
//        }
//        }
//        if(t==2){
//        for(int i=0;i<10;i++){
//        	printf("a2[%d]=%f\n",i,a2[i]);
//        }
//        }
    for (int i = 0; i < CLUSTER_RAYS; i++) {
        m2[3*i] = cos(e2[i]) * cos(a2[i]) * r2[i];
        m2[3*i+1] = cos(e2[i]) * sin(a2[i]) * r2[i];
        m2[3*i+2] = sin(e2[i]) * r2[i];
    }
//    if(t==2){
//    for(int i=0;i<10;i++){
//    	printf("m2[%d]=%f\n",i,m2[3*i]);
//    }
//    }
    // 生成发射器点集的绝对坐标
    float loca_A[3*CLUSTER_RAYS];
    for (int i = 0; i < CLUSTER_RAYS; i++) {
        loca_A[3*i] = loc_tx0_x + m1[3*i];
        loca_A[3*i+1] = loc_tx0_y + m1[3*i+1];
        loca_A[3*i+2] = loc_tx0_z + m1[3*i+2];
    }

    // 生成接收器点集的绝对坐标
    float loca_Z[3*CLUSTER_RAYS];
    for (int i = 0; i < CLUSTER_RAYS; i++) {
        loca_Z[3*i] = loc_rx0_x + m2[3*i];
        loca_Z[3*i+1] = loc_rx0_y + m2[3*i+1];
        loca_Z[3*i+2] = loc_rx0_z + m2[3*i+2];
    }

    // 计算点集之间的距离
    float Dpt[CLUSTER_RAYS];
    for (int i = 0; i < CLUSTER_RAYS; i++) {
        float dx = loca_A[3*i] - loca_Z[3*i];
        float dy = loca_A[3*i+1] - loca_Z[3*i+1];
        float dz = loca_A[3*i+2] - loca_Z[3*i+2];
        Dpt[i] = sqrt(dx * dx + dy * dy + dz * dz);
    }
   calculateMean( Dpt, CLUSTER_RAYS,dm);
    // // 计算平均距离
    // float sum = 0.0;
    // for (int i = 0; i < CLUSTER_RAYS; i++) {
    //     sum += Dpt[i];
    // }
    // dm = sum / CLUSTER_RAYS;
}

////////////////////////////////////////////////////////////////////////////////////////////////////////////
//travellengthLos函数////////////////////////////////////////////////////////////
// 计算两个位置点之间的直线距离
void TravelLengthLoS(float* loca_t, float* loca_r,
    float betaE_t, float betaA_t, float deltap_t,
    float betaE_r, float betaA_r, float deltap_r,
    float* Dpqt) {
    // 设置默认值
    long long fc = 5e9;
    if (betaE_t == 0) betaE_t = pi / 6;
    if (betaA_t == 0) betaA_t = pi / 4;
    if (deltap_t == 0) deltap_t = (1 - 1) * 299792458 / fc / 2; // 第200根天线;

    // 扩展位置向量
    float q_loc[3];
    float l_loc[3];

    // 计算发射器最终位置 q_loc
    q_loc[0] = loca_t[0] + cos(betaE_t) * cos(betaA_t) * deltap_t;
    q_loc[1] = loca_t[1] + cos(betaE_t) * sin(betaA_t) * deltap_t;
    q_loc[2] = loca_t[2] + sin(betaE_t) * deltap_t;

    // 计算接收器最终位置 l_loc
    l_loc[0] = loca_r[0] + cos(betaE_r) * cos(betaA_r) * deltap_r;
    l_loc[1] = loca_r[1] + cos(betaE_r) * sin(betaA_r) * deltap_r;
    l_loc[2] = loca_r[2] + sin(betaE_r) * deltap_r;

    // 计算直线距离 Dpt

    float dx = q_loc[0] - l_loc[0];
    float dy = q_loc[1] - l_loc[1];
    float dz = q_loc[2] - l_loc[2];
    *Dpqt = sqrt(dx * dx + dy * dy + dz * dz);

}

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
//////////////////////////////DiscrAngleLenEllipsoid函数////////////////////////////////////////////////////////////////////////////////////
// 
    // 子函数声明
// float NorDis(float mu, float sigma);
// void shuffleArray(float* array, int n);
// void cart2sph(float x, float y, float z, float* azimuth, float* elevation, float* r);
// void rotatePoints(float* x, float* y, float* z, float d0,int n, float roA, float roE,float *x2, float *y2, float *z2);
// 随机打乱数组顺序
void shuffleArray(float* array, int n) {
    for (int i = n - 1; i > 0; i--) {
        // int j = rand_gen_number[rand_gen_count++];
         int j = randn_gen_number[randn_gen_count++];
        float temp = array[i];
        array[i] = array[j];
        array[j] = temp;
    }
}

// 直角坐标转球面坐标
void cart2sph(float x, float y, float z, float* azimuth, float* elevation, float* r) {
    *r = sqrt(x * x + y * y + z * z);
    *azimuth = atan2(y, x);
    *elevation = atan2(z, sqrt(x * x + y * y));
}

// 旋转点
#include <math.h>




void rotatePoints_z(int test,float* x, float* y, float* ztmp, int tind, float d0, int n, float roA, float roE, float* z_gen, float* azimuth, float* elevation, float* r) {

    // --- 1. 定义旋转矩阵 (对应 MATLAB 代码) ---
    // roA 对应 MATLAB 的 roA (phiA0)
    // roE 对应 MATLAB 的 roE (-phiE0)

    // MATLAB: Rz = [cos(roA), -sin(roA), 0; sin(roA), cos(roA), 0; 0, 0, 1];
    float Rz[9] = {
        cos(roA), -sin(roA), 0,
        sin(roA),  cos(roA), 0,
        0,       0,      1
    };

    // MATLAB: Ry = [cos(roE), 0, sin(roE); 0, 1, 0; -sin(roE), 0, cos(roE)];
    float Ry[9] = {
        cos(roE),  0, sin(roE),
        0,       1, 0,
        -sin(roE), 0, cos(roE)
    };

    // --- 2. 计算组合矩阵 (对应 MATLAB: Rz * Ry) ---
    float z_y[9]; // 存放 Rz * Ry 的结果

    // 矩阵乘法: Row_Rz * Col_Ry
    // Rz 第一行 * Ry 各列
    z_y[0] = Rz[0] * Ry[0] + Rz[1] * Ry[3] + Rz[2] * Ry[6];
    z_y[1] = Rz[0] * Ry[1] + Rz[1] * Ry[4] + Rz[2] * Ry[7];
    z_y[2] = Rz[0] * Ry[2] + Rz[1] * Ry[5] + Rz[2] * Ry[8];
    // Rz 第二行 * Ry 各列
    z_y[3] = Rz[3] * Ry[0] + Rz[4] * Ry[3] + Rz[5] * Ry[6];
    z_y[4] = Rz[3] * Ry[1] + Rz[4] * Ry[4] + Rz[5] * Ry[7];
    z_y[5] = Rz[3] * Ry[2] + Rz[4] * Ry[5] + Rz[5] * Ry[8];
    // Rz 第三行 * Ry 各列
    z_y[6] = Rz[6] * Ry[0] + Rz[7] * Ry[3] + Rz[8] * Ry[6];
    z_y[7] = Rz[6] * Ry[1] + Rz[7] * Ry[4] + Rz[8] * Ry[7];
    z_y[8] = Rz[6] * Ry[2] + Rz[7] * Ry[5] + Rz[8] * Ry[8];
//    if(test){
//		for (int i=0;i<9;i++){
//			printf("z_y[%d]=%f\n",i,z_y[i]);
//		}
//    }
    // --- 3. 准备临时数组存放旋转后的坐标 ---
    // 对应 MATLAB: x = a(1,:), y = a(2,:)
    // 注意：如果 CLUSTER_RAYS 很大，建议使用 malloc/std::vector 避免栈溢出
    float x_rot[CLUSTER_RAYS];
    float y_rot[CLUSTER_RAYS];
    float z_rot[CLUSTER_RAYS]; // 旋转后的几何 z，虽然 generatez 会生成新 z，但为了接口完整保留

    // --- 4. 执行坐标旋转 (对应 a = Rz*Ry*[x1+d0; y1; z1]) ---
    for (int i = 0; i < n; i++) {
        // 构造原始向量
        float x0 = x[i] + d0;
        float y0 = y[i];
        float z0 = ztmp[i];

        // 应用旋转矩阵
        x_rot[i] = z_y[0] * x0 + z_y[1] * y0 + z_y[2] * z0;
        y_rot[i] = z_y[3] * x0 + z_y[4] * y0 + z_y[5] * z0;
        z_rot[i] = z_y[6] * x0 + z_y[7] * y0 + z_y[8] * z0;
    }


    generatez(x_rot, y_rot, z_rot, tind, n, z_gen);

    // 使用旋转后的 x, y 和 *新生成* 的 z 计算
    for (int i = 0; i < n; i++) {
        float curr_x = x_rot[i];
        float curr_y = y_rot[i];
        float curr_z = z_gen[i]; // 使用 generatez 的结果，而不是几何旋转的 z_rot

        float dist_xy = sqrt(curr_x * curr_x + curr_y * curr_y);

        // 计算距离
        r[i] = sqrt(curr_x * curr_x + curr_y * curr_y + curr_z * curr_z);

        // 计算方位角 (Azimuth)
        azimuth[i] = atan2(curr_y, curr_x);

        // 计算仰角 (Elevation)
        // 注意：atan2(y, x)，对于仰角通常是 atan2(z, xy_dist)
        elevation[i] = atan2(curr_z, dist_xy);
    }
}
void rotatePoints(float* x, float* y, float* z,float d0, int n, float roA, float roE,float* azimuth, float* elevation, float* r) {


float Rz[9] = {cos(roA), -sin(roA), 0,
        sin(roA), cos(roA), 0,
        0, 0, 1
    };

    // 构造旋转矩阵 Ry
    float Ry[9] = {
        cos(roE), 0, sin(roE),
        0, 1, 0,
        -sin(roE), 0, cos(roE)
    };
    float z_y[9] = { 0 };

        // Rz * Ry
        z_y[0] = Rz[0] * Ry[0] + Rz[1] * Ry[3] + Rz[2] * Ry[6];
        z_y[1] = Rz[0] * Ry[1] + Rz[1] * Ry[4] + Rz[2] * Ry[7];
        z_y[2] = Rz[0] * Ry[2] + Rz[1] * Ry[5] + Rz[2] * Ry[8];
        z_y[3] = Rz[3] * Ry[0] + Rz[4] * Ry[3] + Rz[5] * Ry[6];
        z_y[4] = Rz[3] * Ry[1] + Rz[4] * Ry[4] + Rz[5] * Ry[7];
        z_y[5] = Rz[3] * Ry[2] + Rz[4] * Ry[5] + Rz[5] * Ry[8];
        z_y[6] = Rz[6] * Ry[0] + Rz[7] * Ry[3] + Rz[8] * Ry[6];
        z_y[7] = Rz[6] * Ry[1] + Rz[7] * Ry[4] + Rz[8] * Ry[7];
        z_y[8] = Rz[6] * Ry[2] + Rz[7] * Ry[5] + Rz[8] * Ry[8];
    float x2[CLUSTER_RAYS];
    float y2[CLUSTER_RAYS];
    float z2[CLUSTER_RAYS];

    for (int i = 0; i < n; i++) {
        // 原始坐标
        float x0 = x[i]+d0;
        float y0 = y[i];
        float z0 = z[i];
        
        // Ry * rotated
        x2[i] = z_y[0] * x0 + z_y[1] * y0 + z_y[2] * z0;
        y2[i] = z_y[3] * x0 + z_y[4] * y0 + z_y[5] * z0;
        z2[i] = z_y[6] * x0 + z_y[7] * y0 + z_y[8] * z0;
     r[i] = sqrt(x2[i] * x2[i] + y2[i] * y2[i] + z2[i] * z2[i]);
    azimuth[i] = atan2(y2[i], x2[i]);
    elevation[i] = atan2(z2[i], sqrt(x2[i] * x2[i] + y2[i] * y2[i]));
        //printf("x[%d] = %.16f\n", i, x[i]);
        //printf("y[%d] = %.16f\n", i, y[i]);
        //printf("z[%d] = %.16f\n", i, z[i]);
    }
}

void DiscrAngleLenEllipsoid(int test,int Num, float d0, float phiA0, float phiE0,
    float sigmax, float sigmay, float sigmaz,
    float* azimuth, float* elevation, float* r) {
    //  print("进入函数");
    // 设置默认值
    if (Num == 0) Num = 1000;
    if (d0 == 0) d0 = 500;
    if (phiA0 == 0) phiA0 = pi / 3;
    if (phiE0 == 0) phiE0 = pi / 6;
    if (sigmax == 0) sigmax = 60;
    if (sigmay == 0) sigmay = 100;
    if (sigmaz == 0) sigmaz = 30;
    // print("设置默认值");
    // 生成随机数
    float x1[CLUSTER_RAYS], y1[CLUSTER_RAYS], z1[CLUSTER_RAYS];
    for (int i = 0; i < Num; i++) {
        x1[i] = NorDis3(0, sigmax);
        if(test==1)
        printf("x1[%d] = %.16f\n", i, x1[i]);
    }
        for (int i = 0; i < Num; i++) {
        y1[i] = NorDis3(0, sigmay);
        if(test==1)
        printf("y1[%d] = %.16f\n", i, y1[i]);
    }
        for (int i = 0; i < Num; i++) {
        z1[i] = NorDis3(0, sigmaz);
        if(test==1)
        printf("z1[%d] = %.16f\n", i, z1[i]);
    }

    rotatePoints(x1, y1, z1,d0, Num, phiA0, -phiE0,azimuth,elevation,r);

}
void DiscrAngleLenEllipsoid222(int test,int Num, float d0, float phiA0, float phiE0,
		float sigmax, float sigmay, float sigmaz,
		float* h_t_track, int tind, float* ddd,
		float* azimuth, float* elevation, float* r) {
    //  print("进入函数");
    // 设置默认值
    // if (Num == 0) Num = 1000;
    // if (d0 == 0) d0 = 500;
    // if (phiA0 == 0) phiA0 = pi / 3;
    // if (phiE0 == 0) phiE0 = pi / 6;
    // if (sigmax == 0) sigmax = 60;
    // if (sigmay == 0) sigmay = 100;
    // if (sigmaz == 0) sigmaz = 30;
    // print("设置默认值");

    // print("NUM");
    // printf("Num = %d\n", Num);
    // 生成随机数
    float x1[CLUSTER_RAYS], y1[CLUSTER_RAYS], z1[CLUSTER_RAYS], ztmp[CLUSTER_RAYS];
    for (int i = 0; i < Num; i++) {
        x1[i] = NorDis3(0, sigmax);
        //printf("x1[%d] = %.16f\n", i, x1[i]);
    }
        for (int i = 0; i < Num; i++) {
        y1[i] = NorDis3(0, sigmay);
       // printf("y1[%d] = %.16f\n", i, y1[i]);
    }
        for (int i = 0; i < Num; i++) {
        ztmp[i] = NorDis3(0, sigmaz);
       // printf("z1[%d] = %.16f\n", i, z1[i]);
    }
    // print("随机数生成");

    // // 随机打乱数组
    // shuffleArray(x1, Num);
    // shuffleArray(y1, Num);
    // shuffleArray(ztmp, Num);
    // print("打乱数组");
    // 旋转点
	rotatePoints_z(test,x1, y1, ztmp,tind,d0, Num, phiA0, -phiE0,z1,azimuth,elevation,r);

        int i_dd=tind;
        for (int i = 0; i < Num; i++) {
        	float dx = h_t_track[i_dd * 3] - x1[i];
        	float dy = h_t_track[i_dd * 3 + 1] - y1[i];
        	float dz = h_t_track[i_dd * 3 + 2] - z1[i];
        ddd[i] = sqrt(dx * dx + dy * dy + dz * dz) / 300000000;
        }
    }




void GenerateParameters(
    int Nc0, float* par_Tsigmax, float* par_Tsigmay, float* par_Tsigmaz,
    float* par_Rsigmax, float* par_Rsigmay, float* par_Rsigmaz) {
    // float* array1,float* array2,float* array3,float* array4,float* array5,float* array6) {

    for (int i = 0; i < Nc0; i++) {
        par_Tsigmax[i] = NorDis3(para.Tsigmax, para.sigmaxvar);
    }
    for (int i = 0; i < Nc0; i++) {
        par_Tsigmay[i] = NorDis3(para.Tsigmay, para.sigmayvar);
    }
    for (int i = 0; i < Nc0; i++) {
        par_Tsigmaz[i] = NorDis3(para.Tsigmaz, para.sigmazvar);
    }
    for (int i = 0; i < Nc0; i++) {
        par_Rsigmax[i] = NorDis3(para.Rsigmax, para.sigmaxvar);
    }
    for (int i = 0; i < Nc0; i++) {
        par_Rsigmay[i] = NorDis3(para.Rsigmay, para.sigmayvar);
    }
    for (int i = 0; i < Nc0; i++) {
        par_Rsigmaz[i] = NorDis3(para.Rsigmaz, para.sigmazvar);
    }
    // GenerateNormalArray(par_Tsigmax, para.Tsigmax, para.sigmaxvar, Nc0);
    // GenerateNormalArray(par_Tsigmay, para.Tsigmay, para.sigmayvar, Nc0);
    // GenerateNormalArray(par_Tsigmaz, para.Tsigmaz, para.sigmazvar, Nc0);

    // // 生成 par.Rsigmax, par.Rsigmay, par.Rsigmaz
    // GenerateNormalArray(par_Rsigmax, para.Rsigmax, para.sigmaxvar, Nc0);
    // GenerateNormalArray(par_Rsigmay, para.Rsigmay, para.sigmayvar, Nc0);
    // GenerateNormalArray(par_Rsigmaz, para.Rsigmaz, para.sigmazvar, Nc0);

}



// 生成指数分布随机数
float Exprnd(float lambda) {
    float u = rand_gen_number[rand_gen_count++];
    return -log(u) * lambda;
}




// 指数滤波函数
void Exp_filter(float* u, int rows, int cols, float corr_d, float D_g,float* filtered_M) {
    if (g_lsp_sparse_enabled &&
        de1soc_model_pl_exp_filter_sparse(u, rows, cols, corr_d, D_g,
                                          filtered_M,
                                          g_lsp_needed_cells) == 0)
        return;
    if (!g_lsp_sparse_enabled &&
        de1soc_model_pl_exp_filter(u, rows, cols, corr_d, D_g,
                                  filtered_M) == 0)
        return;
    int m = rows;
    int n = cols;
    int corr_num = ceil(corr_d / D_g);
    /*
     * The original Vitis implementation recalculated the same radial
     * sqrt/exp coefficient for every pixel in every LSP plane.  With the
     * production 200x200 grid and radius four that performs about 38.9
     * million redundant transcendental evaluations across the twelve
     * filter calls.  The coefficient depends only on (ii-i,jj-j), so cache
     * it once per call.  The pixel/window traversal and floating-point
     * accumulation order below remain unchanged.
     */
    int kernel_width = 2 * corr_num + 1;

    if (corr_num > 8 || rows > (int)CHANNEL_MODEL_GRID_ROWS ||
        cols > (int)CHANNEL_MODEL_GRID_COLS) {
        /* The authoritative configuration uses four.  Refuse silent memory
         * corruption if a future configuration exceeds this bounded kernel. */
        return;
    }
    if (exp_filter_cached_rows != rows ||
        exp_filter_cached_cols != cols ||
        exp_filter_cached_corr_num != corr_num ||
        exp_filter_cached_corr_d != corr_d ||
        exp_filter_cached_D_g != D_g) {
        for (int di = -corr_num; di <= corr_num; ++di) {
            for (int dj = -corr_num; dj <= corr_num; ++dj) {
                float d = sqrt(di * di + dj * dj);
                exp_filter_weight_lut[(di + corr_num) * kernel_width +
                                      (dj + corr_num)] =
                    exp(-d / corr_d * D_g);
            }
        }
        /* Edge normalization is identical for every LSP plane. Preserve the
         * original ii/jj accumulation order, but calculate each denominator
         * once per model job instead of twelve times. */
        for (int i = 0; i < m; ++i) {
            for (int j = 0; j < n; ++j) {
                float sum_a = 0.0f;
                for (int ii = i - corr_num; ii <= i + corr_num; ++ii) {
                    for (int jj = j - corr_num; jj <= j + corr_num; ++jj) {
                        if (ii < 0 || ii > (m - 1) ||
                            jj < 0 || jj > (n - 1))
                            continue;
                        sum_a += exp_filter_weight_lut[
                            (ii - i + corr_num) * kernel_width +
                            (jj - j + corr_num)];
                    }
                }
                exp_filter_sum_a_lut[i * n + j] = sum_a;
            }
            /* Yield at a coarse row cadence while constructing the shared
             * normalization table.  This keeps the no-OS Ethernet and VGA
             * progress UI alive without perturbing the numerical loop. */
            if ((i & 31) == 31)
                de1soc_model_progress_hook();
        }
        exp_filter_cached_rows = rows;
        exp_filter_cached_cols = cols;
        exp_filter_cached_corr_num = corr_num;
        exp_filter_cached_corr_d = corr_d;
        exp_filter_cached_D_g = D_g;
    }

    for (int i = 0; i < m; i++) {
        // printf("i = %d\n",i);
        for (int j = 0; j < n; j++) {
            if (g_lsp_sparse_enabled && !g_lsp_needed_cells[i * n + j])
                continue;
            // float sum_w = 0.0;
            float sum_M = 0.0;
            for (int ii = i - corr_num; ii <= i + corr_num; ii++) {
                // printf("ii = %d\n",ii);
                for (int jj = j - corr_num; jj <= j + corr_num; jj++) {
                    // printf("jj = %d\n",jj);
                    if (ii < 0 || ii > (m - 1) || jj < 0 || jj > (n - 1)) {
                        continue;
                    }

                    float w =
                        exp_filter_weight_lut[
                            (ii - i + corr_num) * kernel_width +
                            (jj - j + corr_num)];

                    sum_M += w * u[ii*n + jj];
                }
            }
            float sum_a = exp_filter_sum_a_lut[i*n + j];
            //归一化
            if (sum_a!= 0) {
                filtered_M[i*n + j] = sum_M / sum_a;
            }
            // else {
            //     filtered_M[i*n + j] = 0.0;
            // }
            // printf("filtered_M.data[%d][%d] = %.16f\n", i,j,filtered_M.data[i][j]);
        }
        /* Exp_filter dominates the ARM runtime.  The original code only
         * yielded between whole model stages, which made the display look
         * frozen for several seconds.  A 32-row cadence keeps polling
         * overhead small while retaining visible progress and UDP service. */
        if ((i & 31) == 31)
            de1soc_model_progress_hook();
    }

}

//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
// 高度相关矩阵生成函数
void Corr_Altitudes(float* LSP_l, float* LSP_h,int rows, int cols, int num, float* Corr_M) {
    if (g_lsp_sparse_enabled &&
        de1soc_model_pl_corr_altitudes_sparse(
            LSP_l, LSP_h, rows, cols, num, Corr_M,
            g_lsp_needed_cells) == 0)
        return;
    if (!g_lsp_sparse_enabled &&
        de1soc_model_pl_corr_altitudes(LSP_l, LSP_h, rows, cols, num,
                                      Corr_M) == 0)
        return;
    int m = rows;
    int n = cols;


    for (int i = 0; i < m; i++) {
       for (int j = 0; j < n; j++) {
            if (g_lsp_sparse_enabled && !g_lsp_needed_cells[i * n + j])
                continue;
            for (int k = 0; k < num; k++) {
                float weight_h = (float)(k) / (num - 1);
                float weight_l = (float)(num - 1 - k) / (num - 1);
                // printf("weight_h = %.16f\n", weight_h);
                // printf("weight_l = %.16f\n", weight_l);
                Corr_M[i*n*num + j*num + k] = LSP_h[i*n + j]* weight_h + LSP_l[i*n + j] * weight_l;
            }
        }
    }
}

//复数 × 复数
complex complex_mul_comp(complex comp1, complex comp2) {
    complex res;
    res.real = comp1.real * comp2.real - comp1.image * comp2.image;

    res.image = comp1.real * comp2.image + comp1.image * comp2.real;
    return res;
}
//复数*实数
complex complex_mul_x(complex comp1, float x) {
    complex res;
    res.real = comp1.real * x;

    res.image =comp1.image *x;
    return res;
}
complex complex_add(complex comp1, complex comp2) {
    complex res;
    res.real = comp1.real + comp2.real;  // 实部相加
    res.image = comp1.image + comp2.image;  // 虚部相加
    return res;
}
//复数求模
float complex_mod(complex c) {
    return c.real * c.real + c.image * c.image;
}
// 泊松分布随机数生成函数
float He[41];

static int uart_try_getchar(char *out)
{
#if defined(STDIN_BASEADDRESS)
    if (XUartPs_IsReceiveData(STDIN_BASEADDRESS)) {
        *out = (char)XUartPs_RecvByte(STDIN_BASEADDRESS);
        return 1;
    }
#elif defined(XPAR_XUARTPS_0_BASEADDR)
    if (XUartPs_IsReceiveData(XPAR_XUARTPS_0_BASEADDR)) {
        *out = (char)XUartPs_RecvByte(XPAR_XUARTPS_0_BASEADDR);
        return 1;
    }
#elif defined(XPAR_PS7_UART_0_BASEADDR)
    if (XUartPs_IsReceiveData(XPAR_PS7_UART_0_BASEADDR)) {
        *out = (char)XUartPs_RecvByte(XPAR_PS7_UART_0_BASEADDR);
        return 1;
    }
#endif
    (void)out;
    return 0;
}

static int wait_for_config_line(int *tp,
                                int *le,
                                int *sr,
                                int *r_speed,
                                int *t_speed,
                                int *t_tp,
                                int *num_col,
                                int *Nc0,
                                int *fc)
{
    char line[128];
    int pos = 0;
    char ch;

    printf("--- Zynq UAV Parameter Configuration ---\n");
    printf("Send 9 ints: tp le sr r_speed t_speed t_tp num_col Nc0 fc\n");
    fflush(stdout);

    while (1) {
        eth_bulk_poll();
        if (!uart_try_getchar(&ch)) {
            continue;
        }
        if (ch == '\r' || ch == '\n') {
            if (pos == 0) {
                continue;
            }
            line[pos] = '\0';
            if (sscanf(line, "%d %d %d %d %d %d %d %d %d",
                       tp, le, sr, r_speed, t_speed, t_tp, num_col, Nc0, fc) == 9) {
                printf("\n--- Configuration Updated ---\n");
                printf("tp:%d, le:%d, sr:%d, r_speed:%d, t_speed:%d, t_tp:%d\n,num_col:%d\n,Nc0:%d\n,fc:%d\n",
                       *tp, *le, *sr, *r_speed, *t_speed, *t_tp, *num_col, *Nc0, *fc);
                fflush(stdout);
                return 1;
            }
            printf("CONFIG_PARSE_ERROR: %s\n", line);
            printf("Send 9 ints: tp le sr r_speed t_speed t_tp num_col Nc0 fc\n");
            fflush(stdout);
            pos = 0;
            continue;
        }
        if (pos < (int)sizeof(line) - 1) {
            line[pos++] = ch;
        } else {
            pos = 0;
            printf("CONFIG_LINE_TOO_LONG\n");
            fflush(stdout);
        }
    }
}

static void run_channel_convolution_demo(complex H_in[MAX_TIME][220],
                                         float D_in[MAX_TIME][220],
                                         int num_snapshots,
                                         int num_paths,
                                         float fs_signal_hz,
                                         int serial_dump)
{
    enum {
        DEMO_SPS = 8,
        DEMO_SYMBOLS_PER_SNAPSHOT = 64,
        DEMO_MAX_SNAPSHOTS = 40,
        DEMO_MAX_PATHS = 80,
        DEMO_MAX_DELAY_SAMPLES = 4096,
        DEMO_MAX_PRINT_SAMPLES = 24576
    };

    int use_snapshots = num_snapshots < DEMO_MAX_SNAPSHOTS ? num_snapshots : DEMO_MAX_SNAPSHOTS;
    int use_paths = num_paths < DEMO_MAX_PATHS ? num_paths : DEMO_MAX_PATHS;
    int samples_per_snapshot = DEMO_SPS * DEMO_SYMBOLS_PER_SNAPSHOT;
    int x_len = use_snapshots * samples_per_snapshot;

    static float x[DEMO_MAX_SNAPSHOTS * DEMO_SPS * DEMO_SYMBOLS_PER_SNAPSHOT];
    static ch_complex_t h[DEMO_MAX_SNAPSHOTS * DEMO_MAX_PATHS];
    static float d[DEMO_MAX_SNAPSHOTS * DEMO_MAX_PATHS];
    static ch_complex_t y[DEMO_MAX_SNAPSHOTS * DEMO_SPS * DEMO_SYMBOLS_PER_SNAPSHOT + DEMO_MAX_DELAY_SAMPLES];

    if (use_snapshots <= 0 || use_paths <= 0) {
        printf("CONV_DEMO_ERROR invalid snapshot/path count\n");
        return;
    }
    if (fs_signal_hz <= 0.0f) {
        printf("CONV_DEMO_ERROR invalid fs\n");
        return;
    }

    unsigned int lfsr = 0xA5u;
    int num_symbols = x_len / DEMO_SPS;
    for (int symbol_idx = 0; symbol_idx < num_symbols; symbol_idx++) {
        int bit = (int)(lfsr & 1u);
        unsigned int feedback = ((lfsr >> 0) ^ (lfsr >> 2) ^ (lfsr >> 3) ^ (lfsr >> 4)) & 1u;
        lfsr = (lfsr >> 1) | (feedback << 7);
        for (int k = 0; k < DEMO_SPS; k++) {
            x[symbol_idx * DEMO_SPS + k] = bit ? 1.0f : 0.0f;
        }
    }

    for (int i = 0; i < (int)(sizeof(y) / sizeof(y[0])); i++) {
        y[i].real = 0.0f;
        y[i].imag = 0.0f;
    }

    for (int t = 0; t < use_snapshots; t++) {
        float min_delay = 1.0f;
        int has_valid_delay = 0;

        for (int c = 0; c < use_paths; c++) {
            float dt = D_in[t][c];
            complex ht = H_in[t][c];
            if (isfinite(dt) && dt > 0.0f && dt < 1.0f &&
                isfinite(ht.real) && isfinite(ht.image) &&
                (ht.real != 0.0f || ht.image != 0.0f)) {
                if (!has_valid_delay || dt < min_delay) {
                    min_delay = dt;
                    has_valid_delay = 1;
                }
            }
        }

        for (int c = 0; c < use_paths; c++) {
            int idx = t * use_paths + c;
            h[idx].real = H_in[t][c].real;
            h[idx].imag = H_in[t][c].image;
            d[idx] = has_valid_delay ? (D_in[t][c] - min_delay) : D_in[t][c];
        }
    }

    ch_conv_info_t conv_info;
    int y_len = (int)(sizeof(y) / sizeof(y[0]));
    int rc = channel_convolve_segmented_real_input(x, x_len, samples_per_snapshot,
                                                   h, d, use_snapshots, use_paths,
                                                   fs_signal_hz, y, y_len, &conv_info);
    if (rc != 0) {
        printf("CONV_DEMO_ERROR rc=%d\n", rc);
        return;
    }
    eth_bulk_set_ps_conv((const eth_complex_t *)y, y_len);
    if (!serial_dump) {
        printf("ETH_PS_CONV_READY y_len=%d snapshots=%d x_len=%d sps=%d max_delay=%d used_paths=%d\n",
               y_len, use_snapshots, x_len, samples_per_snapshot,
               conv_info.max_delay_samples, conv_info.used_paths);
        fflush(stdout);
        return;
    }

    int first_nonzero = -1;
    int last_nonzero = -1;
    for (int i = 0; i < y_len; i++) {
        if (fabsf(y[i].real) > 1.0e-12f || fabsf(y[i].imag) > 1.0e-12f) {
            if (first_nonzero < 0) {
                first_nonzero = i;
            }
            last_nonzero = i;
        }
    }
    int y_print_start = first_nonzero >= 0 ? first_nonzero : 0;
    if (y_print_start > 8) {
        y_print_start -= 8;
    }
    int y_print_end = y_print_start + DEMO_MAX_PRINT_SAMPLES;
    if (y_print_end > y_len) {
        y_print_end = y_len;
    }

    printf("CONV_DEMO_START\n");
    printf("snapshots=%d paths=%d x_len=%d y_len=%d fs=%.0f max_delay=%d used_paths=%d first_y=%d last_y=%d\n",
           use_snapshots, use_paths, x_len, y_len, fs_signal_hz,
           conv_info.max_delay_samples, conv_info.used_paths, first_nonzero, last_nonzero);
    printf("X_FIRST\n");
    for (int i = 0; i < x_len && i < DEMO_MAX_PRINT_SAMPLES; i++) {
        printf("x[%d]=%.6f\n", i, x[i]);
    }
    printf("Y_FIRST\n");
    for (int i = y_print_start; i < y_print_end; i++) {
        printf("y[%d]=%.9f %.9f\n", i, y[i].real, y[i].imag);
    }
    printf("CONV_DEMO_END\n");
    fflush(stdout);
}
static void run_pl_channel_convolution_demo(complex H_in[MAX_TIME][220],
                                            float D_in[MAX_TIME][220],
                                            int num_snapshots,
                                            int num_paths,
                                            float fs_signal_hz,
                                            int serial_dump)
{
    enum {
        DEMO_SPS = 8,
        DEMO_SYMBOLS_PER_SNAPSHOT = 64,
        PL_DEMO_MAX_SNAPSHOTS = 40,
        PL_DEMO_HW_BATCH_SNAPSHOTS = 4,
        PL_DEMO_MAX_PATHS = 80,
        PL_DEMO_MAX_DELAY_SAMPLES = 4096,
        PL_DEMO_MAX_PRINT_SAMPLES = 24576
    };

    int use_snapshots = num_snapshots < PL_DEMO_MAX_SNAPSHOTS ? num_snapshots : PL_DEMO_MAX_SNAPSHOTS;
    int use_paths = num_paths < PL_DEMO_MAX_PATHS ? num_paths : PL_DEMO_MAX_PATHS;
    int samples_per_snapshot = DEMO_SPS * DEMO_SYMBOLS_PER_SNAPSHOT;
    int x_len = use_snapshots * samples_per_snapshot;

    static float x[PL_DEMO_MAX_SNAPSHOTS * DEMO_SPS * DEMO_SYMBOLS_PER_SNAPSHOT];
    static ch_complex_t h[PL_DEMO_MAX_SNAPSHOTS * PL_DEMO_MAX_PATHS];
    static float d_raw[PL_DEMO_MAX_SNAPSHOTS * PL_DEMO_MAX_PATHS];
    static float d_rel[PL_DEMO_MAX_SNAPSHOTS * PL_DEMO_MAX_PATHS];
    static ch_complex_t y_ref[PL_DEMO_MAX_SNAPSHOTS * DEMO_SPS * DEMO_SYMBOLS_PER_SNAPSHOT + PL_DEMO_MAX_DELAY_SAMPLES];
    static ch_complex_t y_pl[PL_DEMO_MAX_SNAPSHOTS * DEMO_SPS * DEMO_SYMBOLS_PER_SNAPSHOT + PL_DEMO_MAX_DELAY_SAMPLES];
    static ch_complex_t h_batch[PL_DEMO_HW_BATCH_SNAPSHOTS * PL_DEMO_MAX_PATHS];
    static float d_batch[PL_DEMO_HW_BATCH_SNAPSHOTS * PL_DEMO_MAX_PATHS];
    static ch_complex_t y_batch[PL_DEMO_HW_BATCH_SNAPSHOTS * DEMO_SPS * DEMO_SYMBOLS_PER_SNAPSHOT + PL_DEMO_MAX_DELAY_SAMPLES];

    if (use_snapshots <= 0 || use_paths <= 0) {
        printf("PL_CONV_DEMO_ERROR invalid snapshot/path count\n");
        return;
    }
    if (fs_signal_hz <= 0.0f) {
        printf("PL_CONV_DEMO_ERROR invalid fs\n");
        return;
    }

    unsigned int lfsr = 0xA5u;
    int num_symbols = x_len / DEMO_SPS;
    for (int symbol_idx = 0; symbol_idx < num_symbols; symbol_idx++) {
        int bit = (int)(lfsr & 1u);
        unsigned int feedback = ((lfsr >> 0) ^ (lfsr >> 2) ^ (lfsr >> 3) ^ (lfsr >> 4)) & 1u;
        lfsr = (lfsr >> 1) | (feedback << 7);
        for (int k = 0; k < DEMO_SPS; k++) {
            x[symbol_idx * DEMO_SPS + k] = bit ? 1.0f : 0.0f;
        }
    }

    for (int i = 0; i < (int)(sizeof(y_ref) / sizeof(y_ref[0])); i++) {
        y_ref[i].real = 0.0f;
        y_ref[i].imag = 0.0f;
        y_pl[i].real = 0.0f;
        y_pl[i].imag = 0.0f;
    }

    for (int t = 0; t < use_snapshots; t++) {
        float min_delay = 1.0f;
        int has_valid_delay = 0;

        for (int c = 0; c < use_paths; c++) {
            float dt = D_in[t][c];
            complex ht = H_in[t][c];
            if (isfinite(dt) && dt > 0.0f && dt < 1.0f &&
                isfinite(ht.real) && isfinite(ht.image) &&
                (ht.real != 0.0f || ht.image != 0.0f)) {
                if (!has_valid_delay || dt < min_delay) {
                    min_delay = dt;
                    has_valid_delay = 1;
                }
            }
        }

        for (int c = 0; c < use_paths; c++) {
            int idx = t * use_paths + c;
            h[idx].real = H_in[t][c].real;
            h[idx].imag = H_in[t][c].image;
            d_raw[idx] = D_in[t][c];
            d_rel[idx] = has_valid_delay ? (D_in[t][c] - min_delay) : D_in[t][c];
        }
    }

    ch_conv_info_t ref_info;
    pl_conv_stats_t pl_stats;
    memset(&pl_stats, 0, sizeof(pl_stats));
    int y_len = (int)(sizeof(y_ref) / sizeof(y_ref[0]));

    int rc_ref = channel_convolve_segmented_real_input(x, x_len, samples_per_snapshot,
                                                       h, d_rel, use_snapshots, use_paths,
                                                       fs_signal_hz, y_ref, y_len, &ref_info);
    if (rc_ref != 0) {
        printf("PL_CONV_DEMO_ERROR ps_ref_rc=%d\n", rc_ref);
        return;
    }

    for (int batch_start = 0; batch_start < use_snapshots; batch_start += PL_DEMO_HW_BATCH_SNAPSHOTS) {
        int batch_snapshots = use_snapshots - batch_start;
        int batch_x_len;
        int batch_y_len;
        int global_y_offset;
        pl_conv_stats_t batch_stats;

        if (batch_snapshots > PL_DEMO_HW_BATCH_SNAPSHOTS) {
            batch_snapshots = PL_DEMO_HW_BATCH_SNAPSHOTS;
        }

        for (int t = 0; t < batch_snapshots; t++) {
            for (int c = 0; c < use_paths; c++) {
                int src_idx = (batch_start + t) * use_paths + c;
                int dst_idx = t * use_paths + c;
                h_batch[dst_idx] = h[src_idx];
                d_batch[dst_idx] = d_raw[src_idx];
            }
        }

        batch_x_len = batch_snapshots * samples_per_snapshot;
        batch_y_len = batch_x_len + PL_DEMO_MAX_DELAY_SAMPLES;
        if (batch_y_len > (int)(sizeof(y_batch) / sizeof(y_batch[0]))) {
            batch_y_len = (int)(sizeof(y_batch) / sizeof(y_batch[0]));
        }

        int rc_pl = pl_channel_convolve_segmented_q15(&x[batch_start * samples_per_snapshot],
                                                      h_batch, d_batch,
                                                      batch_snapshots, use_paths,
                                                      samples_per_snapshot, fs_signal_hz,
                                                      y_batch, batch_y_len, &batch_stats);
        if (rc_pl != 0) {
            printf("PL_CONV_DEMO_ERROR pl_rc=%d batch_start=%d batch_snapshots=%d\n",
                   rc_pl, batch_start, batch_snapshots);
            if (rc_pl == -20) {
                printf("PL_CONV_DEMO_ERROR hardware base address macro not found; connect/package PL IP and update hardware platform\n");
            } else if (rc_pl == -21) {
                printf("PL_CONV_DEMO_ERROR dedicated PL DMA macro not found; export updated hardware platform and rebuild BSP\n");
            }
            fflush(stdout);
            return;
        }

        global_y_offset = batch_start * samples_per_snapshot;
        for (int i = 0; i < batch_y_len && global_y_offset + i < y_len; i++) {
            y_pl[global_y_offset + i].real += y_batch[i].real;
            y_pl[global_y_offset + i].imag += y_batch[i].imag;
        }

        pl_stats.used_paths += batch_stats.used_paths;
        pl_stats.invalid_paths += batch_stats.invalid_paths;
        pl_stats.clipped_delay_paths += batch_stats.clipped_delay_paths;
        if (batch_stats.max_delay_samples > pl_stats.max_delay_samples) {
            pl_stats.max_delay_samples = batch_stats.max_delay_samples;
        }
        if (batch_stats.h_scale > pl_stats.h_scale) {
            pl_stats.h_scale = batch_stats.h_scale;
        }

        printf("PL_CONV_BATCH start=%d snapshots=%d x_len=%d y_len=%d used_paths=%d max_delay=%d\n",
               batch_start, batch_snapshots, batch_x_len, batch_y_len,
               batch_stats.used_paths, batch_stats.max_delay_samples);
        if (serial_dump) {
            fflush(stdout);
        }
    }

    pl_channel_compare_outputs(y_ref, y_pl, y_len, &pl_stats);
    eth_bulk_set_ps_conv((const eth_complex_t *)y_ref, y_len);
    eth_bulk_set_pl_conv((const eth_complex_t *)y_pl, y_len);
    if (!serial_dump) {
        printf("ETH_PL_CONV_READY y_len=%d snapshots=%d x_len=%d sps=%d max_delay=%d used_paths=%d max_abs_err=%.9e rmse=%.9e nmse_db=%.3f\n",
               y_len, use_snapshots, x_len, samples_per_snapshot,
               pl_stats.max_delay_samples, pl_stats.used_paths,
               pl_stats.max_abs_err, pl_stats.rmse, pl_stats.nmse_db);
        fflush(stdout);
        return;
    }

    int first_nonzero = -1;
    int last_nonzero = -1;
    for (int i = 0; i < y_len; i++) {
        if (fabsf(y_pl[i].real) > 1.0e-12f || fabsf(y_pl[i].imag) > 1.0e-12f) {
            if (first_nonzero < 0) {
                first_nonzero = i;
            }
            last_nonzero = i;
        }
    }
    int y_print_start = first_nonzero >= 0 ? first_nonzero : 0;
    if (y_print_start > 8) {
        y_print_start -= 8;
    }
    int y_print_end = y_print_start + PL_DEMO_MAX_PRINT_SAMPLES;
    if (y_print_end > y_len) {
        y_print_end = y_len;
    }

    printf("PL_CONV_DEMO_START\n");
    printf("snapshots=%d paths=%d x_len=%d y_len=%d fs=%.0f max_delay=%d used_paths=%d first_y=%d last_y=%d\n",
           use_snapshots, use_paths, x_len, y_len, fs_signal_hz,
           pl_stats.max_delay_samples, pl_stats.used_paths, first_nonzero, last_nonzero);
    printf("q15_scale=%.9f invalid_paths=%d clipped_delay_paths=%d ref_used_paths=%d ref_max_delay=%d\n",
           pl_stats.h_scale, pl_stats.invalid_paths, pl_stats.clipped_delay_paths,
           ref_info.used_paths, ref_info.max_delay_samples);
    printf("max_abs_err=%.9e rmse=%.9e nmse_db=%.3f\n",
           pl_stats.max_abs_err, pl_stats.rmse, pl_stats.nmse_db);
    printf("X_FIRST\n");
    for (int i = 0; i < x_len && i < PL_DEMO_MAX_PRINT_SAMPLES; i++) {
        printf("x[%d]=%.6f\n", i, x[i]);
    }
    printf("Y_FIRST\n");
    for (int i = y_print_start; i < y_print_end; i++) {
        printf("y[%d]=%.9f %.9f\n", i, y_pl[i].real, y_pl[i].imag);
    }
    printf("PL_CONV_DEMO_END\n");
    fflush(stdout);
}
    //////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
    // //////////////////////////////////////////////
int channel_model_generate_vitis(
    const struct channel_model_config *config,
    struct channel_model_output *output)
{
    if (config == NULL || output == NULL ||
        config->track_length <= 0 || config->sample_rate <= 0 ||
        config->receiver_track_type < 0 ||
        config->receiver_track_type > 4 ||
        config->transmitter_track_type < 0 ||
        config->transmitter_track_type > 4 ||
        config->output_paths <= 0 ||
        (uint32_t)config->output_paths > CHANNEL_MODEL_MAX_PATHS ||
        config->initial_clusters <= 0 ||
        (uint32_t)config->initial_clusters >
            CHANNEL_MODEL_INITIAL_CLUSTERS ||
        config->carrier_frequency_hz <= 0 ||
        (uint32_t)(config->track_length * config->sample_rate + 1) >
            CHANNEL_MODEL_MAX_SNAPSHOTS)
        return -1;

    /*
     * The DE1-SoC runtime owns Ethernet and platform initialization. Reset the
     * deterministic random streams here so their consumption order remains
     * identical to a fresh run of the authoritative Vitis application.
     */
    randn_gen_count = 0;
    rand_gen_count = 0;
    reset_channel_model_working_state();
    printf("CHDBG: init DMA begin\n");
    fflush(stdout);
    CfgPtr = XAxiDma_LookupConfig(DMA_DEV_ID);
    if (init_dma_checked(&AxiDma, CfgPtr, "CORDIC DMA") != XST_SUCCESS) {
        printf("CHDBG: init DMA failed\n");
        fflush(stdout);
        return XST_FAILURE;
    }
    printf("CHDBG: init DMA done\n");
    fflush(stdout);
#ifdef PL_DMA_DEV_ID
    PlCfgPtr = XAxiDma_LookupConfig(PL_DMA_DEV_ID);
    if (init_dma_checked(&PlAxiDma, PlCfgPtr, "PL convolution DMA") != XST_SUCCESS) {
        printf("WARN: PL convolution DMA init failed\n");
    }
#endif
   // print("参数导入……\n");
    int tp = config->receiver_track_type;
    int le = config->track_length;
    int sr = config->sample_rate;
    int r_speed = config->receiver_speed;
    int t_speed = config->transmitter_speed;
    int t_tp = config->transmitter_track_type;
    int num_col = config->output_paths;
    int Nc0 = config->initial_clusters;
    int fc = config->carrier_frequency_hz;
    printf("CHDBG: config parsed\n");
    fflush(stdout);
//    int tp=03;//接收轨迹类型
//    int le=20;//采样时间
//    int sr=2;//采样率
//    int r_speed=1;//速度
//    int t_speed=5;//速度
//    int t_tp=04;//发送轨迹
    init_parameters(tp,le,sr,r_speed,t_speed,t_tp,fc);
    printf("CHDBG: init_parameters done\n");
    fflush(stdout);
    chdbg("track setup begin");



    ///////////////生成轨迹///////////////////////////////////////////////
    // 定义接收机和发射机的轨迹参数
    float r_ini_pos[3] = { para.r_ini_pos[0], para.r_ini_pos[1], para.r_ini_pos[2] };
    float r_ini_dir[3] = { para.r_ini_dir[0], para.r_ini_dir[1], para.r_ini_dir[2] };
    float t_ini_pos[3] = { para.t_ini_pos[0], para.t_ini_pos[1], para.t_ini_pos[2] };
    float t_ini_dir[3] = { para.t_ini_dir[0], para.t_ini_dir[1], para.t_ini_dir[2] };

    // 计算轨迹点数和分配内存
    int r_num_points = ceil(para.r_track_length * para.r_samp_rate)+1 ;

    int t_num_points = ceil(para.t_track_length * para.t_samp_rate)+1 ;
    printf("CHDBG: points r=%d t=%d square=%d,%d altitudes=%d\n",
           r_num_points, t_num_points, para.square[0], para.square[1], para.altitudes);
    fflush(stdout);
    float t_track[t_num_points * 3];
    float r_track[r_num_points * 3];
    // 生成接收机轨迹
    generate_uav_track(para.r_track_type, para.r_track_length, para.r_speed, para.r_accel, r_ini_pos, r_ini_dir, para.r_samp_rate, r_track);
    generateh(r_num_points, para.r_samp_rate, r_track, He);
    chdbg("rx track done");
//    for(int i=0;i<r_num_points;i++){
//    	printf("r_track[%d]=%f\n",i,r_track[i]);
//    }
//    for(int i=0;i<r_num_points;i++){
//        	printf("H[%d]=%f\n",i,H[i]);
//    }
    // 生成发射机轨迹
    for(int i=0;i<r_num_points;i++){
    	r_track[i*3+2]=He[i]+10;
    }
    generate_uav_track(para.t_track_type, para.t_track_length, para.t_speed, para.t_accel, t_ini_pos, t_ini_dir, para.t_samp_rate, t_track);
    chdbg("tx track done");
    memset(g_lsp_needed_cells, 0, sizeof(g_lsp_needed_cells));
    memset(g_lsp_input_cells, 0, sizeof(g_lsp_input_cells));
    for (int point = 0; point < t_num_points; ++point) {
        int grid_x = (int)ceil(t_track[point * 3] / para.D_g) - 1;
        int grid_y = (int)ceil(t_track[point * 3 + 1] / para.D_g) - 1;
        if (grid_x >= 0 && grid_x < para.square[1] &&
            grid_y >= 0 && grid_y < para.square[0])
            g_lsp_needed_cells[grid_y * para.square[1] + grid_x] = 1u;
    }
    for (int grid_y = 0; grid_y < para.square[0]; ++grid_y) {
        for (int grid_x = 0; grid_x < para.square[1]; ++grid_x) {
            if (!g_lsp_needed_cells[grid_y * para.square[1] + grid_x])
                continue;
            for (int dy = -4; dy <= 4; ++dy) {
                for (int dx = -4; dx <= 4; ++dx) {
                    int source_y = grid_y + dy;
                    int source_x = grid_x + dx;
                    if (source_y >= 0 && source_y < para.square[0] &&
                        source_x >= 0 && source_x < para.square[1])
                        g_lsp_input_cells[source_y * para.square[1] +
                                          source_x] = 1u;
                }
            }
        }
    }
    g_lsp_input_count = 0;
    for (int cell = 0; cell < para.square[0] * para.square[1]; ++cell) {
        if (g_lsp_input_cells[cell])
            g_lsp_input_indices[g_lsp_input_count++] = (uint16_t)cell;
    }
    g_lsp_sparse_enabled = 1;
//    for(int i=0;i<r_num_points;i++){
//    	printf("t_track[%d]=%f\n",i,t_track[i]);
//    }
//    for(int i=0;i<r_num_points;i++){
//    	printf("r_track[%d]=%f\n",i,r_track[i]);
//    }
//    // //////////////////////////////////////////
    // 生成Rician因子
    chdbg("K input alloc begin");
    float *K_ricean_db_l_input = g_K_ricean_db_l_input;
    float *K_ricean_db_h_input = g_K_ricean_db_h_input;

    int lsp_grid_total = para.square[0] * para.square[1];
    int random_base = randn_gen_count;
    randn_gen_count += lsp_grid_total;
    for (int entry = 0; entry < g_lsp_input_count; ++entry) {
            int i = g_lsp_input_indices[entry];
            if ((entry & 63) == 0) eth_poll_periodic();
            // 计算K_ricean_db_h
            float random_value = randn_gen_number[random_base + i];
            float temp_K_ricean_h = -14.72 + 22.5 * log10(100) + 6.98 * exp(-0.01659 * 100) * random_value;
            K_ricean_db_h_input[i] = temp_K_ricean_h;
         // printf("K_ricean_db_l_input[%d] = %.16f\n", i, K_ricean_db_l_input[i]);
        // }
    }
    random_base = randn_gen_count;
    randn_gen_count += lsp_grid_total;
    for (int entry = 0; entry < g_lsp_input_count; ++entry) {
            int i = g_lsp_input_indices[entry];
            if ((entry & 63) == 0) eth_poll_periodic();
            // 计算K_ricean_db_l
            float random_value = randn_gen_number[random_base + i];
            float temp_K_ricean_l = -14.72 + 22.5 * log10(10) + 6.98 * exp(-0.01659 * 10) * random_value;
            K_ricean_db_l_input[i] = temp_K_ricean_l;
            // printf("K_ricean_db_l_input[%d] = %.16f\n", i, K_ricean_db_l_input[i]);
        // }
    }
    

    
    // 应用指数滤波
    chdbg("K input done");
    float *K_ricean_db_l = g_K_ricean_db_l;
    float *K_ricean_db_h = g_K_ricean_db_h;
    chdbg("K filter begin");
    Exp_filter(K_ricean_db_l_input,para.square[0], para.square[1], para.Corr_distance, para.D_g,K_ricean_db_l);
    Exp_filter(K_ricean_db_h_input,para.square[0], para.square[1], para.Corr_distance, para.D_g,K_ricean_db_h);
    chdbg("K filter done");
    // 已验证
     for (int i = 0; i < 3;i++){
     	 for(int j=0;j<para.square[1];j++){
//         printf("K_ricean_db_l[%d] = %.16f\n",i,K_ricean_db_l[i]);
        // printf("K_ricean_db_h[%d][%d] = %.16f\n",i,j,K_ricean_db_h[i*200+j]);
     }
}
    // print("K-滤波已生成\n");
    // 计算高度相关矩阵
    chdbg("K altitude alloc begin");
    float *K_ricean_db = g_K_ricean_db;
    chdbg("K altitude begin");
    Corr_Altitudes(K_ricean_db_l, K_ricean_db_h, para.square[0], para.square[1],para.altitudes, K_ricean_db);
    float *K_ricean_lin = g_K_ricean_lin;
    /*
     * K_ricean_lin is consumed only at the transmitter trajectory voxels
     * during the two H-normalisation passes below.  The former sparse path
     * still evaluated all 20 altitude layers for every visited XY cell.  On
     * Cortex-A9 soft-float powf dominates the complete model runtime, while
     * nineteen of those results are normally never read.
     *
     * Evaluate each actually referenced 3-D voxel exactly once.  Keep the
     * original powf expression and its operand order so the generated H is
     * bit-identical to the MATLAB/Vitis reference; this is a reachability
     * optimisation, not a numerical approximation.
     */
    int k_voxel_indices[t_num_points];
    int k_voxel_count = 0;
    for (int point = 0; point < t_num_points; ++point) {
        int grid_x = (int)ceil(t_track[point * 3] / para.D_g) - 1;
        int grid_y = (int)ceil(t_track[point * 3 + 1] / para.D_g) - 1;
        int grid_z = (int)ceil(t_track[point * 3 + 2] /
                               para.delet_altitude) - 1;
        if (grid_x < 0 || grid_x >= para.square[1] ||
            grid_y < 0 || grid_y >= para.square[0] ||
            grid_z < 0 || grid_z >= para.altitudes)
            continue;

        int voxel = (grid_y * para.square[1] + grid_x) * para.altitudes +
                    grid_z;
        int seen = 0;
        for (int prior = 0; prior < k_voxel_count; ++prior) {
            if (k_voxel_indices[prior] == voxel) {
                seen = 1;
                break;
            }
        }
        if (seen)
            continue;

        k_voxel_indices[k_voxel_count++] = voxel;
        eth_poll_periodic();
        K_ricean_lin[voxel] = powf(10.0f, K_ricean_db[voxel] / 10.0f);
    }
    chdbg("K altitude done");

    //已验证
    // for (int i = 0; i < para.square[0] * para.square[1] * para.altitudes; i++) {
    //     printf("K_ricean_db[%d] = %.16f\n",i,K_ricean_db[i]);
    // } 
    // print("K-高度相关矩阵已生成\n");
    // // // ////////////////////////////
// printf("randn_gen_count = %.d\n",randn_gen_count);
/////////////////////////////////////////////////////
    //生成DS
    chdbg("DS input alloc begin");
    float *DS_h_input = g_DS_h_input;
    float *DS_l_input = g_DS_l_input;
    random_base = randn_gen_count;
    randn_gen_count += lsp_grid_total;
    for (int entry = 0; entry < g_lsp_input_count; ++entry) {
        int cell = g_lsp_input_indices[entry];
        if ((entry & 63) == 0) eth_poll_periodic();
        DS_h_input[cell] = para.DS_miu_h + para.DS_sigma_h *
                           randn_gen_number[random_base + cell];
    }

    random_base = randn_gen_count;
    randn_gen_count += lsp_grid_total;
    for (int entry = 0; entry < g_lsp_input_count; ++entry) {
        int cell = g_lsp_input_indices[entry];
        if ((entry & 63) == 0) eth_poll_periodic();
        DS_l_input[cell] = para.DS_miu_l + para.DS_sigma_l *
                           randn_gen_number[random_base + cell];
    }

 // 应用指数滤波
    chdbg("DS input done");
    float *DS_h = g_DS_h;
    float *DS_l = g_DS_l;
    chdbg("DS filter begin");
    Exp_filter(DS_h_input,para.square[0], para.square[1], para.Corr_distance, para.D_g,DS_h);
    Exp_filter(DS_l_input,para.square[0], para.square[1], para.Corr_distance, para.D_g,DS_l);
    chdbg("DS filter done");
    /*for (int i=0;i<2;i++){
    	for (int j=0;j<200;j++){
    		printf("Ds_j[%d][%d]=.4%f\n",i,j,DS_h[i*200+j]);
    	}
    }*/
    // 已验证DS_h与matlab生成相同
        //         printf("DS_h[0] = %.16f\n",DS_h[0]);
         //printf("DS_h[0] = %.16f\n",DS_h[0]);
    //     printf("DS_l[%d] = %.16f\n",i,DS_l[i]);
    // printf("DS_l[1407] = %.16f\n",DS_l[1407]);
    // }    
    // print("DS-滤波已生成\n");
// 计算高度相关矩阵
    chdbg("DS altitude alloc begin");
    float *DS = g_DS;
    chdbg("DS altitude begin");
    Corr_Altitudes(DS_l, DS_h, para.square[0], para.square[1],para.altitudes, DS);
    chdbg("DS altitude done");
    //已验证与matlab相同
    // printf("DS[0] = %.16f\n",DS[0]);
    // printf("DS[1] = %.16f\n",DS[1]);
    // printf("DS[2] = %.16f\n",DS[2]);
    // printf("DS[281400] = %.16f\n",DS[281400]);
    //已验证
    // for (int i = 0; i < para.square[0] * para.square[1] * para.altitudes; i++) {
    //      printf("DS[%d] = %.16f\n",i,DS[i]);
    // } 
    // print("DS-高度相关矩阵已生成\n");
    // 计算 Nc0
//    int Nc0 = para.lambdaG / para.lambdaR;
    //Find_grid 函数
    int xx = 0, yy = 0, zz = 0;
    float ini_pos_t[3] = { t_track[0], t_track[1], t_track[2] };
    // float ini_pos_r[3] = { r_track[0], r_track[1], r_track[2] };
    xx = ceil(ini_pos_t[0] / para.D_g);
    yy = ceil(ini_pos_t[1] / para.D_g);
    zz = ceil(ini_pos_t[2] / para.delet_altitude);
    // /////验证找坐标格点
    // // 打印 xx、yy 和 zz 的值
    // printf("xx = %d\n", xx);
    // printf("yy = %d\n", yy);
    // printf("zz = %d\n", zz);
    // 生成 Delay
//    float Delay[MAX_CLUSTERS];
//    for (int i = 0; i < Nc0; i++) {//* pow(10, DS[zz].data[xx][yy])
//        float rand1 = rand_gen_number[rand_gen_count++] ;
//        Delay[i] = -para.DS_r  * pow(10, DS[(yy-1)*para.square[1]*para.altitudes + (xx-1)*para.altitudes + zz - 1]) * log(rand1);// 表示访问 DS 三维数组中第 zz 层、第 xx 行、第 yy 列的元素
//         //printf("para.DS_r = %.16f\n",para.DS_r);
//        // printf("DS = %.16f\n", DS[(yy-1)*para.square[1]*para.altitudes + (xx-1)*para.altitudes + zz - 1]);
//        // printf("rand1 = %.16f\n",rand1);
//        // printf("rand_gen_count = %.d\n",rand_gen_count);
//        //printf("Delay[%d] = %.16f\n", i, Delay[i]);
//     }
    // ///////////////////////////////////////////////
    // 生成 AAoA, AAoD, EAoA, EAoD
    // 创建输入矩阵

    chdbg("angle input alloc begin");
    float *AAoA_variance_l_input = g_AAoA_variance_l_input;
    float *AAoD_variance_l_input = g_AAoD_variance_l_input;
    float *EAoA_variance_l_input = g_EAoA_variance_l_input;
    float *EAoD_variance_l_input = g_EAoD_variance_l_input;
    float *AAoA_variance_h_input = g_AAoA_variance_h_input;
    float *AAoD_variance_h_input = g_AAoD_variance_h_input;
    float *EAoA_variance_h_input = g_EAoA_variance_h_input;
    float *EAoD_variance_h_input = g_EAoD_variance_h_input;
    int angle_random_base = randn_gen_count;

    for (int entry = 0; entry < g_lsp_input_count; ++entry) {
            int i = g_lsp_input_indices[entry];
            if ((entry & 63) == 0) eth_poll_periodic();
            // 计算 AAoA_variance_l
            float random_value = randn_gen_number[angle_random_base + i];
            float temp_AAoA_l = pow(10, -2.214 * log10(10) - 1.16 + 2.56 * exp(-0.0025 * 0) * random_value);
            AAoA_variance_l_input[i] = temp_AAoA_l;
           // printf("AAoA_variance_l_input[%d]=%.16f\n",i,AAoA_variance_l_input[i]);
     }
    for (int entry = 0; entry < g_lsp_input_count; ++entry) {
            int i = g_lsp_input_indices[entry];
            if ((entry & 63) == 0) eth_poll_periodic();
            // 计算 AAoD_variance_l
            float random_value = randn_gen_number[angle_random_base +
                                                   lsp_grid_total + i];
            float temp_AAoD_l = pow(10, -0.24 * log10(10) - 0.15 + 1.7 * exp(-0.0008 * 0) * random_value);
            AAoD_variance_l_input[i] = temp_AAoD_l;
            //printf("AAoD_variance_l_input[%d]=%f\n",i,AAoD_variance_l_input[i]);
     }
     //printf("AAoD_variance_l_input[0] = %.16f\n",AAoD_variance_l_input[0]);
    for (int entry = 0; entry < g_lsp_input_count; ++entry) {
            int i = g_lsp_input_indices[entry];
            if ((entry & 63) == 0) eth_poll_periodic();
            // 计算 EAoA_variance_l
            float random_value = randn_gen_number[angle_random_base +
                                                   2 * lsp_grid_total + i];
            float temp_EAoA_l = pow(10, -1.43 * log10(10) - 0.89 + 2.2 * exp(-0.0068 * 0) * random_value);
            EAoA_variance_l_input[i] = temp_EAoA_l;
     }
    for (int entry = 0; entry < g_lsp_input_count; ++entry) {
            int i = g_lsp_input_indices[entry];
            if ((entry & 63) == 0) eth_poll_periodic();
            // 计算 EAoD_variance_l
            float random_value = randn_gen_number[angle_random_base +
                                                   3 * lsp_grid_total + i];
            float temp_EAoD_l = pow(10, 0.81 * log10(10) - 0.97 + 1.5 * exp(-0.0025 * 0) * random_value);
            EAoD_variance_l_input[i] = temp_EAoD_l;
     }
    for (int entry = 0; entry < g_lsp_input_count; ++entry) {
            int i = g_lsp_input_indices[entry];
            if ((entry & 63) == 0) eth_poll_periodic();
            // 计算 AAoA_variance_h
            float random_value = randn_gen_number[angle_random_base +
                                                   4 * lsp_grid_total + i];
            float temp_AAoA_h = pow(10, -2.214 * log10(100) - 1.16 + 2.56 * exp(-0.0025 * 100) * random_value);
            AAoA_variance_h_input[i] = temp_AAoA_h;
     }
    for (int entry = 0; entry < g_lsp_input_count; ++entry) {
            int i = g_lsp_input_indices[entry];
            if ((entry & 63) == 0) eth_poll_periodic();
            // 计算 AAoD_variance_h
            float random_value = randn_gen_number[angle_random_base +
                                                   5 * lsp_grid_total + i];
            float temp_AAoD_h = pow(10, -0.24 * log10(100) - 0.15 + 1.7 * exp(-0.0008 * 100) * random_value);
            AAoD_variance_h_input[i] = temp_AAoD_h;
//            if(i<10)
//            printf("AAoD_variance_h_input[%d]=%f\n",i,AAoD_variance_h_input[i]);
     }
    for (int entry = 0; entry < g_lsp_input_count; ++entry) {
            int i = g_lsp_input_indices[entry];
            if ((entry & 63) == 0) eth_poll_periodic();
            // 计算 EAoA_variance_h
            float random_value = randn_gen_number[angle_random_base +
                                                   6 * lsp_grid_total + i];
            float temp_EAoA_h = pow(10, -1.43 * log10(100) - 0.89 + 2.2 * exp(-0.0068 * 100) * random_value);
            EAoA_variance_h_input[i] = temp_EAoA_h;
//            if(i<10)
//            printf("EAoA_variance_h_input[%d]=%f\n",i,EAoA_variance_h_input[i]);
     }
    for (int entry = 0; entry < g_lsp_input_count; ++entry) {
            int i = g_lsp_input_indices[entry];
            if ((entry & 63) == 0) eth_poll_periodic();
            // 计算 EAoD_variance_h
            float random_value = randn_gen_number[angle_random_base +
                                                   7 * lsp_grid_total + i];
            float temp_EAoD_h = pow(10, 0.81 * log10(100) - 0.97 + 1.5 * exp(-0.0025 * 100) * random_value);
            EAoD_variance_h_input[i] = temp_EAoD_h;
//            if(i<10)
//            printf("EAoD_variance_h_input[%d]=%f\n",i,EAoD_variance_h_input[i]);

    }

    randn_gen_count = angle_random_base + 8 * lsp_grid_total;
    chdbg("angle input done");
// printf("rand_gen_count = %d\n",rand_gen_count);
    // 应用指数滤波
    float *AAoA_variance_l = g_AAoA_variance_l;
    float *AAoD_variance_l = g_AAoD_variance_l;
    float *EAoA_variance_l = g_EAoA_variance_l;
    float *EAoD_variance_l = g_EAoD_variance_l;
    float *AAoA_variance_h = g_AAoA_variance_h;
    float *AAoD_variance_h = g_AAoD_variance_h;
    float *EAoA_variance_h = g_EAoA_variance_h;
    float *EAoD_variance_h = g_EAoD_variance_h;
    chdbg("angle filter begin");
    Exp_filter(AAoA_variance_l_input, para.square[0], para.square[1], para.Corr_distance, para.D_g,AAoA_variance_l);
    Exp_filter(AAoD_variance_l_input, para.square[0], para.square[1], para.Corr_distance, para.D_g,AAoD_variance_l);
    Exp_filter(EAoA_variance_l_input, para.square[0], para.square[1], para.Corr_distance, para.D_g,EAoA_variance_l);
    Exp_filter(EAoD_variance_l_input, para.square[0], para.square[1], para.Corr_distance, para.D_g,EAoD_variance_l);
    Exp_filter(AAoA_variance_h_input, para.square[0], para.square[1], para.Corr_distance, para.D_g,AAoA_variance_h);
    Exp_filter(AAoD_variance_h_input, para.square[0], para.square[1], para.Corr_distance, para.D_g,AAoD_variance_h);
    Exp_filter(EAoA_variance_h_input, para.square[0], para.square[1], para.Corr_distance, para.D_g,EAoA_variance_h);
    Exp_filter(EAoD_variance_h_input, para.square[0], para.square[1], para.Corr_distance, para.D_g,EAoD_variance_h);
    chdbg("angle filter done");
   // printf("AAoD_variance_l[0] = %.16f\n",AAoD_variance_l[0]);
        //  print("2\n");
    // print("角度滤波已生成\n");
    // 计算高度相关矩阵
    chdbg("angle altitude alloc begin");
    float *AAoA_variance = g_AAoA_variance;
    float *AAoD_variance = g_AAoD_variance;
    float *EAoA_variance = g_EAoA_variance;
    float *EAoD_variance = g_EAoD_variance;
    chdbg("angle altitude begin");
    Corr_Altitudes(AAoA_variance_l, AAoA_variance_h, para.square[0], para.square[1],para.altitudes,AAoA_variance);
    Corr_Altitudes(AAoD_variance_l, AAoD_variance_h, para.square[0], para.square[1],para.altitudes,AAoD_variance);
    Corr_Altitudes(EAoA_variance_l, EAoA_variance_h, para.square[0], para.square[1],para.altitudes,EAoA_variance);
    Corr_Altitudes(EAoD_variance_l, EAoD_variance_h, para.square[0], para.square[1],para.altitudes,EAoD_variance);
    chdbg("angle altitude done");
   // printf("AAoD_variance[0] = %.16f\n", AAoD_variance[0]);
    //printf("AAoD_variance[1] = %.16f\n", AAoD_variance[1]);
    // print("角度高度相关矩阵已生成\n");
    /*for (int i=0;i<400;i++){
    	printf("EAod_varience[%d]=%f\n",i,EAoD_variance_h[i]);
    }*/
// ////////////////////////////
   // ///////////////初始簇信息/////////////////////////////////////////////////////////////////////////////////////////////////////////
   // // //////////////////////
 
    // 计算 P_R
    float D_pr;
    /*para.D = norm(para.h_t_track(1, :) - para.h_t_track(2, :));*/
    D_pr = sqrt((t_track[0] - t_track[3]) * (t_track[0] - t_track[3])
        + (t_track[1] - t_track[4]) * (t_track[1] - t_track[4])
        + (t_track[2] - t_track[5]) * (t_track[2] - t_track[5]));
            //    printf("point %d: (%f, %f, %f)\n", 0, t_track[0], t_track[1], t_track[2]);
            //    printf("point %d: (%f, %f, %f)\n", 1, t_track[3], t_track[4], t_track[5]);
    float P_R = exp(-para.lambdaR * D_pr / para.Corr_distance);
    // printf("P_R = %f\n", P_R);
    // printf("para.lambdaR = %f\n", para.lambdaR);    
    // printf("P_R = %f\n", P_R);
    // 计算 N_new_avg
    float N_new_avg =1.2117;
    // printf("N_new_avg = %f\n", N_new_avg);
    //     printf("para.lambdaG = %f\n", para.lambdaG);
    //         printf("para.lambdaR = %f\n", para.lambdaR);
    //             printf("P_R = %f\n", P_R);
    //P_R = 0.951229
//N_new_avg = 0.975412 已验证
    chdbg("initial cluster setup begin");
    chdbg("initial cluster setup begin");
	float Delay[MAX_CLUSTERS];
	for (int i=0;i<Nc0;i++){
		float rand1=rand_gen_number[rand_gen_count++] ;
		Delay[i]= -para.DS_r*pow(10, DS[(yy-1)*para.square[1]*para.altitudes + (xx-1)*para.altitudes + zz - 1]) * log(rand1);
		//printf("Delay[%d]=%.12f\n",i,Delay[i]);
	}
    for (int i=0;i<Nc0;i++){
    	P1[0][i]=pow(10,-randn_gen_number[randn_gen_count++]/10);
    	//printf("P1[%d]=%.6f\n",i,P1[0][i]);
    }
    float Theta_LoS[r_num_points];      // 存储计算的角度
    Angle(t_track,r_track,r_num_points,Theta_LoS);
//    for (int i=0;i<Nc0;i++){
//    	printf("Theta_Los[%d]=%.6f\n",i,Theta_LoS[i]);
//    }
    float Theta_duct;
    Theta_duct=PJ_Model(6,273.2+20.3,273.2+20,5);
    //printf("Theta_duct=%.6f\n",Theta_duct);
        //   print("2\n");
    //  print("延迟已生成\n");
    float AAoA[MAX_CLUSTERS], AAoD[MAX_CLUSTERS], EAoA[MAX_CLUSTERS], EAoD[MAX_CLUSTERS];
    for (int i = 0; i < Nc0; i++) {
        AAoA[i] = (AAoA_variance[(yy-1)*para.square[1]*para.altitudes + (xx-1)*para.altitudes + zz - 1] * NorDis(0, 1) / 180 * pi) + para.nu_A_R;
         //已验证与matlab相同
         //printf("AAoA[%d] = %.16f\n", i, AAoA[i]);
    }
        for (int i = 0; i < Nc0; i++) {
        AAoD[i] = (AAoD_variance[(yy-1)*para.square[1]*para.altitudes + (xx-1)*para.altitudes + zz - 1] * NorDis(0, 1) / 180 * pi) + para.nu_A_R;
         //printf("AAoD[%d] = %.16f\n", i, AAoD[i]);
    }
        truncated_gaussian(EAoA_variance[(yy-1)*para.square[1]*para.altitudes + (xx-1)*para.altitudes + zz - 1] / 180 * pi,para.nu_A_R,-pi/2,-Theta_duct,Nc0,EAoA);
       // printf("EAoA_var=%f\n",EAoA_variance[(yy-1)*para.square[1]*para.altitudes + (xx-1)*para.altitudes + zz - 1]);
//        for(int i=0;i<Nc0;i++){
//        	printf("EAoA[%d] = %.16f\n", i, EAoA[i]);
//        }
        truncated_gaussian(EAoD_variance[(yy-1)*para.square[1]*para.altitudes + (xx-1)*para.altitudes + zz - 1] / 180 * pi,para.nu_A_R,-pi/2,-Theta_duct,Nc0,EAoD);
        //printf("EAoA_var=%f\n",EAoD_variance[(yy-1)*para.square[1]*para.altitudes + (xx-1)*para.altitudes + zz - 1]);
//        for(int i=0;i<Nc0;i++){
//           printf("EAoD[%d] = %.16f\n", i, EAoD[i]);
//        }
    //print("角度已生成\n");
    //  print("3\n");
    // 生成 D_n_R 和 D_n_T
    float D_n_R[MAX_CLUSTERS], D_n_T[MAX_CLUSTERS];
//    printf("rand=%f\n",rand_gen_number[rand_gen_count++]);
    for (int i = 0; i < Nc0; i++) {
        D_n_R[i] = Exprnd(para.d_Rx_mean) + para.d_Rx_min;
                // D_n_R[i] = D_n_R_exp[i] + para.d_Rx_min;
        // D_n_T[i] = Exprnd(para.d_Tx_mean) + para.d_Tx_min;
        // printf("D_n_R[%d] = %.8f\n", i, D_n_R[i]);
    //    printf("D_n_T[%d] = %.16f\n", i, D_n_T[i]);
    }
        for (int i = 0; i < Nc0; i++) {
        // D_n_R[i] = Exprnd(para.d_Rx_mean) + para.d_Rx_min;
        D_n_T[i] = Exprnd(para.d_Tx_mean) + para.d_Tx_min;
                // D_n_T[i] = D_n_T_exp[i] + para.d_Tx_min;
        // printf("D_n_R[%d] = %.16f\n", i, D_n_R[i]);
       // printf("D_n_T[%d] = %.16f\n", i, D_n_T[i]);
    }
    // 生成 tau_tilder
    float tau_tilder[MAX_CLUSTERS];
    for (int i = 0; i < Nc0; i++) {
        tau_tilder[i] = Exprnd(para.tau_tilder_mean) + para.tau_tilder_min;
//        printf("tau_tilder[%d]=%.16f\n",i,tau_tilder[i]);
    }
//          print("4\n");
    // 定义数组
    float par_Tsigmax[MAX_CLUSTERS] = {0.0};
    float par_Tsigmay[MAX_CLUSTERS] = {0.0};
    float par_Tsigmaz[MAX_CLUSTERS] = {0.0};
    float par_Rsigmax[MAX_CLUSTERS] = {0.0};
    float par_Rsigmay[MAX_CLUSTERS] = {0.0};
    float par_Rsigmaz[MAX_CLUSTERS] = {0.0};
    
    // 调用 GenerateParameters 函数
    GenerateParameters( Nc0,par_Tsigmax, par_Tsigmay, par_Tsigmaz,
        par_Rsigmax, par_Rsigmay, par_Rsigmaz);
      for (int i = 0; i < Nc0; i++) {
       // printf("Tsigmaz[%d] = %.8f\n", i, par_Tsigmaz[i]);
     }

        //  print("5\n");
    float T_d0[MAX_CLUSTERS] = { 0.0 }, R_d0[MAX_CLUSTERS] = { 0.0 };
    float phiTA0[MAX_CLUSTERS] = { 0.0 }, phiTE0[MAX_CLUSTERS] = { 0.0 }, phiRA0[MAX_CLUSTERS] = { 0.0 }, phiRE0[MAX_CLUSTERS] = { 0.0 };
    // 转置数组D_n_T并赋值给par.T_d0
    for (int i = 0; i < Nc0; i++) {
        T_d0[i] = D_n_T[i];
        //已验证与matlab基本相同
        //printf("T_d0[%d] = %.16f\n", i, T_d0[i]);
    }
    // 转置数组D_n_R并赋值给par.R_d0
    for (int i = 0; i < Nc0; i++) {
        R_d0[i] = D_n_R[i];
        //printf("R_d0[%d] = %.16f\n", i, R_d0[i]);
    }
    // 转置数组AAoD并赋值给par.phiTA0
    for (int i = 0; i < Nc0; i++) {
        phiTA0[i] = AAoD[i];
        //printf("phiTA0[%d] = %.16f\n", i, phiTA0[i]);
    }
    // 转置数组EAoD并赋值给par.phiTE0
    for (int i = 0; i < Nc0; i++) {
        phiTE0[i] = EAoD[i];
       //printf("phiTE0[%d] = %.16f\n", i, phiTE0[i]);
    }
    // 转置数组AAoA并赋值给par.phiRA0
    for (int i = 0; i < Nc0; i++) {
        phiRA0[i] = AAoA[i];
        /*printf("phiRA0[%d] = %.16f\n", i, phiRA0[i]);*/
    }
    // 转置数组EAoA并赋值给par.phiRE0
    for (int i = 0; i < Nc0; i++) {
        phiRE0[i] = EAoA[i];
        //printf("phiRE0[%d] = %.16f\n", i, phiRE0[i]);
    }
            //  print("6\n");
    /////////////////////////////////////////////////////////////
    // 发射端初始簇信息计算
    float azimuthT[(MAX_CLUSTERS+ADD_CLUSTERS)*CLUSTER_RAYS];
    float elevationT[(MAX_CLUSTERS+ADD_CLUSTERS)*CLUSTER_RAYS];
    float rT[(MAX_CLUSTERS+ADD_CLUSTERS)*CLUSTER_RAYS];
    // float new_ini_pos_t[MAX_CLUSTERS][3];
    int totalRays = 0;

    float a1T[CLUSTER_RAYS] = { 0.0 };
    float e1T[CLUSTER_RAYS] = { 0.0 };
    float r1T[CLUSTER_RAYS] = { 0.0 };
    //接收端初始簇信息计算
    float azimuthR[(MAX_CLUSTERS+ADD_CLUSTERS)*CLUSTER_RAYS];
    float elevationR[(MAX_CLUSTERS+ADD_CLUSTERS)*CLUSTER_RAYS];
    float rR[(MAX_CLUSTERS+ADD_CLUSTERS)*CLUSTER_RAYS];
    // float new_ini_pos_r[MAX_CLUSTERS][3];
    //int totalRaysR = 0;
    float dd_T[CLUSTER_RAYS] = { 0.0 };
    float dd_R[CLUSTER_RAYS] = { 0.0 };
    float a1R[CLUSTER_RAYS] = { 0.0 };
    float e1R[CLUSTER_RAYS] = { 0.0 };
    float r1R[CLUSTER_RAYS] = { 0.0 };
        for (int k = 0; k < Nc0; k++) {

        // 调用 DiscrAngleLenEllipsoid 函数
    	//printf("k=%d\n",k);
    	if(k==7){
    		DiscrAngleLenEllipsoid222(1,CLUSTER_RAYS, T_d0[k], phiTA0[k], phiTE0[k], par_Tsigmax[k], par_Tsigmay[k], par_Tsigmaz[k],t_track,0,dd_T
    		                ,a1T, e1T, r1T);
    	}
    	else{
    		DiscrAngleLenEllipsoid222(0,CLUSTER_RAYS, T_d0[k], phiTA0[k], phiTE0[k], par_Tsigmax[k], par_Tsigmay[k], par_Tsigmaz[k],t_track,0,dd_T
    		                ,a1T, e1T, r1T);
    	}


//            printf("clus %d\n",k);
//        if(k==7){
//         for (int i = 0; i < CLUSTER_RAYS; i++) {
//             printf("a1T[%d] = %.8f\n", i, a1T[i]);
//             printf("e1T[%d] = %.8f\n", i, e1T[i]);
//             printf("r1T[%d] = %.8f\n", i, r1T[i]);
//         }
//        }
        // printf("函数");
        // 调用 DiscrAngleLenEllipsoid 函数
        DiscrAngleLenEllipsoid222(0,CLUSTER_RAYS, R_d0[k], phiRA0[k], phiRE0[k], par_Rsigmax[k], par_Rsigmay[k], par_Rsigmaz[k],r_track,0,dd_R,
            a1R, e1R, r1R);
//                if(k==7){
//                 for (int i = 0; i < CLUSTER_RAYS; i++) {
//                     printf("a1R[%d] = %.8f\n", i, a1R[i]);
//                     printf("e1R[%d] = %.8f\n", i, e1R[i]);
//                     printf("r1R[%d] = %.8f\n", i, r1R[i]);
//                 }
//                }
//        if(k==1){
//        	printf("R_d0[k] = %.16f\n", R_d0[k]);
//            printf("phiTA0[k] = %.16f\n",  phiTA0[k]);
//            printf("phiTE0[k] = %.16f\n",  phiTE0[k]);
//            printf("par_Tsigmax[k] = %.16f\n",  par_Tsigmax[k]);
//            printf("par_Tsigmay[k]= %.16f\n",  par_Tsigmay[k]);
//            printf("par_Tsigmaz[k] = %.16f\n",  par_Tsigmaz[k]);
//         for (int i = 0; i < CLUSTER_RAYS; i++) {
////             printf("a1R[%d] = %.16f\n", i, a1R[i]);
////             printf("e1R[%d] = %.16f\n", i, e1R[i]);
////             printf("r1R[%d] = %.16f\n", i, r1R[i]);
//         }
//        }
        //  print("7\n");
        // print("rand_gen_count = %d\n",rand_gen_count);
         
        // 将结果追加到数组中
        for (int i = 0; i < CLUSTER_RAYS; i++) {
            azimuthT[totalRays + i] = a1T[i];
            elevationT[totalRays + i] = e1T[i];
            rT[totalRays + i] = r1T[i];
        //     printf("a1T[%d] = %.16f\n",i, a1T[i]);
        //    printf("e1T[%d] = %.16f\n", i, e1T[i]);
        //    printf("r1T[%d] = %.16f\n", i, r1T[i]);
            azimuthR[totalRays + i] = a1R[i];
            elevationR[totalRays + i] = e1R[i];
            rR[totalRays + i] = r1R[i];
//            printf("N=%d,a1R[%d] = %.16f\n", k,i, a1R[i]);
//            printf("N=%d,e1R[%d] = %.16f\n", k,i, e1R[i]);
 //           printf("N=%d,r1R[%d] = %.16f\n", k,i, r1R[i]);
        }
        totalRays += CLUSTER_RAYS;
        // printf("totalRays = %d\n", totalRays);
    }
    // print("初始簇设置已生成");

    // ////////验证初始簇信息
//波导簇设置
totalRays=0;
float Delay_duct[MAX_CLUSTERS];
	for (int i=0;i<Nc0;i++){
		float rand1=rand_gen_number[rand_gen_count++] ;
		Delay_duct[i]= -para.DS_r*pow(10, DS[(yy-1)*para.square[1]*para.altitudes + (xx-1)*para.altitudes + zz - 1]) * log(rand1);
		//printf("Delay[%d]=%.12f\n",i,Delay[i]);
	}
float P1_duct[MAX_TIME][MAX_CLUSTERS + ADD_CLUSTERS];
for (int i=0;i<Nc0;i++){
	P1_duct[0][i]=pow(10,-randn_gen_number[randn_gen_count++]/10);
    	//printf("P1[%d]=%.6f\n",i,P1[0][i]);
}
float AAoA_duct[MAX_CLUSTERS], AAoD_duct[MAX_CLUSTERS], EAoA_duct[MAX_CLUSTERS], EAoD_duct[MAX_CLUSTERS];
truncated_gaussian(AAoA_variance[(yy-1)*para.square[1]*para.altitudes + (xx-1)*para.altitudes + zz - 1] / 180 * pi,para.nu_A_R,-Theta_duct,Theta_duct,Nc0,AAoA_duct);
truncated_gaussian(AAoD_variance[(yy-1)*para.square[1]*para.altitudes + (xx-1)*para.altitudes + zz - 1] / 180 * pi,para.nu_A_T,-Theta_duct,Theta_duct,Nc0,AAoD_duct);
//printf("AAoD_variance[%d]=%f",(yy-1)*para.square[1]*para.altitudes + (xx-1)*para.altitudes + zz - 1,
//		AAoD_variance[(yy-1)*para.square[1]*para.altitudes + (xx-1)*para.altitudes + zz - 1]);
truncated_gaussian(EAoA_variance[(yy-1)*para.square[1]*para.altitudes + (xx-1)*para.altitudes + zz - 1] / 180 * pi,para.nu_A_R,-Theta_duct,Theta_duct,Nc0,EAoA_duct);
truncated_gaussian(EAoD_variance[(yy-1)*para.square[1]*para.altitudes + (xx-1)*para.altitudes + zz - 1] / 180 * pi,para.nu_A_T,-Theta_duct,Theta_duct,Nc0,EAoD_duct);
//printf("EAoD_variance[%d]=%f",(yy-1)*para.square[1]*para.altitudes + (xx-1)*para.altitudes + zz - 1,
//		EAoD_variance[(yy-1)*para.square[1]*para.altitudes + (xx-1)*para.altitudes + zz - 1]);
float D_n_R_duct[MAX_CLUSTERS], D_n_T_duct[MAX_CLUSTERS];
//    printf("rand=%f\n",rand_gen_number[rand_gen_count++]);
    for (int i = 0; i < Nc0; i++) {
        D_n_R_duct[i] = Exprnd(para.d_Rx_mean) + para.d_Rx_min;
                // D_n_R[i] = D_n_R_exp[i] + para.d_Rx_min;
        // D_n_T[i] = Exprnd(para.d_Tx_mean) + para.d_Tx_min;
        // printf("D_n_R[%d] = %.8f\n", i, D_n_R[i]);
    //    printf("D_n_T[%d] = %.16f\n", i, D_n_T[i]);
    }
        for (int i = 0; i < Nc0; i++) {
        // D_n_R[i] = Exprnd(para.d_Rx_mean) + para.d_Rx_min;
        D_n_T_duct[i] = Exprnd(para.d_Tx_mean) + para.d_Tx_min;
                // D_n_T[i] = D_n_T_exp[i] + para.d_Tx_min;
        // printf("D_n_R[%d] = %.16f\n", i, D_n_R[i]);
       // printf("D_n_T[%d] = %.16f\n", i, D_n_T[i]);
    }
    // 生成 tau_tilder
    float tau_tilder_duct[MAX_CLUSTERS];
    for (int i = 0; i < Nc0; i++) {
        tau_tilder_duct[i] = Exprnd(para.tau_tilder_mean) + para.tau_tilder_min;
       // printf("tau_tilder[%d]=%.16f\n",i,tau_tilder_duct[i]);
    }
    float par_Tsigmax_duct[MAX_CLUSTERS] = {0.0};
        float par_Tsigmay_duct[MAX_CLUSTERS] = {0.0};
        float par_Tsigmaz_duct[MAX_CLUSTERS] = {0.0};
        float par_Rsigmax_duct[MAX_CLUSTERS] = {0.0};
        float par_Rsigmay_duct[MAX_CLUSTERS] = {0.0};
        float par_Rsigmaz_duct[MAX_CLUSTERS] = {0.0};

        // 调用 GenerateParameters 函数
        GenerateParameters( Nc0,par_Tsigmax_duct, par_Tsigmay_duct, par_Tsigmaz_duct,
            par_Rsigmax_duct, par_Rsigmay_duct, par_Rsigmaz_duct);
        for (int i=0;i<Nc0;i++){
        	//printf("par_Rsigmaz_duct[%d]=%f\n",i,par_Rsigmaz_duct[i]);
        }
        float T_d0_duct[MAX_CLUSTERS] = { 0.0 }, R_d0_duct[MAX_CLUSTERS] = { 0.0 };
            float phiTA0_duct[MAX_CLUSTERS] = { 0.0 }, phiTE0_duct[MAX_CLUSTERS] = { 0.0 }, phiRA0_duct[MAX_CLUSTERS] = { 0.0 }, phiRE0_duct[MAX_CLUSTERS] = { 0.0 };
            // 转置数组D_n_T并赋值给par.T_d0
            for (int i = 0; i < Nc0; i++) {
                T_d0_duct[i] = D_n_T_duct[i];
                //已验证与matlab基本相同
                //printf("T_d0[%d] = %.16f\n", i, T_d0_duct[i]);
            }
    chdbg("initial cluster setup done");
            // 转置数组D_n_R并赋值给par.R_d0
            for (int i = 0; i < Nc0; i++) {
                R_d0_duct[i] = D_n_R_duct[i];
                //printf("R_d0[%d] = %.16f\n", i, R_d0[i]);
            }
            // 转置数组AAoD并赋值给par.phiTA0
            for (int i = 0; i < Nc0; i++) {
                phiTA0_duct[i] = AAoD_duct[i];
//                printf("phiTA0[%d] = %.16f\n", i, AAoD_duct[i]);
            }
            // 转置数组EAoD并赋值给par.phiTE0
            for (int i = 0; i < Nc0; i++) {
                phiTE0_duct[i] = EAoD_duct[i];
//               printf("phiTE0[%d] = %.16f\n", i, phiTE0_duct[i]);
            }
            // 转置数组AAoA并赋值给par.phiRA0
            for (int i = 0; i < Nc0; i++) {
                phiRA0_duct[i] = AAoA_duct[i];
//                printf("phiRA0[%d] = %.16f\n", i, phiRA0_duct[i]);
            }
            // 转置数组EAoA并赋值给par.phiRE0
            for (int i = 0; i < Nc0; i++) {
                phiRE0_duct[i] = EAoA_duct[i];
//                printf("phiRE0[%d] = %.16f\n", i, phiRE0_duct[i]);
            }
                    //  print("6\n");
            /////////////////////////////////////////////////////////////
            // 发射端初始簇信息计算
            float azimuthT_duct[(MAX_CLUSTERS+ADD_CLUSTERS)*CLUSTER_RAYS];
            float elevationT_duct[(MAX_CLUSTERS+ADD_CLUSTERS)*CLUSTER_RAYS];
            float rT_duct[(MAX_CLUSTERS+ADD_CLUSTERS)*CLUSTER_RAYS];
            // float new_ini_pos_t[MAX_CLUSTERS][3];

            float a1T_duct[CLUSTER_RAYS] = { 0.0 };
            float e1T_duct[CLUSTER_RAYS] = { 0.0 };
            float r1T_duct[CLUSTER_RAYS] = { 0.0 };
            //接收端初始簇信息计算
            float azimuthR_duct[(MAX_CLUSTERS+ADD_CLUSTERS)*CLUSTER_RAYS];
            float elevationR_duct[(MAX_CLUSTERS+ADD_CLUSTERS)*CLUSTER_RAYS];
            float rR_duct[(MAX_CLUSTERS+ADD_CLUSTERS)*CLUSTER_RAYS];
            // float new_ini_pos_r[MAX_CLUSTERS][3];
            //int totalRaysR = 0;

            float a1R_duct[CLUSTER_RAYS] = { 0.0 };
            float e1R_duct[CLUSTER_RAYS] = { 0.0 };
            float r1R_duct[CLUSTER_RAYS] = { 0.0 };
            for (int k = 0; k < Nc0; k++) {


            	if(k==7){
            		DiscrAngleLenEllipsoid(0,CLUSTER_RAYS, T_d0_duct[k], phiTA0_duct[k], phiTE0_duct[k], par_Tsigmax_duct[k], par_Tsigmay_duct[k], par_Tsigmaz_duct[k]
            		                ,a1T_duct, e1T_duct, r1T_duct);
            	}
            	else{
            		DiscrAngleLenEllipsoid(0,CLUSTER_RAYS, T_d0_duct[k], phiTA0_duct[k], phiTE0_duct[k], par_Tsigmax_duct[k], par_Tsigmay_duct[k], par_Tsigmaz_duct[k]
            		                ,a1T_duct, e1T_duct, r1T_duct);
            	}

//                if(k==7){
//                 for (int i = 0; i < CLUSTER_RAYS; i++) {
//                     printf("a1T[%d] = %.8f\n", i, a1T_duct[i]);
//                     printf("e1T[%d] = %.8f\n", i, e1T_duct[i]);
//                     printf("r1T[%d] = %.8f\n", i, r1T_duct[i]);
//                 }
//                }

                DiscrAngleLenEllipsoid(0,CLUSTER_RAYS, R_d0_duct[k], phiRA0_duct[k], phiRE0_duct[k], par_Rsigmax_duct[k], par_Rsigmay_duct[k], par_Rsigmaz_duct[k],
                    a1R_duct, e1R_duct, r1R_duct);
//                        if(k==7){
//                         for (int i = 0; i < CLUSTER_RAYS; i++) {
//                             printf("a1R[%d] = %.8f\n", i, a1R_duct[i]);
//                             printf("e1R[%d] = %.8f\n", i, e1R_duct[i]);
//                             printf("r1R[%d] = %.8f\n", i, r1R_duct[i]);
//                         }
//                        }
        //        if(k==1){
        //        	printf("R_d0[k] = %.16f\n", R_d0[k]);
        //            printf("phiTA0[k] = %.16f\n",  phiTA0[k]);
        //            printf("phiTE0[k] = %.16f\n",  phiTE0[k]);
        //            printf("par_Tsigmax[k] = %.16f\n",  par_Tsigmax[k]);
        //            printf("par_Tsigmay[k]= %.16f\n",  par_Tsigmay[k]);
        //            printf("par_Tsigmaz[k] = %.16f\n",  par_Tsigmaz[k]);
        //         for (int i = 0; i < CLUSTER_RAYS; i++) {
        ////             printf("a1R[%d] = %.16f\n", i, a1R[i]);
        ////             printf("e1R[%d] = %.16f\n", i, e1R[i]);
        ////             printf("r1R[%d] = %.16f\n", i, r1R[i]);
        //         }
        //        }


                // 将结果追加到数组中
                for (int i = 0; i < CLUSTER_RAYS; i++) {
                    azimuthT_duct[totalRays + i] = a1T_duct[i];
                    elevationT_duct[totalRays + i] = e1T_duct[i];
                    rT_duct[totalRays + i] = r1T_duct[i];
                //     printf("a1T[%d] = %.16f\n",i, a1T[i]);
                //    printf("e1T[%d] = %.16f\n", i, e1T[i]);
                //    printf("r1T[%d] = %.16f\n", i, r1T[i]);
                    azimuthR_duct[totalRays + i] = a1R_duct[i];
                    elevationR_duct[totalRays + i] = e1R_duct[i];
                    rR_duct[totalRays + i] = r1R_duct[i];
        //            printf("N=%d,a1R[%d] = %.16f\n", k,i, a1R[i]);
        //            printf("N=%d,e1R[%d] = %.16f\n", k,i, e1R[i]);
         //           printf("N=%d,r1R[%d] = %.16f\n", k,i, r1R[i]);
                }
                totalRays += CLUSTER_RAYS;
                // printf("totalRays = %d\n", totalRays);
            }
//     //////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
// //      // //////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
//       // /////////簇的生灭
       
    //分配内存
//波浪簇数据
    chdbg("large channel arrays alloc begin");
    float Delay_t[MAX_MT * MAX_MR * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS)];//200
    float D_Sum[MAX_MT * MAX_MR * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS)];
    // float D_Sep[MAX_TIME * CLUSTER_RAYS * (MAX_CLUSTERS + 60)];
    // float Dpqt_los[MAX_MT * MAX_MR * MAX_TIME]= {0.0};
    float Delay_t_permuted[MAX_MR * MAX_MT * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS)];
    float new_azimuthT[(MAX_CLUSTERS + ADD_CLUSTERS) * CLUSTER_RAYS];
    float new_elevationT[(MAX_CLUSTERS + ADD_CLUSTERS) * CLUSTER_RAYS];
    float new_rT[(MAX_CLUSTERS + ADD_CLUSTERS) * CLUSTER_RAYS];
    float new_azimuthR[(MAX_CLUSTERS + ADD_CLUSTERS) * CLUSTER_RAYS];
    float new_elevationR[(MAX_CLUSTERS + ADD_CLUSTERS) * CLUSTER_RAYS];
    float new_rR[(MAX_CLUSTERS + ADD_CLUSTERS) * CLUSTER_RAYS];

    float new_Delay[(MAX_CLUSTERS + ADD_CLUSTERS)] ;
    float new_tau_tilder[(MAX_CLUSTERS + ADD_CLUSTERS)];
    float Dpqt = 0.0;
    float new_ini_pos_t[(MAX_CLUSTERS + ADD_CLUSTERS) * 3];
    float new_ini_pos_r[(MAX_CLUSTERS + ADD_CLUSTERS) * 3];
//波导簇数据
    float Delay_t_duct[MAX_MT * MAX_MR * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS)];//200
    float D_Sum_duct[MAX_MT * MAX_MR * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS)];
    // float D_Sep[MAX_TIME * CLUSTER_RAYS * (MAX_CLUSTERS + 60)];
    // float Dpqt_los[MAX_MT * MAX_MR * MAX_TIME]= {0.0};
    float Delay_t_permuted_duct[MAX_MR * MAX_MT * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS)];
    float new_azimuthT_duct[(MAX_CLUSTERS + ADD_CLUSTERS) * CLUSTER_RAYS];
    float new_elevationT_duct[(MAX_CLUSTERS + ADD_CLUSTERS) * CLUSTER_RAYS];
    float new_rT_duct[(MAX_CLUSTERS + ADD_CLUSTERS) * CLUSTER_RAYS];
    float new_azimuthR_duct[(MAX_CLUSTERS + ADD_CLUSTERS) * CLUSTER_RAYS];
    float new_elevationR_duct[(MAX_CLUSTERS + ADD_CLUSTERS) * CLUSTER_RAYS];
    float new_rR_duct[(MAX_CLUSTERS + ADD_CLUSTERS) * CLUSTER_RAYS];

    float new_Delay_duct[(MAX_CLUSTERS + ADD_CLUSTERS)] ;
    float new_tau_tilder_duct[(MAX_CLUSTERS + ADD_CLUSTERS)];
    float Dpqt_duct = 0.0;
    float new_ini_pos_t_duct[(MAX_CLUSTERS + ADD_CLUSTERS) * 3];
    float new_ini_pos_r_duct[(MAX_CLUSTERS + ADD_CLUSTERS) * 3];
    chdbg("large channel arrays alloc done");
         // 初始化InitPhi
    for (int i = 0; i < CLUSTER_RAYS; i++) {
        for (int j = 0; j < MAX_CLUSTERS; j++) {
            InitPhi[j * CLUSTER_RAYS + i] =
                rand_gen_number[rand_gen_count++] * 2 * pi;
//            if(i==2){
//            printf("InitPhi[%d]=%.6f\n", j * CLUSTER_RAYS + i,
//                   InitPhi[j * CLUSTER_RAYS + i]);
//            }

        }
    }


        //初始化Delay_t   new_Delay
        for (int p = 0; p < MAX_MT; p++) {
             for (int q = 0; q < MAX_MR; q++) {
             for (int tind = 0; tind < MAX_TIME; tind++) {
                 eth_poll_periodic();
                 for (int c = 0; c < (MAX_CLUSTERS + ADD_CLUSTERS); c++) {
                         Delay_t[p * MAX_MR * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + q * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c] = 1.0;              
                     }
                }
             }
        }
        for (int c = 0; c < (MAX_CLUSTERS + ADD_CLUSTERS); c++) {
                new_Delay[c] = 1.0;              
        }



        for (int i = 0; i < CLUSTER_RAYS; i++) {
                for (int j = 0; j < MAX_CLUSTERS; j++) {
                    InitPhi_duct[j * CLUSTER_RAYS + i] =
                        rand_gen_number[rand_gen_count++] * 2 * pi;
//                    if(j==2){
//                    printf("InitPhi_duct[%d]=%.6f\n", j * CLUSTER_RAYS + i,
//                    		InitPhi_duct[j * CLUSTER_RAYS + i]);
//                    }

                }
            }


                //初始化Delay_t   new_Delay
   for (int p = 0; p < MAX_MT; p++) {
     for (int q = 0; q < MAX_MR; q++) {
  for (int tind = 0; tind < MAX_TIME; tind++) {
   eth_poll_periodic();
   for (int c = 0; c < (MAX_CLUSTERS + ADD_CLUSTERS); c++) {
        Delay_t_duct[p * MAX_MR * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + q * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c] = 1.0;
     }
    }
  }
 }
 for (int c = 0; c < (MAX_CLUSTERS + ADD_CLUSTERS); c++) {
    new_Delay_duct[c] = 1.0;
 }
 // 初始化 Nc
    int Nc[MAX_TIME];
    Nc[0] = Nc0;
    int Nc1[MAX_TIME];
    Nc1[0] = Nc0;
    float Dlos[MAX_TIME] = {0.0f};
    float Dlos_duct[MAX_TIME] = {0.0f};
    int cnt=19;
    int cnt1=19;
    // printf("Nc[0] = %d\n", Nc[0]);
        //      int N_new[41] = { 0,1,0,2,0,1,
        //      0,3,0,2,0,
        //      3,1,1,2,1,
        //      0,2,2,0,1,
        //      1,1,1,1,1,
        //      0,1,1,0,3,
        //      3,2,2,2,0,
        //      0,0,0,1,0};
        //    float rand_delay[42] ={
        //             0.5760,0.4331,0.9369,0.0099,0.1479,0.2452, 0.3569,0.8961,0.5920,0.9592
        //             ,0.9287,0.0453,0.3720,0.9966,0.8642,0.5418,0.6636,0.7015,0.1893,0.8195
        //             ,0.1559,0.3095,0.1392,0.1822,0.3867,0.7704,0.6749,0.3810,0.7562,0.4918
        //             ,0.3031,0.1608,0.1359,0.1599,0.8413,0.3714,0.5848,0.5531,0.7207,0.5339,
        //             0.3824,0.7011};
        //           int num_rand_delay = 0;  
    chdbg("dynamic cluster loop begin");
    for (int tind = 0; tind < t_num_points-1; tind++) {
    eth_poll_periodic();

        // printf("tind = %d\n", tind);
        int xx_t = 0, yy_t = 0, zz_t = 0;
        float h_t_track_tind[3] = { t_track[3*tind], t_track[3*tind + 1], t_track[3*tind + 2] };
        xx_t = ceil(h_t_track_tind[0] / para.D_g);
        yy_t = ceil(h_t_track_tind[1] / para.D_g);
        zz_t = ceil(h_t_track_tind[2] / para.delet_altitude);
        //printf("xx_t = %d,yy_t = %d,zz_t = %d,\n", xx_t,yy_t,zz_t);
        /*Find_grid(h_t_track_tind, para.D_g, para.delet_altitude, &xx, &yy, &zz);*/
        // float t = para.TimeLine[tind];

        int new_totalRays = 0;
        if (tind == 0) {
            // 初始化数组 t=0时刻为初始簇
            for (int c = 0; c < Nc0; c++) {
                for (int i = 0; i < CLUSTER_RAYS; i++) {
                    new_azimuthT[c * CLUSTER_RAYS + i] = azimuthT[new_totalRays + i];
                    new_elevationT[c * CLUSTER_RAYS + i] = elevationT[new_totalRays + i];
                    new_rT[c * CLUSTER_RAYS + i] = rT[new_totalRays + i];
                    new_azimuthR[c * CLUSTER_RAYS + i] = azimuthR[new_totalRays + i];
                    new_elevationR[c * CLUSTER_RAYS + i] = elevationR[new_totalRays + i];
                    new_rR[c * CLUSTER_RAYS + i] = rR[new_totalRays + i];
                    new_InitPhi[0][c * CLUSTER_RAYS + i] = InitPhi[c * CLUSTER_RAYS + i];
                    //new2_ini_pos_t[c][i] = new_ini_pos_t[new_totalRays + i];
                    //new2_ini_pos_r[c][i] = new_ini_pos_r[new_totalRays + i];
                }
                /* totalRaysR += n[c];*/
                new_totalRays += CLUSTER_RAYS;
                new_ini_pos_t[c * 3] = t_track[0];
                new_ini_pos_t[c * 3 + 1] = t_track[1];
                new_ini_pos_t[c * 3 + 2] = t_track[2];
                new_ini_pos_r[c * 3] = r_track[0];
                new_ini_pos_r[c * 3 + 1] = r_track[1];
                new_ini_pos_r[c * 3 + 2] = r_track[2];
                new_tau_tilder[c] = tau_tilder[c];
                new_Delay[c] = Delay[c];
                // printf("new_Delay[%d] = %.16f\n", c, new_Delay[c]);
            }
//            for(int i=0;i<20;i++){
//            	for(int j=0;j<10;j++){
//            		printf("new_InitPhi[%d][%d]=%f\n",i,j,new_InitPhi[i*10+j]);
//            	}
//            }
        }
        else {
        	for (int clus=0;clus<(MAX_CLUSTERS + ADD_CLUSTERS);clus++){
        		P1[tind][clus]=P1[tind-1][clus];
        		for(int j=0;j<10;j++)
        			new_InitPhi[tind][clus*10+j]=new_InitPhi[tind-1][clus*10+j];
        	}
               Nc[tind] = Nc[tind - 1];
               if(tind==2){
            	   for(int i=0;i<25;i++){
            		   for(int c=0;c<10;c++){
            			   //printf("new_InitPhi[2][%d][%d]=%f\n",i,c,new_InitPhi[tind][i*10+c]);
            		   }
            	   }
               }
               // printf("Nc[%d] = %.16f\n", tind, Nc[tind]);
               int c = 0;
               //大于判断簇消失
           while (c < Nc[tind]) {
        	   eth_poll_periodic();
        	   float m=rand_gen_number[rand_gen_count++] ;
//            	   if(tind==14||tind==15)
//            	   printf("tind %d m=%f\n",tind,m);
                if (m > P_R) {
                    for (int i = 0; i < CLUSTER_RAYS; i++) {
                        new_azimuthT[c*CLUSTER_RAYS + i] = 0.0;
                        new_elevationT[c*CLUSTER_RAYS + i] = 0.0;
                        new_rT[c*CLUSTER_RAYS + i] = 0.0;
                        new_azimuthR[c*CLUSTER_RAYS + i] = 0.0;
                        new_elevationR[c*CLUSTER_RAYS + i] = 0.0;
                        new_rR[c*CLUSTER_RAYS + i] = 0.0;
                        new_InitPhi[tind][c*CLUSTER_RAYS + i] = 0.0;
                    }
                    P1[tind][c]=0;
                    new_tau_tilder[c] = 0.0;
                    new_Delay[c] = 1.0;
                    /*      printf("new_Delay[%d] = %.16f\n", c, new_Delay[c]);*/
                }
                c++;
               }
              //新簇的产生
               int N_new;
//               if(tind==14){
//            	   float test=rand_gen_number[rand_gen_count++];
//            	   printf("test[%d]=%f\n",tind,test);
//               }else {
                 N_new = poissrnd(N_new_avg);
//               }
                 //printf("N_new[%d]=%d\n",tind,N_new);
                // if (N_new[tind] > 0) {
                //  Nc[tind] = Nc[tind - 1] + N_new[tind];
                //  for (int n = 0; n < N_new[tind]; n++) {
                if (N_new > 0) {
                 Nc[tind] = Nc[tind] + N_new;
                 for (int n = 0; n < N_new; n++) {
                     int nn = CLUSTER_RAYS;
                     float D_n_Rt = Exprnd(para.d_Rx_mean) + para.d_Rx_min;
                     float D_n_Tt = Exprnd(para.d_Tx_mean) + para.d_Tx_min;
                    float AAoAt = (AAoA_variance[(yy_t-1)*para.square[1]*para.altitudes + (xx_t-1)*para.altitudes + zz_t - 1] * NorDis(0, 1) / 180) * pi + para.nu_A_R;
                    float AAoDt = (AAoD_variance[(yy_t-1)*para.square[1]*para.altitudes + (xx_t-1)*para.altitudes + zz_t - 1] * NorDis(0, 1) / 180) * pi + para.nu_A_R;
                    float EAoAt;
                    //printf("rand[%d]=%f\n",tind,rand_gen_number[rand_gen_count++]);
                    truncated_gaussian(EAoA_variance[(yy_t-1)*para.square[1]*para.altitudes + (xx_t-1)*para.altitudes + zz_t - 1] / 180 * pi,para.nu_A_R,-pi/2,-Theta_duct,1,&EAoAt);
                    float EAoDt;
                    //printf("next rand[%d]=%f\n",tind,rand_gen_number[rand_gen_count++]);
					truncated_gaussian(EAoD_variance[(yy_t-1)*para.square[1]*para.altitudes + (xx_t-1)*para.altitudes + zz_t - 1] / 180 * pi,para.nu_A_R,-pi/2,-Theta_duct,1,&EAoDt);
					//printf("%d,AAoDt=%.6f\n",tind,EAoDt);

                    // float D_n_Rt = D_n_Rt_exp[dnrnum] + para.d_Rx_min;
                    // float D_n_Tt = D_n_Tt_exp [dntnum]+ para.d_Tx_min;
                    // dnrnum  = dnrnum + 1;
                    //  dntnum  = dntnum + 1;

                   // printf("D_n_Tt=%.6f\n",D_n_Tt);
                    float Tsigmaxt = NorDis3(para.Tsigmax, para.sigmaxvar);
                    float Tsigmayt = NorDis3(para.Tsigmay, para.sigmayvar);
                    float Tsigmazt = NorDis3(para.Tsigmaz, para.sigmazvar);
                    float Rsigmaxt = NorDis3(para.Rsigmax, para.sigmaxvar);
                    float Rsigmayt = NorDis3(para.Rsigmay, para.sigmayvar);
                    float Rsigmazt = NorDis3(para.Rsigmaz, para.sigmazvar);
                    float dd_T1[CLUSTER_RAYS];
                    float dd_R1[CLUSTER_RAYS];
                    //printf("Rsigmazt = %.16f\n",Rsigmazt);
                    float new_T_a1[CLUSTER_RAYS] = {0};
                    float new_T_e1[CLUSTER_RAYS] = {0};
                    float new_T_r1[CLUSTER_RAYS] = {0};
                    float new_R_a1[CLUSTER_RAYS], new_R_e1[CLUSTER_RAYS], new_R_r1[CLUSTER_RAYS];
                    DiscrAngleLenEllipsoid222(0,CLUSTER_RAYS, D_n_Tt, AAoDt, EAoDt, Tsigmaxt, Tsigmayt, Tsigmazt,t_track,tind,dd_T1
                            ,new_T_a1, new_T_e1, new_T_r1);
                    DiscrAngleLenEllipsoid222(0,CLUSTER_RAYS, D_n_Rt, AAoAt, EAoAt, Rsigmaxt, Rsigmayt, Rsigmazt,r_track,tind,dd_R1
                            ,new_R_a1, new_R_e1, new_R_r1);
                    new_ini_pos_t[(Nc[tind - 1] + n) * 3] = t_track[tind * 3];
                    new_ini_pos_t[(Nc[tind - 1] + n) * 3 + 1] = t_track[tind * 3 + 1];
                    new_ini_pos_t[(Nc[tind - 1] + n) * 3 + 2] = t_track[tind * 3 + 2];
                    new_ini_pos_r[(Nc[tind - 1] + n) * 3] = r_track[tind * 3];
                    new_ini_pos_r[(Nc[tind - 1] + n) * 3 + 1] = r_track[tind * 3 + 1];
                    new_ini_pos_r[(Nc[tind - 1] + n) * 3 + 2] = r_track[tind * 3 + 2];

                    // 将结果追加到数组中 给新簇信息
                    for (int i = 0; i < nn; i++) {
                        new_azimuthT[(Nc[tind - 1] + n) * nn + i] = new_T_a1[i];
                        new_elevationT[(Nc[tind - 1] + n) * nn + i] = new_T_e1[i];
                        new_rT[(Nc[tind - 1] + n) * nn + i] = new_T_r1[i];

                        new_azimuthR[(Nc[tind - 1] + n) * nn + i] = new_R_a1[i];
                        new_elevationR[(Nc[tind - 1] + n) * nn + i] = new_R_e1[i];
                        new_rR[(Nc[tind - 1] + n) * nn + i] = new_R_r1[i];
//                        if(tind==2){
//                          printf("%d,new_azimuthT[%d][%d]=%.6f\n",tind,Nc[tind - 1] + n,i,new_azimuthT[(Nc[tind - 1] + n) * nn + i]);
//                          printf("%d,new_elevationT[%d][%d]=%.6f\n",tind,Nc[tind - 1] + n,i,new_elevationT[(Nc[tind - 1] + n) * nn + i]);
//                          printf("%d,new_rT[%d][%d]=%.6f\n",tind,Nc[tind - 1] + n,i,new_rT[(Nc[tind - 1] + n) * nn + i]);
//                        }
                    }

//                    float rand_delay = rand_gen_number[rand_gen_count++];
                    cnt++;

                    P1[tind][cnt]=pow(10,-randn_gen_number[randn_gen_count++]/10);

                    // printf("rand_delay = %.16f\n", rand_delay);
                    new_Delay[Nc[tind - 1] + n] = -para.DS_r * pow(10, DS[(yy_t-1)*para.square[1]*para.altitudes + (xx_t-1)*para.altitudes + zz_t - 1]) * log(rand_gen_number[rand_gen_count++]);//[num_rand_delay]
                    // num_rand_delay = num_rand_delay + 1;
                    for (int i = 0; i < nn; i++) {
                        new_InitPhi[tind][(Nc[tind - 1] + n) * nn + i] = (rand_gen_number[rand_gen_count++]) * 2 * pi;
                    }
                    //new_tau_tilder[Nc[tind - 1] + n] = 1;
                    new_tau_tilder[Nc[tind - 1] + n] = Exprnd(para.tau_tilder_mean) + para.tau_tilder_min;
                    //printf("tind %d tau=%f\n",tind,rand_gen_number[rand_gen_count++]);
                 }
              }
        }

        // 设置默认值
        float v_c = 0.0;
        float theta_A = 0.0;
        float theta_E = 0.0;
        float tb = 0.0;
        float DptT[CLUSTER_RAYS];
        float DqtR[CLUSTER_RAYS];
        //float Dpqt[MAX_RAYS];
        float mean_DptT = 0.0;
        float mean_DqtR = 0.0;

        //float T_pos_t[MAX_RAYS][3];
        //float R_pos_t[MAX_RAYS][3];
        float T_pos_t[3];
        float R_pos_t[3];

        /*
         * LoS distance is independent of the number of scattered clusters.
         * In the original source it was assigned only inside the Nc loop, so
         * a snapshot with Nc==0 later consumed an uninitialized stack value.
         */
        T_pos_t[0] = t_track[tind * 3];
        T_pos_t[1] = t_track[tind * 3 + 1];
        T_pos_t[2] = t_track[tind * 3 + 2];
        R_pos_t[0] = r_track[tind * 3];
        R_pos_t[1] = r_track[tind * 3 + 1];
        R_pos_t[2] = r_track[tind * 3 + 2];
        TravelLengthLoS(T_pos_t, R_pos_t, para.nu_E_T, para.nu_A_T,
                        0.0f, para.nu_E_R, para.nu_A_R, 0.0f,
                        &Dlos[tind]);

        //printf("Nc[%d] = %d\n", tind, Nc[tind]);

        for (int c = 0; c < Nc[tind]; c++) {//Nc[tind]MAX_CLUSTERS + 40
            for (int p = 0; p < MAX_MT; p++) {
                float deltap = p * para.delta_tx * para.lambda;
                //printf("deltap = %.16f\n", deltap);
                for (int q = 0; q < MAX_MR; q++) {
                    float deltaq = q * para.delta_rx * para.lambda;

                    T_pos_t[0] = t_track[tind * 3];
                    T_pos_t[1] = t_track[tind * 3 + 1];
                    T_pos_t[2] = t_track[tind * 3 + 2];
                    R_pos_t[0] = r_track[tind * 3];
                    R_pos_t[1] = r_track[tind * 3 + 1];
                    R_pos_t[2] = r_track[tind * 3 + 2];

                    float new2_ini_pos_t[3];
                    float new2_ini_pos_r[3];
                    new2_ini_pos_t[0] = new_ini_pos_t[c * 3];
                    new2_ini_pos_t[1] = new_ini_pos_t[c * 3 + 1];
                    new2_ini_pos_t[2] = new_ini_pos_t[c * 3 + 2];
                    new2_ini_pos_r[0] = new_ini_pos_r[c * 3];
                    new2_ini_pos_r[1] = new_ini_pos_r[c * 3 + 1];
                    new2_ini_pos_r[2] = new_ini_pos_r[c * 3 + 2];
                    //printf("tind = %d\n", tind);
                    //printf("Nc[%d] = %d\n", tind,Nc[tind]);
                    // 打印 T_pos_t 的所有元素
                    // printf("T_pos_t[0] = %.16f, T_pos_t[1] = %.16f, T_pos_t[2] = %.16f\n", T_pos_t[0], T_pos_t[1], T_pos_t[2]);
                    // // 打印 R_pos_t 的所有元素
                    // printf("R_pos_t[0] = %.16f, R_pos_t[1] = %.16f, R_pos_t[2] = %.16f\n", R_pos_t[0], R_pos_t[1], R_pos_t[2]);
                    // // 打印 new2_ini_pos_t 的所有元素
                    // printf("new2_ini_pos_t[0] = %.16f, new2_ini_pos_t[1] = %.16f, new2_ini_pos_t[2] = %.16f\n", new2_ini_pos_t[0], new2_ini_pos_t[1], new2_ini_pos_t[2]);
                    // // 打印 R_pos_t 的所有元素
                    // printf("new2_ini_pos_r[0] = %.16f, new2_ini_pos_r[1] = %.16f, new2_ini_pos_r[2] = %.16f\n", new2_ini_pos_r[0], new2_ini_pos_r[1], new2_ini_pos_r[2]);
                    float new2_azimuthR[CLUSTER_RAYS];
                    float new2_elevationR[CLUSTER_RAYS];
                    float new2_rR[CLUSTER_RAYS];
                    float new2_azimuthT[CLUSTER_RAYS];
                    float new2_elevationT[CLUSTER_RAYS];
                    float new2_rT[CLUSTER_RAYS];
                  
                    for (int i = 0; i < CLUSTER_RAYS; i++) {
                        new2_azimuthR[i] = new_azimuthR[c * CLUSTER_RAYS + i];
                        new2_elevationR[i] = new_elevationR[c * CLUSTER_RAYS + i];
                        new2_rR[i] = new_rR[c * CLUSTER_RAYS + i];
                        new2_azimuthT[i] = new_azimuthT[c * CLUSTER_RAYS + i];
                        new2_elevationT[i] = new_elevationT[c * CLUSTER_RAYS + i];
                        new2_rT[i] = new_rT[c * CLUSTER_RAYS + i]; 
                        if(1<tind&&tind<3){
//                        printf("%d new2_azimuthR[%d] = %.16f\n", c,i,new2_azimuthR[i]);
//                        printf("%d new2_elevationR[%d] = %.16f\n",tind,i,new2_elevationR[i]);
//                        printf("%d,new2_rR[%d] = %.16f\n", tind,i,new2_rR[i]);
//                        printf("%d new2_azimuthT[%d] = %.16f\n", c,i,new2_azimuthT[i]);
                       // printf("%d new2_elevationT[%d] = %.16f\n",c, i,new2_elevationT[i]);
//                        printf("%d,new2_rT[%d] = %.16f\n",tind, i,new2_rT[i]);
                        }
                    }

                    TravelLength3DSim(new2_ini_pos_t, T_pos_t, para.nu_E_T, para.nu_A_T, deltap, new2_rT, new2_elevationT, new2_azimuthT, DptT, 0, 0, 0, 0);
                    TravelLength3DSim(new2_ini_pos_r, R_pos_t, para.nu_E_R, para.nu_A_R, deltaq, new2_rR, new2_elevationR, new2_azimuthR, DqtR, 0, 0, 0, 0);
                    if(tind<5){
//                    printf("new_ini_pos_t[%d][0] = %.6f, new_ini_pos_t[%d][1] = %.6f, new_ini_pos_t[%d][2] = %.6f\n",c, new2_ini_pos_t[0], c, new2_ini_pos_t[1], c, new2_ini_pos_t[2]);
//
//                    printf("new_ini_pos_r[%d][0] = %.6f, new_ini_pos_r[%d][1] = %.6f, new_ini_pos_r[%d][2] = %.6f\n", c, new_ini_pos_r[c][0], c, new_ini_pos_r[c][1], c, new_ini_pos_r[c][2]);

                }
                    /////////已验证
//                    if(tind==2){
//						 for (int i = 0; i <10; i++) {
//							printf("%d,DptT[%d] = %.16f\n",c, i,DptT[i]);
//						  printf("DqtR[%d] = %.16f\n", i,DqtR[i]);
//						 }
//                    }
                    TravelLengthLoS(T_pos_t, R_pos_t, para.nu_E_T, para.nu_A_T, deltap, para.nu_E_R, para.nu_A_R, deltaq, &Dpqt);
                    Dlos[tind]=Dpqt;
                    // // 打印 T_pos_t 的所有元素
                    //printf("T_pos_t[0] = %.16f, T_pos_t[1] = %.16f, T_pos_t[2] = %.16f\n", T_pos_t[0], T_pos_t[1], T_pos_t[2]);
                    //// 打印 R_pos_t 的所有元素
                    // printf("R_pos_t[0] = %.16f, R_pos_t[1] = %.16f, R_pos_t[2] = %.16f\n", R_pos_t[0], R_pos_t[1], R_pos_t[2]);
//                    if(tind==3)
//                         printf("直线距离 Dpqt: %f\n", Dpqt);
                    if(1<tind&&tind<3){
                    	for(int i=0;i<10;i++){
//							printf("%d new2_azimuthR[%d] = %.16f\n", tind,i,new2_azimuthR[i]);
//							printf("%d new2_elevationR[%d] = %.16f\n",tind,i,new2_elevationR[i]);
//							printf("%d,new2_rR[%d] = %.16f\n", tind,i,new2_rR[i]);
//                    		printf("%d new2_azimuthT[%d] = %.16f\n", tind,i,new2_azimuthT[i]);
//							printf("%d new2_elevationT[%d] = %.16f\n",tind, i,new2_elevationT[i]);
//							printf("%d,new2_rT[%d] = %.16f\n",tind, i,new2_rT[i]);
                    	}
//                        printf("%d new2_ini_pos_t[0] = %.6f, new2_ini_pos_t[1] = %.6f, new2_ini_pos_t[2] = %.6f\n", tind,new2_ini_pos_t[0], new2_ini_pos_t[1], new2_ini_pos_t[2]);
//                        printf("%d new2_ini_pos_r[0] = %.6f, new2_ini_pos_r[1] = %.6f, new2_ini_pos_r[2] = %.6f\n", tind,new2_ini_pos_r[0], new2_ini_pos_r[1], new2_ini_pos_r[2]);
                    }
                    float dm = 0.0;
                    LengthCACZ(tind,new2_ini_pos_t[0], new2_ini_pos_t[1], new2_ini_pos_t[2], new2_ini_pos_r[0], new2_ini_pos_r[1], new2_ini_pos_r[2],
                        new2_elevationT, new2_azimuthT, new2_rT, new2_elevationR, new2_azimuthR, new2_rR, &dm);
                    if(tind==2){
                        //printf("%d,dm = %.16f\n",tind, dm);
                    }

                // float mean_DptT;
                // float mean_DqtR;
                calculateMean(DptT, CLUSTER_RAYS,&mean_DptT);
                calculateMean(DqtR, CLUSTER_RAYS,&mean_DqtR);
                // printf("mean_DptT = %.16f\n", mean_DptT);
                // printf("mean_DqtR = %.16f\n", mean_DqtR);
                D_Sum[p * MAX_MR * MAX_TIME *  (MAX_CLUSTERS + ADD_CLUSTERS) + q * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind *  (MAX_CLUSTERS + ADD_CLUSTERS) + c] = mean_DptT + mean_DqtR + dm;
                // printf("D_Sum[%d]= %.16f\n", p * MAX_MR * MAX_TIME *  Nc[tind] + q * MAX_TIME * Nc[tind] + tind *  Nc[tind] + c,
                //        D_Sum[p * MAX_MR * MAX_TIME *  Nc[tind] + q * MAX_TIME * Nc[tind] + tind *  Nc[tind] + c]);
                // printf("D_Sum[%d]= %.16f\n", p * MAX_MR * MAX_TIME * (MAX_CLUSTERS + 40) + q * MAX_TIME * (MAX_CLUSTERS + 40) + tind * (MAX_CLUSTERS + 40) + c,
                //        D_Sum[p * MAX_MR * MAX_TIME * (MAX_CLUSTERS + 40) + q * MAX_TIME * (MAX_CLUSTERS + 40) + tind * (MAX_CLUSTERS + 40) + c]);
            // xor_temp=Delay_t(p,q,tind,c)~=zeros(size(Delay_t(p,q,tind,c))); % 判断虚拟链路延迟是否为零
            // Delay_t(p,q,tind,c)=Delay_t(p,q,tind,c)+~xor_temp; % 如果延迟为零,则进行调整
                
                //nlos    
                Delay_t[p * MAX_MR * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + q * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c] = 
                         new_Delay[c] + D_Sum[p * MAX_MR * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + q * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c] / para.c;
                        //  printf("para.c= %d\n", para.c);
                        //printf("new_Delay [%d]= %.16f\n",c, new_Delay[c]);
                // 判断延迟是否为零
                // float xor_temp;
                // xor_temp = (Delay_t[p * MAX_MR * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + q * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c] != 0);
                // 如果延迟为零,则进行调整
                if (Delay_t[p * MAX_MR * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + q * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c] == 0) {
                 Delay_t[p * MAX_MR * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + q * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c] = 1;
                }
                //los
                int index_Delay_t_los = p * MAX_MR * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + q * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + 0;
                Delay_t[index_Delay_t_los] = Dpqt / para.c;
                // printf("Delay_t[%d]= %.16f\n", p * MAX_MR * MAX_TIME *  Nc[tind] + q * MAX_TIME * Nc[tind] + tind * Nc[tind] + c,
                //        Delay_t[p * MAX_MR * MAX_TIME *  Nc[tind] + q * MAX_TIME * Nc[tind] + tind *  Nc[tind] + c]);
                }
            }
        }
        //波导簇演进
       int  new_totalRays_duct = 0;
        if (tind == 0) {
                    // 初始化数组 t=0时刻为初始簇
                    for (int c = 0; c < Nc0; c++) {
                        for (int i = 0; i < CLUSTER_RAYS; i++) {
                            new_azimuthT_duct[c * CLUSTER_RAYS + i] = azimuthT_duct[new_totalRays_duct + i];
                            new_elevationT_duct[c * CLUSTER_RAYS + i] = elevationT_duct[new_totalRays_duct + i];
                            new_rT_duct[c * CLUSTER_RAYS + i] = rT_duct[new_totalRays_duct + i];
                            new_azimuthR_duct[c * CLUSTER_RAYS + i] = azimuthR_duct[new_totalRays_duct + i];
                            new_elevationR_duct[c * CLUSTER_RAYS + i] = elevationR_duct[new_totalRays_duct + i];
                            new_rR_duct[c * CLUSTER_RAYS + i] = rR_duct[new_totalRays_duct + i];
                            new_InitPhi_duct[0][c * CLUSTER_RAYS + i] = InitPhi_duct[c * CLUSTER_RAYS + i];
                            //new2_ini_pos_t[c][i] = new_ini_pos_t[new_totalRays + i];
                            //new2_ini_pos_r[c][i] = new_ini_pos_r[new_totalRays + i];
                        }
                        /* totalRaysR += n[c];*/
                        new_totalRays_duct += CLUSTER_RAYS;
                        new_ini_pos_t_duct[c * 3] = t_track[0];
                        new_ini_pos_t_duct[c * 3 + 1] = t_track[1];
                        new_ini_pos_t_duct[c * 3 + 2] = t_track[2];
                        new_ini_pos_r_duct[c * 3] = r_track[0];
                        new_ini_pos_r_duct[c * 3 + 1] = r_track[1];
                        new_ini_pos_r_duct[c * 3 + 2] = r_track[2];
                        new_tau_tilder_duct[c] = tau_tilder_duct[c];
                        new_Delay_duct[c] = Delay_duct[c];
                        // printf("new_Delay[%d] = %.16f\n", c, new_Delay[c]);
                    }
        //            for(int i=0;i<20;i++){
        //            	for(int j=0;j<10;j++){
        //            		printf("new_InitPhi[%d][%d]=%f\n",i,j,new_InitPhi[i*10+j]);
        //            	}
        //            }
                }
                else {
                	for (int clus=0;clus<(MAX_CLUSTERS + ADD_CLUSTERS);clus++){
                		P1_duct[tind][clus]=P1_duct[tind-1][clus];
                		for(int j=0;j<10;j++)
                			new_InitPhi_duct[tind][clus*10+j]=new_InitPhi_duct[tind-1][clus*10+j];
                	}
                       Nc1[tind] = Nc1[tind - 1];
                       if(tind==2){
                    	   for(int i=0;i<25;i++){
                    		   for(int c=0;c<10;c++){
                    			   //printf("new_InitPhi[2][%d][%d]=%f\n",i,c,new_InitPhi[tind][i*10+c]);
                    		   }
                    	   }
                       }
                       // printf("Nc[%d] = %.16f\n", tind, Nc[tind]);
                       int c = 0;
                       //大于判断簇消失
                   while (c < Nc1[tind]) {
                	   eth_poll_periodic();
                	   float m=rand_gen_number[rand_gen_count++] ;
        //            	   if(tind==14||tind==15)
        //            	   printf("tind %d m=%f\n",tind,m);
                        if (m > P_R) {
                            for (int i = 0; i < CLUSTER_RAYS; i++) {
                                new_azimuthT_duct[c*CLUSTER_RAYS + i] = 0.0;
                                new_elevationT_duct[c*CLUSTER_RAYS + i] = 0.0;
                                new_rT_duct[c*CLUSTER_RAYS + i] = 0.0;
                                new_azimuthR_duct[c*CLUSTER_RAYS + i] = 0.0;
                                new_elevationR_duct[c*CLUSTER_RAYS + i] = 0.0;
                                new_rR_duct[c*CLUSTER_RAYS + i] = 0.0;
                                new_InitPhi_duct[tind][c*CLUSTER_RAYS + i] = 0.0;
                            }
                            P1_duct[tind][c]=0;
                            new_tau_tilder_duct[c] = 0.0;
                            new_Delay_duct[c] = 1.0;
                            /*      printf("new_Delay[%d] = %.16f\n", c, new_Delay[c]);*/
                        }
                        c++;
                       }
                      //新簇的产生
                       int N_new;
        //               if(tind==14){
        //            	   float test=rand_gen_number[rand_gen_count++];
        //            	   printf("test[%d]=%f\n",tind,test);
        //               }else {
                         N_new = poissrnd(N_new_avg);
        //               }
                         //printf("N_new[%d]=%d\n",tind,N_new);
                        // if (N_new[tind] > 0) {
                        //  Nc[tind] = Nc[tind - 1] + N_new[tind];
                        //  for (int n = 0; n < N_new[tind]; n++) {
                        if (N_new > 0) {
                         Nc1[tind] = Nc1[tind] + N_new;
                         for (int n = 0; n < N_new; n++) {
                             int nn = CLUSTER_RAYS;
                             float D_n_Rt = Exprnd(para.d_Rx_mean) + para.d_Rx_min;
                             float D_n_Tt = Exprnd(para.d_Tx_mean) + para.d_Tx_min;
                            float AAoAt_duct ;
                            float AAoDt_duct ;
                            float EAoAt_duct;
                            float EAoDt_duct;
                            truncated_gaussian(AAoA_variance[(yy_t-1)*para.square[1]*para.altitudes + (xx_t-1)*para.altitudes + zz_t - 1] / 180 * pi,para.nu_A_R,Theta_LoS[tind]-Theta_duct,Theta_LoS[tind]+Theta_duct,1,&AAoAt_duct);
                            truncated_gaussian(AAoD_variance[(yy_t-1)*para.square[1]*para.altitudes + (xx_t-1)*para.altitudes + zz_t - 1] / 180 * pi,para.nu_A_R,Theta_LoS[tind]-Theta_duct,Theta_LoS[tind]+Theta_duct,1,&AAoDt_duct);

                            //printf("rand[%d]=%f\n",tind,rand_gen_number[rand_gen_count++]);
                            truncated_gaussian(EAoA_variance[(yy_t-1)*para.square[1]*para.altitudes + (xx_t-1)*para.altitudes + zz_t - 1] / 180 * pi,para.nu_A_R,-Theta_duct,Theta_duct,1,&EAoAt_duct);

                            //printf("next rand[%d]=%f\n",tind,rand_gen_number[rand_gen_count++]);
        					truncated_gaussian(EAoD_variance[(yy_t-1)*para.square[1]*para.altitudes + (xx_t-1)*para.altitudes + zz_t - 1] / 180 * pi,para.nu_A_R,-Theta_duct,Theta_duct,1,&EAoDt_duct);
        					//printf("%d,AAoDt=%.6f\n",tind,EAoDt_duct);

                            // float D_n_Rt = D_n_Rt_exp[dnrnum] + para.d_Rx_min;
                            // float D_n_Tt = D_n_Tt_exp [dntnum]+ para.d_Tx_min;
                            // dnrnum  = dnrnum + 1;
                            //  dntnum  = dntnum + 1;

                           // printf("D_n_Tt=%.6f\n",D_n_Tt);
                            float Tsigmaxt_duct = NorDis3(para.Tsigmax, para.sigmaxvar);
                            float Tsigmayt_duct = NorDis3(para.Tsigmay, para.sigmayvar);
                            float Tsigmazt_duct = NorDis3(para.Tsigmaz, para.sigmazvar);
                            float Rsigmaxt_duct = NorDis3(para.Rsigmax, para.sigmaxvar);
                            float Rsigmayt_duct = NorDis3(para.Rsigmay, para.sigmayvar);
                            float Rsigmazt_duct = NorDis3(para.Rsigmaz, para.sigmazvar);
//                            if(tind==2)
//                            printf("Rsigmazt = %.16f\n",Rsigmazt_duct);
                            float new_T_a1_duct[CLUSTER_RAYS] = {0};
                            float new_T_e1_duct[CLUSTER_RAYS] = {0};
                            float new_T_r1_duct[CLUSTER_RAYS] = {0};
                            float new_R_a1_duct[CLUSTER_RAYS], new_R_e1_duct[CLUSTER_RAYS], new_R_r1_duct[CLUSTER_RAYS];
                            DiscrAngleLenEllipsoid(0,CLUSTER_RAYS, D_n_Tt, AAoDt_duct, EAoDt_duct, Tsigmaxt_duct, Tsigmayt_duct, Tsigmazt_duct
                                    ,new_T_a1_duct, new_T_e1_duct, new_T_r1_duct);
                            DiscrAngleLenEllipsoid(0,CLUSTER_RAYS, D_n_Rt, AAoAt_duct, EAoAt_duct, Rsigmaxt_duct, Rsigmayt_duct, Rsigmazt_duct
                                    ,new_R_a1_duct, new_R_e1_duct, new_R_r1_duct);
                            new_ini_pos_t_duct[(Nc1[tind - 1] + n) * 3] = t_track[tind * 3];
                            new_ini_pos_t_duct[(Nc1[tind - 1] + n) * 3 + 1] = t_track[tind * 3 + 1];
                            new_ini_pos_t_duct[(Nc1[tind - 1] + n) * 3 + 2] = t_track[tind * 3 + 2];
                            new_ini_pos_r_duct[(Nc1[tind - 1] + n) * 3] = r_track[tind * 3];
                            new_ini_pos_r_duct[(Nc1[tind - 1] + n) * 3 + 1] = r_track[tind * 3 + 1];
                            new_ini_pos_r_duct[(Nc1[tind - 1] + n) * 3 + 2] = r_track[tind * 3 + 2];

                            // 将结果追加到数组中 给新簇信息
                            for (int i = 0; i < nn; i++) {
                                new_azimuthT_duct[(Nc1[tind - 1] + n) * nn + i] = new_T_a1_duct[i];
                                new_elevationT_duct[(Nc1[tind - 1] + n) * nn + i] = new_T_e1_duct[i];
                                new_rT_duct[(Nc1[tind - 1] + n) * nn + i] = new_T_r1_duct[i];

                                new_azimuthR_duct[(Nc1[tind - 1] + n) * nn + i] = new_R_a1_duct[i];
                                new_elevationR_duct[(Nc1[tind - 1] + n) * nn + i] = new_R_e1_duct[i];
                                new_rR_duct[(Nc1[tind - 1] + n) * nn + i] = new_R_r1_duct[i];
//                                if(tind==2){
//                                  printf("%d,new_azimuthT[%d][%d]=%.6f\n",tind,Nc1[tind - 1] + n,i,new_azimuthT_duct[(Nc1[tind - 1] + n) * nn + i]);
//                                  printf("%d,new_elevationT[%d][%d]=%.6f\n",tind,Nc1[tind - 1] + n,i,new_elevationT_duct[(Nc1[tind - 1] + n) * nn + i]);
//                                  printf("%d,new_rT[%d][%d]=%.6f\n",tind,Nc1[tind - 1] + n,i,new_rT_duct[(Nc1[tind - 1] + n) * nn + i]);
//                                }
                            }

        //                    float rand_delay = rand_gen_number[rand_gen_count++];
                            cnt1++;

                            P1_duct[tind][cnt1]=pow(10,-randn_gen_number[randn_gen_count++]/10);

                            // printf("rand_delay = %.16f\n", rand_delay);
                            new_Delay_duct[Nc1[tind - 1] + n] = -para.DS_r * pow(10, DS[(yy_t-1)*para.square[1]*para.altitudes + (xx_t-1)*para.altitudes + zz_t - 1]) * log(rand_gen_number[rand_gen_count++]);//[num_rand_delay]
                            // num_rand_delay = num_rand_delay + 1;
                            for (int i = 0; i < nn; i++) {
                                new_InitPhi_duct[tind][(Nc1[tind - 1] + n) * nn + i] = (rand_gen_number[rand_gen_count++]) * 2 * pi;
                            }
                            //new_tau_tilder[Nc[tind - 1] + n] = 1;
                            new_tau_tilder_duct[Nc1[tind - 1] + n] = Exprnd(para.tau_tilder_mean) + para.tau_tilder_min;
                            //printf("tind %d tau=%f\n",tind,rand_gen_number[rand_gen_count++]);
                         }
                      }
                }


                float DptT_duct[CLUSTER_RAYS];
                float DqtR_duct[CLUSTER_RAYS];
                //float Dpqt[MAX_RAYS];


                //float T_pos_t[MAX_RAYS][3];
                //float R_pos_t[MAX_RAYS][3];
                float T_pos_t_duct[3];
                float R_pos_t_duct[3];

                //printf("Nc[%d] = %d\n", tind, Nc[tind]);

                for (int c = 0; c < Nc1[tind]; c++) {//Nc[tind]MAX_CLUSTERS + 40
                    for (int p = 0; p < MAX_MT; p++) {
                        float deltap = p * para.delta_tx * para.lambda;
                        //printf("deltap = %.16f\n", deltap);
                        for (int q = 0; q < MAX_MR; q++) {
                            float deltaq = q * para.delta_rx * para.lambda;

                            T_pos_t_duct[0] = t_track[tind * 3];
                            T_pos_t_duct[1] = t_track[tind * 3 + 1];
                            T_pos_t_duct[2] = t_track[tind * 3 + 2];
                            R_pos_t_duct[0] = r_track[tind * 3];
                            R_pos_t_duct[1] = r_track[tind * 3 + 1];
                            R_pos_t_duct[2] = r_track[tind * 3 + 2];

                            float new2_ini_pos_t_duct[3];
                            float new2_ini_pos_r_duct[3];
                            new2_ini_pos_t_duct[0] = new_ini_pos_t_duct[c * 3];
                            new2_ini_pos_t_duct[1] = new_ini_pos_t_duct[c * 3 + 1];
                            new2_ini_pos_t_duct[2] = new_ini_pos_t_duct[c * 3 + 2];
                            new2_ini_pos_r_duct[0] = new_ini_pos_r_duct[c * 3];
                            new2_ini_pos_r_duct[1] = new_ini_pos_r_duct[c * 3 + 1];
                            new2_ini_pos_r_duct[2] = new_ini_pos_r_duct[c * 3 + 2];
                            //printf("tind = %d\n", tind);
                            //printf("Nc[%d] = %d\n", tind,Nc[tind]);
                            // 打印 T_pos_t 的所有元素
                            // printf("T_pos_t[0] = %.16f, T_pos_t[1] = %.16f, T_pos_t[2] = %.16f\n", T_pos_t[0], T_pos_t[1], T_pos_t[2]);
                            // // 打印 R_pos_t 的所有元素
                            // printf("R_pos_t[0] = %.16f, R_pos_t[1] = %.16f, R_pos_t[2] = %.16f\n", R_pos_t[0], R_pos_t[1], R_pos_t[2]);
                            // // 打印 new2_ini_pos_t 的所有元素
                            // printf("new2_ini_pos_t[0] = %.16f, new2_ini_pos_t[1] = %.16f, new2_ini_pos_t[2] = %.16f\n", new2_ini_pos_t[0], new2_ini_pos_t[1], new2_ini_pos_t[2]);
                            // // 打印 R_pos_t 的所有元素
                            // printf("new2_ini_pos_r[0] = %.16f, new2_ini_pos_r[1] = %.16f, new2_ini_pos_r[2] = %.16f\n", new2_ini_pos_r[0], new2_ini_pos_r[1], new2_ini_pos_r[2]);
                            float new2_azimuthR_duct[CLUSTER_RAYS];
                            float new2_elevationR_duct[CLUSTER_RAYS];
                            float new2_rR_duct[CLUSTER_RAYS];
                            float new2_azimuthT_duct[CLUSTER_RAYS];
                            float new2_elevationT_duct[CLUSTER_RAYS];
                            float new2_rT_duct[CLUSTER_RAYS];

                            for (int i = 0; i < CLUSTER_RAYS; i++) {
                                new2_azimuthR_duct[i] = new_azimuthR_duct[c * CLUSTER_RAYS + i];
                                new2_elevationR_duct[i] = new_elevationR_duct[c * CLUSTER_RAYS + i];
                                new2_rR_duct[i] = new_rR_duct[c * CLUSTER_RAYS + i];
                                new2_azimuthT_duct[i] = new_azimuthT_duct[c * CLUSTER_RAYS + i];
                                new2_elevationT_duct[i] = new_elevationT_duct[c * CLUSTER_RAYS + i];
                                new2_rT_duct[i] = new_rT_duct[c * CLUSTER_RAYS + i];
                                if(1<tind&&tind<3){
//                                printf("%d new2_azimuthR[%d] = %.16f\n", c,i,new2_azimuthR[i]);
//                                printf("%d new2_elevationR[%d] = %.16f\n",tind,i,new2_elevationR[i]);
//                                printf("%d,new2_rR[%d] = %.16f\n", tind,i,new2_rR[i]);
//                                printf("%d new2_azimuthT[%d] = %.16f\n", c,i,new2_azimuthT_duct[i]);
//                                printf("%d new2_elevationT[%d] = %.16f\n",c, i,new2_elevationT_duct[i]);
//                                printf("%d,new2_rT[%d] = %.16f\n",c, i,new2_rT_duct[i]);
                                }
                            }

                            TravelLength3DSim(new2_ini_pos_t_duct, T_pos_t_duct, para.nu_E_T, para.nu_A_T, deltap, new2_rT_duct, new2_elevationT_duct, new2_azimuthT_duct, DptT_duct, 0, 0, 0, 0);
                            TravelLength3DSim(new2_ini_pos_r_duct, R_pos_t_duct, para.nu_E_R, para.nu_A_R, deltaq, new2_rR_duct, new2_elevationR_duct, new2_azimuthR_duct, DqtR_duct, 0, 0, 0, 0);
                            if(tind==2){
                            //printf("new_ini_pos_t[%d][0] = %.6f, new_ini_pos_t[%d][1] = %.6f, new_ini_pos_t[%d][2] = %.6f\n",c, new2_ini_pos_t_duct[0], c, new2_ini_pos_t_duct[1], c, new2_ini_pos_t_duct[2]);
        //
        //                    printf("new_ini_pos_r[%d][0] = %.6f, new_ini_pos_r[%d][1] = %.6f, new_ini_pos_r[%d][2] = %.6f\n", c, new_ini_pos_r[c][0], c, new_ini_pos_r[c][1], c, new_ini_pos_r[c][2]);

                        }
                            /////////已验证
//                            if(tind==2){
//        						 for (int i = 0; i <10; i++) {
//        							printf("%d,DptT[%d] = %.16f\n",c, i,DptT_duct[i]);
//        						  printf("DqtR[%d] = %.16f\n", i,DqtR_duct[i]);
//        						 }
//                            }
                            TravelLengthLoS(T_pos_t_duct, R_pos_t_duct, para.nu_E_T, para.nu_A_T, deltap, para.nu_E_R, para.nu_A_R, deltaq, &Dpqt_duct);
                            Dlos_duct[tind]=Dpqt_duct;
                            // // 打印 T_pos_t 的所有元素
                            //printf("T_pos_t[0] = %.16f, T_pos_t[1] = %.16f, T_pos_t[2] = %.16f\n", T_pos_t[0], T_pos_t[1], T_pos_t[2]);
                            //// 打印 R_pos_t 的所有元素
                            // printf("R_pos_t[0] = %.16f, R_pos_t[1] = %.16f, R_pos_t[2] = %.16f\n", R_pos_t[0], R_pos_t[1], R_pos_t[2]);
        //                    if(tind==3)
        //                         printf("直线距离 Dpqt: %f\n", Dpqt);
                            if(1<tind&&tind<3){
                            	for(int i=0;i<10;i++){
        //							printf("%d new2_azimuthR[%d] = %.16f\n", tind,i,new2_azimuthR[i]);
        //							printf("%d new2_elevationR[%d] = %.16f\n",tind,i,new2_elevationR[i]);
        //							printf("%d,new2_rR[%d] = %.16f\n", tind,i,new2_rR[i]);
        //                    		printf("%d new2_azimuthT[%d] = %.16f\n", tind,i,new2_azimuthT[i]);
        //							printf("%d new2_elevationT[%d] = %.16f\n",tind, i,new2_elevationT[i]);
        //							printf("%d,new2_rT[%d] = %.16f\n",tind, i,new2_rT[i]);
                            	}
        //                        printf("%d new2_ini_pos_t[0] = %.6f, new2_ini_pos_t[1] = %.6f, new2_ini_pos_t[2] = %.6f\n", tind,new2_ini_pos_t[0], new2_ini_pos_t[1], new2_ini_pos_t[2]);
        //                        printf("%d new2_ini_pos_r[0] = %.6f, new2_ini_pos_r[1] = %.6f, new2_ini_pos_r[2] = %.6f\n", tind,new2_ini_pos_r[0], new2_ini_pos_r[1], new2_ini_pos_r[2]);
                            }
                            float dm_duct = 0.0;
                            LengthCACZ(tind,new2_ini_pos_t_duct[0], new2_ini_pos_t_duct[1], new2_ini_pos_t_duct[2], new2_ini_pos_r_duct[0], new2_ini_pos_r_duct[1], new2_ini_pos_r_duct[2],
                                new2_elevationT_duct, new2_azimuthT_duct, new2_rT_duct, new2_elevationR_duct, new2_azimuthR_duct, new2_rR_duct, &dm_duct);
                            if(tind==2){
                                //printf("%d,dm = %.16f\n",tind, dm);
                            }

                        // float mean_DptT;
                        // float mean_DqtR;
                        calculateMean(DptT_duct, CLUSTER_RAYS,&mean_DptT);
                        calculateMean(DqtR_duct, CLUSTER_RAYS,&mean_DqtR);
                        // printf("mean_DptT = %.16f\n", mean_DptT);
                        // printf("mean_DqtR = %.16f\n", mean_DqtR);
                        D_Sum_duct[p * MAX_MR * MAX_TIME *  (MAX_CLUSTERS + ADD_CLUSTERS) + q * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind *  (MAX_CLUSTERS + ADD_CLUSTERS) + c] = mean_DptT + mean_DqtR + dm_duct;
                        // printf("D_Sum[%d]= %.16f\n", p * MAX_MR * MAX_TIME *  Nc[tind] + q * MAX_TIME * Nc[tind] + tind *  Nc[tind] + c,
                        //        D_Sum[p * MAX_MR * MAX_TIME *  Nc[tind] + q * MAX_TIME * Nc[tind] + tind *  Nc[tind] + c]);
                        // printf("D_Sum[%d]= %.16f\n", p * MAX_MR * MAX_TIME * (MAX_CLUSTERS + 40) + q * MAX_TIME * (MAX_CLUSTERS + 40) + tind * (MAX_CLUSTERS + 40) + c,
                        //        D_Sum[p * MAX_MR * MAX_TIME * (MAX_CLUSTERS + 40) + q * MAX_TIME * (MAX_CLUSTERS + 40) + tind * (MAX_CLUSTERS + 40) + c]);
                    // xor_temp=Delay_t(p,q,tind,c)~=zeros(size(Delay_t(p,q,tind,c))); % 判断虚拟链路延迟是否为零
                    // Delay_t(p,q,tind,c)=Delay_t(p,q,tind,c)+~xor_temp; % 如果延迟为零,则进行调整

                        //nlos
                        Delay_t_duct[p * MAX_MR * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + q * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c] =
                                 new_Delay_duct[c] + D_Sum_duct[p * MAX_MR * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + q * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c] / para.c;
                                //  printf("para.c= %d\n", para.c);
                                //printf("new_Delay [%d]= %.16f\n",c, new_Delay[c]);
                        // 判断延迟是否为零
                        // float xor_temp;
                        // xor_temp = (Delay_t[p * MAX_MR * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + q * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c] != 0);
                        // 如果延迟为零,则进行调整
                        if (Delay_t_duct[p * MAX_MR * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + q * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c] == 0) {
                         Delay_t_duct[p * MAX_MR * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + q * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c] = 1;
                        }
                        //los
                        int index_Delay_t_los_duct = p * MAX_MR * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + q * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + 0;
                        Delay_t_duct[index_Delay_t_los_duct] = Dpqt_duct / para.c;
                        }
                    }
                }
                        // printf("Delay_t[%d]= %.16f\n", p * MAX_MR * MAX_TIME *  Nc[tind] + q * MAX_TIME * Nc[tind] + tind * Nc[tind] + c,
                        //        Delay_t[p * MAX_MR * MAX_TIME *  Nc[tind] + q * MAX_TIME * Nc[tind] + tind *  Nc[tind] + c]);
    }

    //初始化Delay_t_permuted
    chdbg("dynamic cluster loop done");
for (int q = 0; q < MAX_MR; q++) {
    for (int p = 0; p < MAX_MT; p++) {
    for (int tind = 0; tind < MAX_TIME; tind++) {
        eth_poll_periodic();
        for (int c = 0; c < (MAX_CLUSTERS + ADD_CLUSTERS); c++) {
                Delay_t_permuted[q * MAX_MT * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + p * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c] = 1.0;
            }
        }
    }
}
    for (int q = 0; q < MAX_MR; q++) {
        for (int p = 0; p < MAX_MT; p++) {
        for (int tind = 0; tind < MAX_TIME; tind++) {
            eth_poll_periodic();
            for (int c = 0; c < MAX_CLUSTERS + ADD_CLUSTERS; c++) {
                    Delay_t_permuted[q * MAX_MT * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + p * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c] 
                            = Delay_t[q * MAX_MT * MAX_TIME *(MAX_CLUSTERS + ADD_CLUSTERS) + p * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c];

                }
            }
        }
    }

int time_length = para.T_length; // 时间维度的长度


float d_t[t_num_points * (MAX_CLUSTERS + ADD_CLUSTERS)];
        for (int tind = 0; tind < t_num_points; tind++) {
            eth_poll_periodic();
            for (int c = 0; c < (MAX_CLUSTERS + ADD_CLUSTERS); c++) {
                    d_t[tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c] = Delay_t_permuted[0 * MAX_MT * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + 0 * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) 
                             + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c];
    }
}

// 初始化 d_time
int d_time_rows = t_num_points;
int d_time_cols = (MAX_CLUSTERS + ADD_CLUSTERS);
float d_time[d_time_rows * d_time_cols];
for (int i = 0; i < d_time_rows * d_time_cols; i++) {
    d_time[i] = 1.0;
}
// 填充 d_time
for (int i = 0; i < d_time_rows; i++) {
    int v = 0; // 当前行d_time的有效元素计数器
    for (int c = 0; c < (MAX_CLUSTERS + ADD_CLUSTERS); c++) {
        // 检查d_t当前元素是否小于1.0
        if (d_t[i * (MAX_CLUSTERS + ADD_CLUSTERS) + c] < 1.0) {
            if (v < d_time_cols) { // 确保不越界
                d_time[i * d_time_cols + v] = d_t[i * (MAX_CLUSTERS + ADD_CLUSTERS) + c];
                 //printf("d_time[%d] = %.16f\n", i * d_time_cols + v, d_time[i * d_time_cols + v]);
                v++; // 计数器递增
            }
        }
        // 若d_t元素≥1.0,直接跳过,v不增加
    }
}

//波导簇延时数据
for (int q = 0; q < MAX_MR; q++) {
    for (int p = 0; p < MAX_MT; p++) {
    for (int tind = 0; tind < MAX_TIME; tind++) {
        eth_poll_periodic();
        for (int c = 0; c < (MAX_CLUSTERS + ADD_CLUSTERS); c++) {
                Delay_t_permuted_duct[q * MAX_MT * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + p * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c] = 1.0;
            }
        }
    }
}
    for (int q = 0; q < MAX_MR; q++) {
        for (int p = 0; p < MAX_MT; p++) {
        for (int tind = 0; tind < MAX_TIME; tind++) {
            eth_poll_periodic();
            for (int c = 0; c < MAX_CLUSTERS + ADD_CLUSTERS; c++) {
                    Delay_t_permuted_duct[q * MAX_MT * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + p * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c]
                            = Delay_t_duct[q * MAX_MT * MAX_TIME *(MAX_CLUSTERS + ADD_CLUSTERS) + p * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c];

                }
            }
        }
    }


float d_t_duct[t_num_points * (MAX_CLUSTERS + ADD_CLUSTERS)];
        for (int tind = 0; tind < t_num_points; tind++) {
            eth_poll_periodic();
            for (int c = 0; c < (MAX_CLUSTERS + ADD_CLUSTERS); c++) {
                    d_t_duct[tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c] = Delay_t_permuted_duct[0 * MAX_MT * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS) + 0 * MAX_TIME * (MAX_CLUSTERS + ADD_CLUSTERS)
                             + tind * (MAX_CLUSTERS + ADD_CLUSTERS) + c];
    }
}


float d_time_duct[d_time_rows * d_time_cols];
for (int i = 0; i < d_time_rows * d_time_cols; i++) {
    d_time_duct[i] = 1.0;
}
// 填充 d_time
for (int i = 0; i < d_time_rows; i++) {
    int v = 0; // 当前行d_time的有效元素计数器
    for (int c = 0; c < (MAX_CLUSTERS + ADD_CLUSTERS); c++) {
        // 检查d_t当前元素是否小于1.0
        if (d_t_duct[i * (MAX_CLUSTERS + ADD_CLUSTERS) + c] < 1.0) {
            if (v < d_time_cols) { // 确保不越界
                d_time_duct[i * d_time_cols + v] = d_t_duct[i * (MAX_CLUSTERS + ADD_CLUSTERS) + c];
                 //printf("d_time[%d] = %.16f\n", i * d_time_cols + v, d_time[i * d_time_cols + v]);
                v++; // 计数器递增
            }
        }
        // 若d_t元素≥1.0,直接跳过,v不增加
    }
}





chdbg("path power loop begin");
for (int tind=0;tind<t_num_points-1;tind++){
    eth_poll_periodic();
	// printf("tind = %d\n", tind);
	int xx_tt = 0, yy_tt = 0, zz_tt = 0;
	float h_tt_track_tind[3] = { t_track[3*tind], t_track[3*tind + 1], t_track[3*tind + 2] };
	xx_tt = ceil(h_tt_track_tind[0] / para.D_g);
	yy_tt = ceil(h_tt_track_tind[1] / para.D_g);
	zz_tt = ceil(h_tt_track_tind[2] / para.delet_altitude);
    for (int i=0; i<(MAX_CLUSTERS + ADD_CLUSTERS);i++){
    	if(i==0){
    		Pow_FPGA[tind][i]=1;
    		Pow_FPGA_duct[tind][i]=1;
    	}
    	else{
    	Pow_FPGA[tind][i]=exp(-d_time[tind*(MAX_CLUSTERS + ADD_CLUSTERS)+i]*(para.DS_r-1)/(para.DS_r)/pow(10,DS[(yy_tt-1)*200*20+(xx_tt-1)*20+zz_tt-1]));
    	Pow_FPGA_duct[tind][i]=exp(-d_time_duct[tind*(MAX_CLUSTERS + ADD_CLUSTERS)+i]*(para.DS_r-1)/(para.DS_r)/pow(10,DS[(yy_tt-1)*200*20+(xx_tt-1)*20+zz_tt-1]));
    	}//
    }
}//计算路径衰减
chdbg("path power loop done");
chdbg("H normal CORDIC begin");
float philast[220][10];
int cols=40;
for (int time_idx = 0; time_idx < t_num_points-1; time_idx++) {
	cto = 0;
	for(int jo=0;jo<Nc[time_idx];jo++)
	{
		if(jo==0)
		{
			cto=cto+1;
		}
		else if(new_InitPhi[time_idx][jo*10]==0){
		}
		else {

			for (int cnt_array=0;cnt_array<10;cnt_array++)
			{
				iniphi[cto][cnt_array]=new_InitPhi[time_idx][jo*10+cnt_array];
			}
			cto++;
		}//把零散的相位变为挨着的，下面同
	}
	pto=0;

	for (int po=0;po<Nc[time_idx];po++)
	{
		if(po==0)
		{
			pto=pto+1;
		}
		else if(P1[time_idx][po]==0){
		}
		else {
			p1[pto]=P1[time_idx][po];
			pto=pto+1;
		}
	}
    int32_t *send_ptr = &val1[time_idx*(MAX_CLUSTERS + ADD_CLUSTERS)];
    sin_cos_64_t *recv_ptr = &val3[time_idx*(MAX_CLUSTERS + ADD_CLUSTERS)];

    for (int c = 0; c < (MAX_CLUSTERS + ADD_CLUSTERS); c++) {

        	//延时tau
        float tau = d_time[time_idx * (MAX_CLUSTERS + ADD_CLUSTERS) + c];

        	//计算phase
        float theta = tau * (2.0 * M_PI * para.fc);
        for(int i=0;i<10;i++){
        	philast[c][i]=iniphi[c][i]+theta;
        	send_ptr[i] = radian_to_fix32_29(philast[c][i]);//每个散射体有10个路径，所以要计算每条路径的相位，然后H就是这10条路径的叠加
        	if(time_idx==2&&c<40){
        		//printf("iniphi[%d][%d]=%f\n",c,i,iniphi[c][i]);
        		//printf("philast[%d][%d]=%f\n",c,i,philast[c][i]);
        	}
        }

    Xil_DCacheFlushRange((UINTPTR)send_ptr, 10 * sizeof(int32_t));
    Xil_DCacheFlushRange((UINTPTR)recv_ptr, 10 * sizeof(sin_cos_64_t));
    Xil_DCacheInvalidateRange((UINTPTR)recv_ptr, cols * sizeof(sin_cos_64_t));

    int  status = XAxiDma_SimpleTransfer(
        &AxiDma, (UINTPTR)recv_ptr, 10 * sizeof(sin_cos_64_t), XAXIDMA_DEVICE_TO_DMA);
    if (status != XST_SUCCESS) return XST_FAILURE;

    status = XAxiDma_SimpleTransfer(
        &AxiDma, (UINTPTR)send_ptr, 10 * sizeof(int32_t), XAXIDMA_DMA_TO_DEVICE);
    if (status != XST_SUCCESS) return XST_FAILURE;
    if (wait_dma_idle(&AxiDma, XAXIDMA_DEVICE_TO_DMA, "CORDIC S2MM") != XST_SUCCESS) return XST_FAILURE;
    if (wait_dma_idle(&AxiDma, XAXIDMA_DMA_TO_DEVICE, "CORDIC MM2S") != XST_SUCCESS) return XST_FAILURE;

    	for(int j=0;j<10;j++){
        H_FPGA[time_idx][c].real += fix32_30_to_float(recv_ptr[j].cos_fix);
        H_FPGA[time_idx][c].image += fix32_30_to_float(recv_ptr[j].sin_fix);
    	}
    	if(time_idx==2&&c<40){
		//printf("cos[%d][%d]=%f\n",time_idx,c,H_FPGA[time_idx][c].real);
    	}
    	H_FPGA[time_idx][c].real =sqrt(Pow_FPGA[time_idx][c]*p1[c])*H_FPGA[time_idx][c].real ;
    	H_FPGA[time_idx][c].image=sqrt(Pow_FPGA[time_idx][c]*p1[c])*H_FPGA[time_idx][c].image;


    }



}
//波导簇H计算
chdbg("H normal CORDIC done");
chdbg("H duct CORDIC begin");
float philast_duct[220][10];
for (int time_idx = 0; time_idx < t_num_points-1; time_idx++) {
	cto_duct = 0;
	for(int jo=0;jo<Nc1[time_idx];jo++)
	{
		if(jo==0)
		{
			cto_duct=cto_duct+1;
		}
		else if(new_InitPhi_duct[time_idx][jo*10]==0){
		}
		else {

			for (int cnt_array=0;cnt_array<10;cnt_array++)
			{
				iniphi_duct[cto_duct][cnt_array]=new_InitPhi_duct[time_idx][jo*10+cnt_array];
			}
			cto_duct++;
		}//把零散的相位变为挨着的，下面同
	}
	pto_duct=0;

	for (int po=0;po<Nc1[time_idx];po++)
	{
		if(po==0)
		{

			pto_duct=pto_duct+1;
		}
		else if(P1_duct[time_idx][po]==0){
		}
		else {
			p1_duct[pto_duct]=P1_duct[time_idx][po];
			pto_duct=pto_duct+1;
		}
	}
    int32_t *send_ptr = &val1[time_idx*(MAX_CLUSTERS + ADD_CLUSTERS)];
    sin_cos_64_t *recv_ptr = &val3[time_idx*(MAX_CLUSTERS + ADD_CLUSTERS)];

    for (int c = 0; c < (MAX_CLUSTERS + ADD_CLUSTERS); c++) {

        	//延时tau
        float tau = d_time_duct[time_idx * (MAX_CLUSTERS + ADD_CLUSTERS) + c];

        	//计算phase
        float theta = tau * (2.0 * M_PI * para.fc);
        for(int i=0;i<10;i++){
        	philast_duct[c][i]=iniphi_duct[c][i]+theta;
        	send_ptr[i] = radian_to_fix32_29(philast_duct[c][i]);//每个散射体有10个路径，所以要计算每条路径的相位，然后H就是这10条路径的叠加
        	if(time_idx==2&&c<40){
        		//printf("iniphi[%d][%d]=%f\n",c,i,iniphi[c][i]);
        		//printf("philast[%d][%d]=%f\n",c,i,philast[c][i]);
        	}
        }

    Xil_DCacheFlushRange((UINTPTR)send_ptr, 10 * sizeof(int32_t));
    Xil_DCacheFlushRange((UINTPTR)recv_ptr, 10 * sizeof(sin_cos_64_t));
    Xil_DCacheInvalidateRange((UINTPTR)recv_ptr, cols * sizeof(sin_cos_64_t));

    int  status = XAxiDma_SimpleTransfer(
        &AxiDma, (UINTPTR)recv_ptr, 10 * sizeof(sin_cos_64_t), XAXIDMA_DEVICE_TO_DMA);
    if (status != XST_SUCCESS) return XST_FAILURE;

    status = XAxiDma_SimpleTransfer(
        &AxiDma, (UINTPTR)send_ptr, 10 * sizeof(int32_t), XAXIDMA_DMA_TO_DEVICE);
    if (status != XST_SUCCESS) return XST_FAILURE;
    if (wait_dma_idle(&AxiDma, XAXIDMA_DEVICE_TO_DMA, "CORDIC duct S2MM") != XST_SUCCESS) return XST_FAILURE;
    if (wait_dma_idle(&AxiDma, XAXIDMA_DMA_TO_DEVICE, "CORDIC duct MM2S") != XST_SUCCESS) return XST_FAILURE;

    	for(int j=0;j<10;j++){
        H_FPGA_duct[time_idx][c].real += fix32_30_to_float(recv_ptr[j].cos_fix);
        H_FPGA_duct[time_idx][c].image += fix32_30_to_float(recv_ptr[j].sin_fix);
    	}
    	if(time_idx==2&&c<40){
		//printf("cos[%d][%d]=%f\n",time_idx,c,H_FPGA[time_idx][c].real);
    	}
    	H_FPGA_duct[time_idx][c].real =sqrt(Pow_FPGA_duct[time_idx][c]*p1_duct[c])*H_FPGA_duct[time_idx][c].real ;
    	H_FPGA_duct[time_idx][c].image=sqrt(Pow_FPGA_duct[time_idx][c]*p1_duct[c])*H_FPGA_duct[time_idx][c].image;


    }



}

chdbg("H duct CORDIC done");
chdbg("H normalize begin");
/*
 * The preceding response-generation loops intentionally stop at
 * t_num_points - 1.  The original code normalized one extra, ungenerated BSS
 * row, producing 0/sqrt(0) NaNs in the last snapshot.  Normalize only rows
 * that actually contain generated scattered paths.
 */
for(int tind = 0; tind < t_num_points-1;tind++) {
    eth_poll_periodic();
	float mean_h=0;
    	float mean_h_duct=0;
    	int x_t = 0, y_t = 0, z_t = 0;
    	float h_t_track_tind[3] = { t_track[3*tind], t_track[3*tind + 1], t_track[3*tind + 2] };
    	x_t = ceil(h_t_track_tind[0] / para.D_g);
    	y_t = ceil(h_t_track_tind[1] / para.D_g);
    	z_t = ceil(h_t_track_tind[2] / para.delet_altitude);
        float K = K_ricean_lin[(y_t-1)*200*20+ (x_t-1)*20+ (z_t-1)];
        for (int j=1 ;j<(MAX_CLUSTERS + ADD_CLUSTERS);j++){
        	mean_h +=complex_mod(H_FPGA[tind][j]);//累了，先写到这了，要把H归一化，
        	mean_h_duct +=complex_mod(H_FPGA_duct[tind][j]);

        }
        //printf("mean_h=%f\n",sqrt(mean_h));
//        printf("sqrt(1/(1+K))=%f\n",sqrt(1/(1+K)));
        //printf("K=%f\n",K);
        for (int c=1;c<(MAX_CLUSTERS + ADD_CLUSTERS);c++){
            /*
             * A birth/death realization may contain no scattered cluster in
             * one family.  Its physically meaningful contribution is zero;
             * dividing the all-zero row by sqrt(0) only manufactures NaNs.
             */
            if (isfinite(mean_h) && mean_h > 0.0f &&
                isfinite(K) && K >= 0.0f) {
                H_FPGA[tind][c]=complex_mul_x(
                    complex_mul_x(H_FPGA[tind][c],sqrt(1/(1+K))),
                    1/sqrt(mean_h));
            } else {
                H_FPGA[tind][c].real = 0.0f;
                H_FPGA[tind][c].image = 0.0f;
            }
            if (isfinite(mean_h_duct) && mean_h_duct > 0.0f &&
                isfinite(K) && K >= 0.0f) {
                H_FPGA_duct[tind][c]=complex_mul_x(
                    complex_mul_x(H_FPGA_duct[tind][c],sqrt(1/(1+K))),
                    1/sqrt(mean_h_duct));
            } else {
                H_FPGA_duct[tind][c].real = 0.0f;
                H_FPGA_duct[tind][c].image = 0.0f;
            }
        }
    }


chdbg("H normalize done");
for (int tind = 0; tind < t_num_points-1;tind++) {
    eth_poll_periodic();
		complex Hlos;
        	int x_t = 0, y_t = 0, z_t = 0;
        	float h_t_track_tind[3] = { t_track[3*tind], t_track[3*tind + 1], t_track[3*tind + 2] };
        	x_t = ceil(h_t_track_tind[0] / para.D_g);
        	y_t = ceil(h_t_track_tind[1] / para.D_g);
        	z_t = ceil(h_t_track_tind[2] / para.delet_altitude);
        	Hlos.real = cos(2*pi*para.fc*(Dlos[tind]/para.c));
        	Hlos.image=sin(2*pi*para.fc*(Dlos[tind]/para.c));
            float K = K_ricean_lin[(y_t-1)*200*20+ (x_t-1)*20+ (z_t-1)];
            H_FPGA[tind][0]=complex_mul_x(Hlos,sqrt(K/(1+K)));//这里是直射路径的幅值
           // printf("H_los[%d]=%f\n",tind,cos(2*pi*para.fc*(Dlos[tind]/para.c)));
    }
for (int t=0;t<t_num_points;t++){
	for (int c=0;c<220;c++){
        if (t == t_num_points - 1) {
            /*
             * The model evolves 40 intervals from 41 track points.  The
             * MATLAB host's HClean/DClean golden result represents the final
             * endpoint as an empty row; do that explicitly instead of
             * exporting the original ungenerated/NaN row.
             */
            H[t][c].real = 0.0f;
            H[t][c].image = 0.0f;
            g_D[t][c] = 0.0f;
            continue;
        }
		if(c<39){
			H[t][c]=H_FPGA[t][c];
			g_D[t][c]=d_time [t*(MAX_CLUSTERS + ADD_CLUSTERS)+c];
		}
		else
		{
			H[t][c]=H_FPGA_duct[t][c-39];
			g_D[t][c]=d_time_duct [t*(MAX_CLUSTERS + ADD_CLUSTERS)+c-39];
		}

	}
}
chdbg("cluster scene build begin");
for (int c = 0; c < TOTAL_CLUSTERS; ++c) {
    cluster_scene_fixed_center(new_ini_pos_t, new_ini_pos_r,
                               new_azimuthT, new_elevationT, new_rT,
                               new_azimuthR, new_elevationR, new_rR, c,
                               &g_cluster_centers_normal[c * 3],
                               &g_cluster_centers_normal[c * 3 + 1],
                               &g_cluster_centers_normal[c * 3 + 2]);
    cluster_scene_fixed_center(new_ini_pos_t_duct, new_ini_pos_r_duct,
                               new_azimuthT_duct, new_elevationT_duct, new_rT_duct,
                               new_azimuthR_duct, new_elevationR_duct, new_rR_duct, c,
                               &g_cluster_centers_duct[c * 3],
                               &g_cluster_centers_duct[c * 3 + 1],
                               &g_cluster_centers_duct[c * 3 + 2]);
}
build_cluster_scene_payload(t_track, r_track, He, t_num_points, num_col,
                            Nc, Nc1, &P1[0][0], &P1_duct[0][0],
                            d_time, d_time_duct,
                            g_cluster_centers_normal, g_cluster_centers_duct,
                            para.r_samp_rate);
eth_bulk_set_cluster_scene(g_cluster_scene_payload,
                           g_cluster_scene_payload_len,
                           g_cluster_scene_snapshots,
                           g_cluster_scene_records);
chdbg("cluster scene build done");
chdbg("ETH channel data register begin");
    eth_bulk_set_channel_data((const eth_complex_t *)H, &g_D[0][0], t_num_points, num_col, 220);
    chdbg("ETH channel data register done");
    output->h = (struct channel_complex_f32 *)&H[0][0];
    output->delay_seconds = &g_D[0][0];
    output->cluster_scene = g_cluster_scene_payload;
    output->cluster_scene_bytes = g_cluster_scene_payload_len;
    output->cluster_scene_snapshots =
        (uint32_t)g_cluster_scene_snapshots;
    output->cluster_scene_records =
        (uint32_t)g_cluster_scene_records;
    output->snapshots = (uint32_t)t_num_points;
    output->paths = (uint32_t)num_col;
    output->row_stride = 220u;
    output->source = CHANNEL_MODEL_SOURCE_ARM;
    return 0;

#if 0
    /* Original interactive UART/PL-convolution shell, retained for reference. */
    printf("MAIN_LOOP_READY\n");
fflush(stdout);
    char cmd;
    while (1) {
        //为了方便控制接收，所以我这里弄了个接收字符来控制打印
        eth_bulk_poll();
        if (!uart_try_getchar(&cmd)) {
            continue;
        }
        if (cmd == '1') {

            printf("H_real\n");
            for (int i = 0; i < t_num_points; i++) {
                for (int j = 0; j <num_col; j++) {
                    printf("H_FPGA[%d][%d]=%f\n", i, j, H[i][j].real);
                }
            }


            printf("H_image\n");
            for (int i = 0; i < t_num_points; i++) {
                for (int j = 0; j <num_col; j++) {
                    printf("H_FPGA[%d][%d]=%f\n", i, j, H[i][j].image);
                }
            }


            printf("delay\n");
            for (int i = 0; i < t_num_points; i++) {
                for (int j = 0; j <num_col; j++) {
//                    printf("Delay_t_permuted[%d][%d]=%.12f\n", i, j,D[i*(MAX_CLUSTERS + ADD_CLUSTERS)+j]);
                	printf("Delay_t_permuted[%d][%d]=%.12f\n", i, j,g_D[i][j]);
                }
            }

            fflush(stdout);
        }
        else if (cmd == '2') {
            // 发送接收端轨迹 R_TRACK
            printf("R_TRACK_START\n");
            for (int i = 0; i < r_num_points; i++) {
                // format: Index X Y Z (0-indexed for MATLAB parsing)
                printf("%d %.6f %.6f %.6f\n", i, r_track[i*3], r_track[i*3+1], r_track[i*3+2]);
            }

            // 发送发送端轨迹 T_TRACK
            printf("T_TRACK_START\n");
            for (int i = 0; i < t_num_points; i++) {
                // format: Index X Y Z (0-indexed for MATLAB parsing)
                printf("%d %.6f %.6f %.6f\n", i, t_track[i*3], t_track[i*3+1], t_track[i*3+2]);
            }

            fflush(stdout);
        }
        else if (cmd == '3') {
            // Convolution-only demo. The demo input is a sampled 2ASK level stream.
            // Use 2*fc as the demo waveform sample rate so delay_seconds can be
            // converted to delay samples on the hardware side.
            run_channel_convolution_demo(H, g_D, t_num_points, num_col, 2.0f * (float)fc, 1);
        }
        else if (cmd == '4') {
            // PL fixed-point convolution verification demo. Command 3 remains the
            // PS floating-point golden reference; command 4 reports PL output and
            // PS/PL error metrics for the same generated 2ASK input.
            run_pl_channel_convolution_demo(H, g_D, t_num_points, num_col, 2.0f * (float)fc, 1);
        }
        else if (cmd == '5') {
            // Minimal PL/DMA smoke test: one path, zero relative delay, H=1+0j.
            // This isolates hardware streaming from the full channel model.
            pl_channel_convolution_selftest();
        }
        else if (cmd == '7') {
            run_channel_convolution_demo(H, g_D, t_num_points, num_col, 2.0f * (float)fc, 0);
        }
        else if (cmd == '8') {
            run_pl_channel_convolution_demo(H, g_D, t_num_points, num_col, 2.0f * (float)fc, 0);
        }
    }
    chdbg("dynamic cluster loop done");


       printf("传输完成。\n");

    cleanup_platform();
    return 0;
#endif
}

