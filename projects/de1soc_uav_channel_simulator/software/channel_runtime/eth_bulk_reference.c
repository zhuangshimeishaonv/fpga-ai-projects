#include "eth_bulk.h"

#include <stdio.h>
#include <string.h>

#include "lwip/init.h"
#include "lwip/ip_addr.h"
#include "lwip/pbuf.h"
#include "lwip/tcp.h"
#include "lwip/udp.h"
#include "netif/xadapter.h"
#include "platform.h"
#include "platform_config.h"
#include "sleep.h"
#include "xil_printf.h"

#define ETH_BULK_PORT 5005
#define ETH_BULK_MAGIC 0x43485445u
#define ETH_BULK_VERSION 1u
#define ETH_BULK_HEADER_LEN 32u
#define ETH_BULK_MAX_PAYLOAD 1400u
#define ETH_BULK_CONV_MAX_PAYLOAD 512u
#define ETH_BULK_CONV_START_DELAY_US 250000u
#define ETH_BULK_CONV_PACKET_DELAY_US 1000u

#define ETH_BULK_TYPE_META 1u
#define ETH_BULK_TYPE_H 2u
#define ETH_BULK_TYPE_D 3u
#define ETH_BULK_TYPE_PS_CONV 4u
#define ETH_BULK_TYPE_PL_CONV 5u
#define ETH_BULK_TYPE_CLUSTER_SCENE 6u
#define ETH_BULK_TYPE_ERROR 0xeeeeu

void tcp_fasttmr(void);
void tcp_slowtmr(void);
extern volatile int TcpFastTmrFlag;
extern volatile int TcpSlowTmrFlag;

static struct netif g_netif;
struct netif *echo_netif;
static struct udp_pcb *g_pcb;
static uint32_t g_session = 1u;
static int g_platform_ready;

static const eth_complex_t *g_h;
static const float *g_d;
static int g_snapshots;
static int g_paths;
static int g_row_stride;
static const eth_complex_t *g_ps_y;
static int g_ps_y_len;
static const eth_complex_t *g_pl_y;
static int g_pl_y_len;
static const uint8_t *g_cluster_scene;
static uint32_t g_cluster_scene_len;
static int g_cluster_scene_snapshots;
static int g_cluster_scene_records;

static void print_ip(const char *msg, const ip_addr_t *ip)
{
    xil_printf("%s%d.%d.%d.%d\r\n", msg,
               ip4_addr1(ip), ip4_addr2(ip), ip4_addr3(ip), ip4_addr4(ip));
}

static void put_u16(unsigned char *p, uint16_t v)
{
    p[0] = (unsigned char)(v & 0xffu);
    p[1] = (unsigned char)((v >> 8) & 0xffu);
}

static void put_u32(unsigned char *p, uint32_t v)
{
    p[0] = (unsigned char)(v & 0xffu);
    p[1] = (unsigned char)((v >> 8) & 0xffu);
    p[2] = (unsigned char)((v >> 16) & 0xffu);
    p[3] = (unsigned char)((v >> 24) & 0xffu);
}

static uint32_t crc32_update(uint32_t crc, const unsigned char *data, uint32_t len)
{
    crc = ~crc;
    for (uint32_t i = 0; i < len; i++) {
        crc ^= data[i];
        for (int bit = 0; bit < 8; bit++) {
            uint32_t mask = 0u - (crc & 1u);
            crc = (crc >> 1) ^ (0xedb88320u & mask);
        }
    }
    return ~crc;
}

static void write_header(unsigned char *p,
                         uint16_t type,
                         uint16_t flags,
                         uint32_t session,
                         uint16_t seq,
                         uint16_t total_packets,
                         uint32_t byte_offset,
                         uint16_t payload_len,
                         uint32_t crc32)
{
    put_u32(p + 0, ETH_BULK_MAGIC);
    put_u16(p + 4, ETH_BULK_VERSION);
    put_u16(p + 6, type);
    put_u16(p + 8, flags);
    put_u16(p + 10, ETH_BULK_HEADER_LEN);
    put_u32(p + 12, session);
    put_u16(p + 16, seq);
    put_u16(p + 18, total_packets);
    put_u32(p + 20, byte_offset);
    put_u16(p + 24, payload_len);
    put_u16(p + 26, 0);
    put_u32(p + 28, crc32);
}

