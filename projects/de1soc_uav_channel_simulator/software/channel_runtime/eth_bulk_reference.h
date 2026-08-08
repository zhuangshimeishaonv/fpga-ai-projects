#ifndef ETH_BULK_H
#define ETH_BULK_H

#include <stdint.h>

typedef struct {
    float real;
    float imag;
} eth_complex_t;

#define ETH_CLUSTER_SCENE_MAGIC   0x55534c43u
#define ETH_CLUSTER_SCENE_VERSION 1u

typedef struct __attribute__((packed)) {
    uint32_t magic;
    uint16_t version;
    uint16_t header_bytes;
    uint16_t snapshot_bytes;
    uint16_t record_bytes;
    uint16_t snapshots;
    uint16_t records;
    uint16_t flags;
    uint16_t reserved;
    uint32_t snapshot_offset;
    uint32_t record_offset;
    uint32_t total_bytes;
} eth_cluster_scene_header_t;

typedef struct __attribute__((packed)) {
    uint16_t snapshot;
    uint16_t normal_count;
    uint16_t duct_count;
    uint16_t born_count;
    uint16_t dead_count;
    uint16_t record_start;
    uint16_t record_count;
    uint16_t reserved;
    float tx_x;
    float tx_y;
    float tx_z;
    float rx_x;
    float rx_y;
    float rx_z;
    float sea_h;
    float time_s;
} eth_cluster_scene_snapshot_t;

typedef struct __attribute__((packed)) {
    uint16_t snapshot;
    uint16_t cluster_id;
    uint16_t kind;
    uint16_t state;
    uint16_t path_col;
    uint16_t reserved;
    float x;
    float y;
    float z;
    float power;
    float delay;
} eth_cluster_scene_record_t;

int eth_bulk_init(void);
int eth_platform_bringup(void);
void eth_bulk_poll(void);
void eth_bulk_set_channel_data(const eth_complex_t *h,
                               const float *d,
                               int snapshots,
                               int paths,
                               int row_stride);
void eth_bulk_set_ps_conv(const eth_complex_t *y, int y_len);
void eth_bulk_set_pl_conv(const eth_complex_t *y, int y_len);
void eth_bulk_set_cluster_scene(const uint8_t *scene_bytes,
                                uint32_t scene_len,
                                int snapshots,
                                int records);

#endif