static void send_error(const ip_addr_t *addr, u16_t port, const char *msg)
{
    uint16_t len = (uint16_t)strlen(msg);
    struct pbuf *p = pbuf_alloc(PBUF_TRANSPORT, ETH_BULK_HEADER_LEN + len, PBUF_RAM);
    if (p == NULL) {
        return;
    }
    unsigned char *buf = (unsigned char *)p->payload;
    memcpy(buf + ETH_BULK_HEADER_LEN, msg, len);
    write_header(buf, ETH_BULK_TYPE_ERROR, 0, g_session++, 0, 1, 0, len,
                 crc32_update(0, buf + ETH_BULK_HEADER_LEN, len));
    udp_sendto(g_pcb, p, addr, port);
    pbuf_free(p);
}

static uint32_t fill_h_chunk(unsigned char *out, uint32_t offset, uint32_t len)
{
    uint32_t written = 0;
    while (written < len) {
        uint32_t byte_index = offset + written;
        uint32_t float_index = byte_index / 4u;
        uint32_t float_byte = byte_index & 3u;
        uint32_t pair_index = float_index / 2u;
        int is_imag = (float_index & 1u) != 0u;
        int row = (int)(pair_index / (uint32_t)g_paths);
        int col = (int)(pair_index % (uint32_t)g_paths);
        float value = 0.0f;
        unsigned char tmp[4];

        if (row < g_snapshots && col < g_paths) {
            const eth_complex_t *h = &g_h[row * g_row_stride + col];
            value = is_imag ? h->imag : h->real;
        }
        memcpy(tmp, &value, sizeof(tmp));
        out[written++] = tmp[float_byte];
    }
    return written;
}

static uint32_t fill_d_chunk(unsigned char *out, uint32_t offset, uint32_t len)
{
    uint32_t written = 0;
    while (written < len) {
        uint32_t byte_index = offset + written;
        uint32_t float_index = byte_index / 4u;
        uint32_t float_byte = byte_index & 3u;
        int row = (int)(float_index / (uint32_t)g_paths);
        int col = (int)(float_index % (uint32_t)g_paths);
        float value = 0.0f;
        unsigned char tmp[4];

        if (row < g_snapshots && col < g_paths) {
            value = g_d[row * g_row_stride + col];
        }
        memcpy(tmp, &value, sizeof(tmp));
        out[written++] = tmp[float_byte];
    }
    return written;
}

static uint32_t fill_complex_linear_chunk(const eth_complex_t *src,
                                          int count,
                                          unsigned char *out,
                                          uint32_t offset,
                                          uint32_t len)
{
    uint32_t written = 0;
    while (written < len) {
        uint32_t byte_index = offset + written;
        uint32_t float_index = byte_index / 4u;
        uint32_t float_byte = byte_index & 3u;
        uint32_t sample = float_index / 2u;
        int is_imag = (float_index & 1u) != 0u;
        float value = 0.0f;
        unsigned char tmp[4];

        if (sample < (uint32_t)count) {
            value = is_imag ? src[sample].imag : src[sample].real;
        }
        memcpy(tmp, &value, sizeof(tmp));
        out[written++] = tmp[float_byte];
    }
    return written;
}

static void send_bulk(uint16_t type, const ip_addr_t *addr, u16_t port)
{
    uint32_t total_bytes = 0;
    uint16_t total_packets;
    uint32_t session = g_session++;
    uint16_t max_payload = ETH_BULK_MAX_PAYLOAD;
    int is_conv = 0;

    if (type == ETH_BULK_TYPE_H) {
        if (g_h == NULL || g_snapshots <= 0 || g_paths <= 0) {
            send_error(addr, port, "H_NOT_READY");
            return;
        }
        total_bytes = (uint32_t)g_snapshots * (uint32_t)g_paths * 2u * 4u;
    } else if (type == ETH_BULK_TYPE_D) {
        if (g_d == NULL || g_snapshots <= 0 || g_paths <= 0) {
            send_error(addr, port, "D_NOT_READY");
            return;
        }
        total_bytes = (uint32_t)g_snapshots * (uint32_t)g_paths * 4u;
    } else if (type == ETH_BULK_TYPE_PS_CONV) {
        if (g_ps_y == NULL || g_ps_y_len <= 0) {
            send_error(addr, port, "PS_CONV_NOT_READY");
            return;
        }
        total_bytes = (uint32_t)g_ps_y_len * 2u * 4u;
        is_conv = 1;
    } else if (type == ETH_BULK_TYPE_PL_CONV) {
        if (g_pl_y == NULL || g_pl_y_len <= 0) {
            send_error(addr, port, "PL_CONV_NOT_READY");
            return;
        }
        total_bytes = (uint32_t)g_pl_y_len * 2u * 4u;
        is_conv = 1;
    } else if (type == ETH_BULK_TYPE_CLUSTER_SCENE) {
        if (g_cluster_scene == NULL || g_cluster_scene_len == 0u) {
            send_error(addr, port, "CLUSTER_SCENE_NOT_READY");
            return;
        }
        total_bytes = g_cluster_scene_len;
    } else {
        send_error(addr, port, "UNKNOWN_BULK_TYPE");
        return;
    }

    if (is_conv) {
        max_payload = ETH_BULK_CONV_MAX_PAYLOAD;
    }

    total_packets = (uint16_t)((total_bytes + max_payload - 1u) / max_payload);
    xil_printf("ETH bulk send begin type=%d session=%lu bytes=%lu packets=%u payload=%u\r\n",
               type, (unsigned long)session, (unsigned long)total_bytes,
               total_packets, max_payload);
    if (is_conv) {
        usleep(ETH_BULK_CONV_START_DELAY_US);
    }
    for (uint32_t packet = 0; packet < (uint32_t)total_packets; packet++) {
        uint32_t offset = packet * (uint32_t)max_payload;
        uint32_t remaining = total_bytes - offset;
        uint16_t seq = (uint16_t)packet;
        uint32_t payload_len32 = remaining;
        uint16_t payload_len;
        struct pbuf *p;
        unsigned char *buf;

        if (payload_len32 > (uint32_t)max_payload) {
            payload_len32 = (uint32_t)max_payload;
        }
        payload_len = (uint16_t)payload_len32;
        p = pbuf_alloc(PBUF_TRANSPORT, ETH_BULK_HEADER_LEN + payload_len, PBUF_RAM);
        if (p == NULL) {
            xil_printf("ETH bulk pbuf_alloc failed seq=%d len=%d\r\n", seq, payload_len);
            return;
        }
        buf = (unsigned char *)p->payload;
        if (type == ETH_BULK_TYPE_H) {
            fill_h_chunk(buf + ETH_BULK_HEADER_LEN, offset, payload_len);
        } else if (type == ETH_BULK_TYPE_D) {
            fill_d_chunk(buf + ETH_BULK_HEADER_LEN, offset, payload_len);
        } else if (type == ETH_BULK_TYPE_PS_CONV) {
            fill_complex_linear_chunk(g_ps_y, g_ps_y_len, buf + ETH_BULK_HEADER_LEN, offset, payload_len);
        } else if (type == ETH_BULK_TYPE_PL_CONV) {
            fill_complex_linear_chunk(g_pl_y, g_pl_y_len, buf + ETH_BULK_HEADER_LEN, offset, payload_len);
        } else {
            memcpy(buf + ETH_BULK_HEADER_LEN, g_cluster_scene + offset, payload_len);
        }
        write_header(buf, type, 0, session, seq, total_packets, offset, payload_len,
                     crc32_update(0, buf + ETH_BULK_HEADER_LEN, payload_len));
        udp_sendto(g_pcb, p, addr, port);
        pbuf_free(p);
        if (is_conv) {
            usleep(ETH_BULK_CONV_PACKET_DELAY_US);
        } else if (((packet + 1u) & 0x7u) == 0u) {
            usleep(1000);
        }
    }
    xil_printf("ETH bulk sent type=%d session=%lu bytes=%lu packets=%u\r\n",
               type, (unsigned long)session, (unsigned long)total_bytes, total_packets);
}

static void send_meta(const ip_addr_t *addr, u16_t port)
{
    char meta[384];
    int len;
    if (g_h == NULL || g_d == NULL || g_snapshots <= 0 || g_paths <= 0) {
        send_error(addr, port, "NO_CHANNEL_DATA");
        return;
    }
    len = snprintf(meta, sizeof(meta),
                       "snapshots=%d paths=%d row_stride=%d h_bytes=%lu d_bytes=%lu ps_conv_len=%d pl_conv_len=%d cluster_scene_bytes=%lu cluster_snapshots=%d cluster_records=%d",
                       g_snapshots, g_paths, g_row_stride,
                       (unsigned long)((g_snapshots > 0 && g_paths > 0) ? g_snapshots * g_paths * 8u : 0u),
                       (unsigned long)((g_snapshots > 0 && g_paths > 0) ? g_snapshots * g_paths * 4u : 0u),
                       g_ps_y_len, g_pl_y_len,
                       (unsigned long)g_cluster_scene_len,
                       g_cluster_scene_snapshots,
                       g_cluster_scene_records);
    struct pbuf *p;
    unsigned char *buf;
    if (len < 0) {
        return;
    }
    if (len > (int)sizeof(meta)) {
        len = sizeof(meta);
    }
    p = pbuf_alloc(PBUF_TRANSPORT, ETH_BULK_HEADER_LEN + (uint16_t)len, PBUF_RAM);
    if (p == NULL) {
        return;
    }
    buf = (unsigned char *)p->payload;
    memcpy(buf + ETH_BULK_HEADER_LEN, meta, (uint16_t)len);
    write_header(buf, ETH_BULK_TYPE_META, 0, g_session++, 0, 1, 0, (uint16_t)len,
                 crc32_update(0, buf + ETH_BULK_HEADER_LEN, (uint16_t)len));
    udp_sendto(g_pcb, p, addr, port);
    pbuf_free(p);
}

static void udp_recv_callback(void *arg, struct udp_pcb *pcb, struct pbuf *p,
                              const ip_addr_t *addr, u16_t port)
{
    char cmd[32];
    uint16_t n;
    (void)arg;
    (void)pcb;

    if (p == NULL) {
        return;
    }
    n = p->tot_len < (sizeof(cmd) - 1u) ? p->tot_len : (sizeof(cmd) - 1u);
    pbuf_copy_partial(p, cmd, n, 0);
    cmd[n] = '\0';

    if (strncmp(cmd, "PING", 4) == 0 || strncmp(cmd, "ECHO", 4) == 0) {
        udp_sendto(g_pcb, p, addr, port);
    } else if (strncmp(cmd, "GET_META", 8) == 0) {
        send_meta(addr, port);
    } else if (strncmp(cmd, "GET_H", 5) == 0) {
        send_bulk(ETH_BULK_TYPE_H, addr, port);
    } else if (strncmp(cmd, "GET_D", 5) == 0) {
        send_bulk(ETH_BULK_TYPE_D, addr, port);
    } else if (strncmp(cmd, "GET_PS_CONV", 11) == 0) {
        send_bulk(ETH_BULK_TYPE_PS_CONV, addr, port);
    } else if (strncmp(cmd, "GET_PL_CONV", 11) == 0) {
        send_bulk(ETH_BULK_TYPE_PL_CONV, addr, port);
    } else if (strncmp(cmd, "GET_CLUSTER_SCENE", 17) == 0) {
        send_bulk(ETH_BULK_TYPE_CLUSTER_SCENE, addr, port);
    } else {
        send_error(addr, port, "UNKNOWN_CMD");
    }
    pbuf_free(p);
}

int eth_platform_bringup(void)
{
    ip_addr_t ipaddr;
    ip_addr_t netmask;
    ip_addr_t gw;
    unsigned char mac[] = {0x02, 0x00, 0x00, 0x00, 0x10, 0x02};
    err_t err;

    echo_netif = &g_netif;
    IP4_ADDR(&ipaddr, 192, 168, 10, 2);
    IP4_ADDR(&netmask, 255, 255, 255, 0);
    IP4_ADDR(&gw, 192, 168, 10, 1);

    xil_printf("\r\nPS_GEM_RGMII_BOOT_OK\r\n");
    xil_printf("\r\n----- AX7Z100 PS GEM RGMII UDP bulk/echo -----\r\n");
    xil_printf("FPGA/PS IP: 192.168.10.2, UDP port: %d\r\n", ETH_BULK_PORT);
    xil_printf("PC direct IP should be 192.168.10.1/24\r\n");
    xil_printf("ETH lwip_init begin\r\n");
    lwip_init();
    xil_printf("ETH xemac_add begin base=0x%08x\r\n", PLATFORM_EMAC_BASEADDR);
    if (!xemac_add(echo_netif, &ipaddr, &netmask, &gw, mac, PLATFORM_EMAC_BASEADDR)) {
        xil_printf("ETH xemac_add failed base=0x%08x\r\n", PLATFORM_EMAC_BASEADDR);
        return -1;
    }
    netif_set_default(echo_netif);
    platform_enable_interrupts();
    netif_set_up(echo_netif);
    print_ip("Board IP: ", &ipaddr);
    print_ip("Netmask : ", &netmask);
    print_ip("Gateway : ", &gw);
    g_platform_ready = 1;
    return 0;
}

int eth_bulk_init(void)
{
    err_t err;
    if (!g_platform_ready) {
        xil_printf("ETH bulk init skipped: platform not ready\r\n");
        return -4;
    }
    if (g_pcb != NULL) {
        return 0;
    }
    g_pcb = udp_new_ip_type(IPADDR_TYPE_ANY);
    if (g_pcb == NULL) {
        xil_printf("ETH bulk udp_new failed\r\n");
        return -2;
    }
    err = udp_bind(g_pcb, IP_ANY_TYPE, ETH_BULK_PORT);
    if (err != ERR_OK) {
        xil_printf("ETH bulk udp_bind failed err=%d\r\n", err);
        udp_remove(g_pcb);
        g_pcb = NULL;
        return -3;
    }
    udp_recv(g_pcb, udp_recv_callback, NULL);
    xil_printf("UDP echo/bulk server started @ port %d\r\n", ETH_BULK_PORT);
    return 0;
}

void eth_bulk_poll(void)
{
    if (!g_platform_ready || echo_netif == NULL) {
        return;
    }
    if (TcpFastTmrFlag) {
        tcp_fasttmr();
        TcpFastTmrFlag = 0;
    }
    if (TcpSlowTmrFlag) {
        tcp_slowtmr();
        TcpSlowTmrFlag = 0;
    }
    xemacif_input(echo_netif);
}

void eth_bulk_set_channel_data(const eth_complex_t *h,
                               const float *d,
                               int snapshots,
                               int paths,
                               int row_stride)
{
    g_h = h;
    g_d = d;
    g_snapshots = snapshots;
    g_paths = paths;
    g_row_stride = row_stride;
    xil_printf("ETH bulk channel data registered snapshots=%d paths=%d\r\n",
               snapshots, paths);
}

void eth_bulk_set_ps_conv(const eth_complex_t *y, int y_len)
{
    g_ps_y = y;
    g_ps_y_len = y_len;
    xil_printf("ETH bulk PS conv registered len=%d\r\n", y_len);
}

void eth_bulk_set_pl_conv(const eth_complex_t *y, int y_len)
{
    g_pl_y = y;
    g_pl_y_len = y_len;
    xil_printf("ETH bulk PL conv registered len=%d\r\n", y_len);
}

void eth_bulk_set_cluster_scene(const uint8_t *scene_bytes,
                                uint32_t scene_len,
                                int snapshots,
                                int records)
{
    g_cluster_scene = scene_bytes;
    g_cluster_scene_len = scene_len;
    g_cluster_scene_snapshots = snapshots;
    g_cluster_scene_records = records;
    xil_printf("ETH bulk cluster scene registered snapshots=%d records=%d bytes=%lu\r\n",
               snapshots, records, (unsigned long)scene_len);
}
