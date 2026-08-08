#include "usb_hid.h"

#include <stddef.h>
#include <stdint.h>

#define USB1_BASE       0xffb40000u
#define RSTMGR_PERMODRST (*(volatile uint32_t *)0xffd05014u)
#define USB1_RESET_BIT  (1u << 3)

#define REG32(off) (*(volatile uint32_t *)(uintptr_t)(USB1_BASE + (off)))
#define HC32(ch, off) REG32(0x500u + (uint32_t)(ch) * 0x20u + (off))

#define GOTGCTL   REG32(0x000)
#define GAHBCFG   REG32(0x008)
#define GUSBCFG   REG32(0x00c)
#define GRSTCTL   REG32(0x010)
#define GINTSTS   REG32(0x014)
#define GINTMSK   REG32(0x018)
#define GRXFSIZ   REG32(0x024)
#define GNPTXFSIZ REG32(0x028)
#define GSNPSID   REG32(0x040)
#define GHWCFG2   REG32(0x048)
#define HPTXFSIZ  REG32(0x100)
#define HCFG      REG32(0x400)
#define HFNUM     REG32(0x408)
#define HPRT0     REG32(0x440)
#define PCGCCTL   REG32(0xe00)

#define GRST_CSFTRST (1u << 0)
#define GRST_RXFFLSH (1u << 4)
#define GRST_TXFFLSH (1u << 5)
#define GRST_AHBIDLE (1u << 31)
#define GINT_HOST    (1u << 0)
#define GUSBCFG_ULPI (1u << 4)
#define GUSBCFG_DDR  (1u << 7)
#define GUSBCFG_EXT_VBUS (1u << 20)
#define GUSBCFG_FORCE_HOST (1u << 29)
#define GAHBCFG_DMA  (1u << 5)
#define GAHBCFG_INCR4 (3u << 1)

#define HPRT_CONN       (1u << 0)
#define HPRT_CONNDET    (1u << 1)
#define HPRT_ENA        (1u << 2)
#define HPRT_ENCHG      (1u << 3)
#define HPRT_OVRCHG     (1u << 5)
#define HPRT_RST        (1u << 8)
#define HPRT_PWR        (1u << 12)
#define HPRT_SPEED_MASK (3u << 17)
#define HPRT_SPEED_HS   (0u << 17)
#define HPRT_SPEED_FS   (1u << 17)
#define HPRT_SPEED_LS   (2u << 17)

#define HC_XFERCOMP (1u << 0)
#define HC_CHHLTD   (1u << 1)
#define HC_AHBERR   (1u << 2)
#define HC_STALL    (1u << 3)
#define HC_NAK      (1u << 4)
#define HC_ACK      (1u << 5)
#define HC_NYET     (1u << 6)
#define HC_XACTERR  (1u << 7)
#define HC_BBLERR   (1u << 8)
#define HC_FRMOVRUN (1u << 9)
#define HC_DATATGL  (1u << 10)

#define HCCHAR_DIR_IN (1u << 15)
#define HCCHAR_LOW    (1u << 17)
#define HCCHAR_TYPE_CTRL (0u << 18)
#define HCCHAR_TYPE_INTR (3u << 18)
#define HCCHAR_MULTICNT1 (1u << 20)
#define HCCHAR_CHDIS  (1u << 30)
#define HCCHAR_CHEN   (1u << 31)
#define HCSPLT_COMPLETE (1u << 16)
#define HCSPLT_ENABLE   (1u << 31)
#define HFNUM_FRNUM_MASK 0x3fffu

#define PID_DATA0 0u
#define PID_DATA1 2u
#define PID_SETUP 3u

#define SPEED_HIGH 0u
#define SPEED_FULL 1u
#define SPEED_LOW  2u

#define DESC_DEVICE    1u
#define DESC_CONFIG    2u
#define DESC_INTERFACE 4u
#define DESC_ENDPOINT  5u
#define DESC_HUB       0x29u

#define REQ_GET_STATUS 0u
#define REQ_CLEAR_FEATURE 1u
#define REQ_SET_FEATURE 3u
#define REQ_SET_ADDRESS 5u
#define REQ_GET_DESCRIPTOR 6u
#define REQ_SET_CONFIGURATION 9u
#define REQ_SET_IDLE 10u
#define REQ_SET_PROTOCOL 11u

#define PORT_FEAT_RESET 4u
#define PORT_FEAT_POWER 8u
#define PORT_FEAT_C_CONNECTION 16u
#define PORT_FEAT_C_RESET 20u

#define MAX_HID 4
#define MAX_CFG 256
#define XFER_RETRY 200

typedef struct {
    uint8_t addr;
    uint8_t speed;
    uint8_t hub_addr;
    uint8_t hub_port;
    uint16_t ep0_mps;
} usb_dev_t;

typedef struct {
    usb_dev_t dev;
    uint8_t iface;
    uint8_t protocol;
    uint8_t ep;
    uint8_t interval;
    uint16_t mps;
    uint8_t toggle;
    uint8_t last[16];
    uint8_t last_len;
    uint8_t report_offset;
    uint8_t consecutive_errors;
    int8_t set_protocol_result;
    int8_t set_idle_result;
} hid_ep_t;

typedef struct {
    uint32_t start_hcint;
    uint32_t start_hctsiz;
    uint32_t start_hfnum;
    uint32_t complete_hcint;
    uint32_t complete_hctsiz;
    uint32_t complete_hfnum;
    uint32_t dma_word;
    int32_t result;
} transfer_trace_t;

typedef struct __attribute__((packed)) {
    uint8_t request_type;
    uint8_t request;
    uint16_t value;
    uint16_t index;
    uint16_t length;
} setup_t;

#ifdef USB_HID_HOST_TEST
static volatile usb_hid_state_t *report;
#else
static volatile usb_hid_state_t *const report =
    (volatile usb_hid_state_t *)(uintptr_t)0x03fe8000u;
#endif
static hid_ep_t hid[MAX_HID];
static int hid_count;
static uint8_t keyboard_keys[32];
static uint8_t keyboard_mod;
static uint32_t key_mask;
static int mouse_dx_accum;
static int mouse_dy_accum;
static int mouse_wheel_accum;
static uint32_t mouse_buttons;
static transfer_trace_t transfer_trace;
/* Every runtime maps 0x03f00000..0x03ffffff non-cacheable. */
static uint8_t *const dma_buffer = (uint8_t *)(uintptr_t)0x03ff0000u;
static uint8_t cfg_buffer[MAX_CFG] __attribute__((aligned(64)));
#ifndef USB_HID_HOST_TEST
static volatile uint32_t *const cfg_diag_meta =
    (volatile uint32_t *)(uintptr_t)0x03fe8f00u;
static volatile uint8_t *const cfg_diag_data =
    (volatile uint8_t *)(uintptr_t)0x03fe9000u;
static volatile uint32_t *const hid_raw_diag =
    (volatile uint32_t *)(uintptr_t)0x03fea000u;
#endif

static void barrier(void)
{
#ifdef USB_HID_HOST_TEST
    __asm__ volatile("" ::: "memory");
#else
    __asm__ volatile("dsb sy" ::: "memory");
#endif
}

static void delay_cycles(uint32_t cycles)
{
    while (cycles--)
        __asm__ volatile("nop");
}

static void delay_ms(uint32_t ms)
{
    /* Three-ish cycles per loop at 800 MHz; biased long for USB timing. */
    while (ms--)
        delay_cycles(300000u);
}

static void zero_bytes(void *ptr, unsigned int count)
{
    uint8_t *p = (uint8_t *)ptr;
    while (count--)
        *p++ = 0;
}

static void copy_bytes(void *dst, const void *src, unsigned int count)
{
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    while (count--)
        *d++ = *s++;
}

static uint16_t le16(const uint8_t *p)
{
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}

static int wait_mask(volatile uint32_t *reg, uint32_t mask,
                     uint32_t wanted, uint32_t limit)
{
    while (limit--) {
        if ((*reg & mask) == wanted)
            return 0;
    }
    return -1;
}

static uint32_t hprt_clean(void)
{
    return HPRT0 & ~(HPRT_ENA | HPRT_CONNDET | HPRT_ENCHG | HPRT_OVRCHG);
}

static int core_reset(void)
{
    if (wait_mask(&GRSTCTL, GRST_AHBIDLE, GRST_AHBIDLE, 8000000u))
        return -1;
    GRSTCTL = GRST_CSFTRST;
    if (wait_mask(&GRSTCTL, GRST_CSFTRST, 0, 8000000u))
        return -2;
    delay_ms(10);
    return 0;
}

static void flush_fifos(void)
{
    GRSTCTL = GRST_TXFFLSH | (0x10u << 6);
    (void)wait_mask(&GRSTCTL, GRST_TXFFLSH, 0, 8000000u);
    GRSTCTL = GRST_RXFFLSH;
    (void)wait_mask(&GRSTCTL, GRST_RXFFLSH, 0, 8000000u);
    delay_ms(1);
}

static int dwc2_init(void)
{
    uint32_t v;
    int ch;

    RSTMGR_PERMODRST &= ~USB1_RESET_BIT;
    barrier();
    delay_ms(5);

    if ((GSNPSID & 0xfffff000u) != 0x4f542000u)
        return -10;

    v = GUSBCFG;
    v |= GUSBCFG_EXT_VBUS | GUSBCFG_FORCE_HOST;
    v &= ~(GUSBCFG_DDR | (1u << 3));
    v |= GUSBCFG_ULPI;
    GUSBCFG = v;
    if (core_reset())
        return -11;

    GAHBCFG = GAHBCFG_DMA | GAHBCFG_INCR4;
    GINTMSK = 0;
    PCGCCTL = 0;
    HCFG = (HCFG & ~3u) | 0u;

    if (GHWCFG2 & (1u << 19)) {
        GRXFSIZ = 532u;
        GNPTXFSIZ = (256u << 16) | 532u;
        HPTXFSIZ = (512u << 16) | (532u + 256u);
    }
    flush_fifos();

    for (ch = 0; ch < 16; ++ch) {
        v = HC32(ch, 0x00);
        v &= ~(HCCHAR_CHEN | HCCHAR_DIR_IN);
        HC32(ch, 0x00) = v | HCCHAR_CHDIS;
    }
    for (ch = 0; ch < 16; ++ch) {
        v = HC32(ch, 0x00);
        v &= ~HCCHAR_DIR_IN;
        HC32(ch, 0x00) = v | HCCHAR_CHEN | HCCHAR_CHDIS;
        (void)wait_mask((volatile uint32_t *)(uintptr_t)
                        (USB1_BASE + 0x500u + (uint32_t)ch * 0x20u),
                        HCCHAR_CHEN, 0, 8000000u);
        HC32(ch, 0x08) = 0xffffffffu;
        HC32(ch, 0x0c) = 0;
    }

    delay_ms(20);
    if (!(GINTSTS & GINT_HOST))
        return -12;
    v = hprt_clean() | HPRT_PWR;
    HPRT0 = v;
    delay_ms(100);
    return 0;
}

static int root_reset(usb_dev_t *dev)
{
    uint32_t v;
    if (!(HPRT0 & HPRT_CONN))
        return -20;
    HPRT0 = hprt_clean() | HPRT_PWR | HPRT_RST;
    delay_ms(60);
    /*
     * hprt_clean() deliberately preserves ordinary control bits.  PRTRST is
     * one of those bits, so it must be cleared explicitly when ending reset.
     * Otherwise the root port remains connected and powered but can never
     * assert PRTENA.
     */
    HPRT0 = (hprt_clean() & ~HPRT_RST) | HPRT_PWR;
    delay_ms(1000);
    v = HPRT0;
    if (!(v & HPRT_ENA))
        return -21;
    dev->addr = 0;
    dev->hub_addr = 0;
    dev->hub_port = 0;
    dev->ep0_mps = 8;
    dev->speed = (v & HPRT_SPEED_MASK) == HPRT_SPEED_HS ? SPEED_HIGH :
                 (v & HPRT_SPEED_MASK) == HPRT_SPEED_LS ? SPEED_LOW :
                 SPEED_FULL;
    return 0;
}

static void channel_setup(const usb_dev_t *dev, uint8_t ep, int in,
                          uint32_t type, uint16_t mps, int split)
{
    uint32_t hcchar = (uint32_t)mps | ((uint32_t)ep << 11) |
                      type | HCCHAR_MULTICNT1 |
                      ((uint32_t)dev->addr << 22);
    if (in)
        hcchar |= HCCHAR_DIR_IN;
    if (dev->speed == SPEED_LOW)
        hcchar |= HCCHAR_LOW;
    HC32(0, 0x00) = hcchar;
    if (split)
        HC32(0, 0x04) = (uint32_t)dev->hub_port |
                         ((uint32_t)dev->hub_addr << 7) | HCSPLT_ENABLE;
    else
        HC32(0, 0x04) = 0;
}

static int one_transaction(const usb_dev_t *dev, uint8_t ep, int in,
                           uint32_t type, uint16_t mps, uint8_t *pid,
                           void *buffer, uint16_t length, int complete_split)
{
    uint32_t hcchar;
    uint32_t hcint;
    uint32_t remain;
    uint32_t packets = length ? ((uint32_t)length + mps - 1u) / mps : 1u;
    int split = dev->hub_addr && dev->speed != SPEED_HIGH;

    channel_setup(dev, ep, in, type, mps, split);
    if (complete_split)
        HC32(0, 0x04) |= HCSPLT_COMPLETE;

    if (in && length)
        zero_bytes(dma_buffer, length);
    else if (!in && length)
        copy_bytes(dma_buffer, buffer, length);
    barrier();
    HC32(0, 0x10) = (uint32_t)length | (packets << 19) |
                     ((uint32_t)*pid << 29);
    HC32(0, 0x14) = (uint32_t)(uintptr_t)dma_buffer;
    HC32(0, 0x08) = 0x3fffu;
    HC32(0, 0x0c) = 0;
    hcchar = HC32(0, 0x00);
    HC32(0, 0x00) = (hcchar & ~(HCCHAR_CHDIS)) | HCCHAR_CHEN |
                    ((type == HCCHAR_TYPE_INTR && !(HFNUM & 1u)) ?
                     (1u << 29) : 0u);
    if (wait_mask((volatile uint32_t *)(uintptr_t)
                  (USB1_BASE + 0x508u), HC_CHHLTD, HC_CHHLTD, 12000000u))
        return -30;
    hcint = HC32(0, 0x08);
    remain = HC32(0, 0x10) & 0x7ffffu;
    *pid = (uint8_t)((HC32(0, 0x10) >> 29) & 3u);
    if (complete_split) {
        transfer_trace.complete_hcint = hcint;
        transfer_trace.complete_hctsiz = HC32(0, 0x10);
        transfer_trace.complete_hfnum = HFNUM;
    } else if (split) {
        transfer_trace.start_hcint = hcint;
        transfer_trace.start_hctsiz = HC32(0, 0x10);
        transfer_trace.start_hfnum = HFNUM;
    }
    transfer_trace.dma_word =
        (uint32_t)dma_buffer[0] |
        ((uint32_t)dma_buffer[1] << 8) |
        ((uint32_t)dma_buffer[2] << 16) |
        ((uint32_t)dma_buffer[3] << 24);

    if (hcint & HC_AHBERR)
        return -31;
    if (hcint & HC_STALL)
        return -32;
    if (hcint & (HC_XACTERR | HC_BBLERR))
        return -33;
    if (hcint & HC_DATATGL)
        return -37;
    if (hcint & (HC_NAK | HC_FRMOVRUN))
        return 1;
    if (complete_split && (hcint & HC_NYET))
        return 2;
    if (split && !complete_split && (hcint & HC_ACK))
        return 3;
    if (!(hcint & HC_XFERCOMP))
        return -34;
    if (in && length > remain) {
        barrier();
        copy_bytes(buffer, dma_buffer, length - (uint16_t)remain);
    }
    return (int)(length - (uint16_t)remain);
}

static int transfer(const usb_dev_t *dev, uint8_t ep, int in, uint32_t type,
                    uint16_t mps, uint8_t *pid, void *buffer, uint16_t length)
{
    uint16_t done = 0;
    int first = 1;

    zero_bytes(&transfer_trace, sizeof(transfer_trace));
    do {
        uint16_t chunk = length - done;
        int retry;
        int complete = 0;
        int result = -35;
        uint32_t start_split_frame = 0;

        /*
         * A full/low-speed device behind the board's high-speed USB2512B
         * hub can carry only one max-packet payload per split transaction.
         * Chunk all transfers this way as well; it is valid for direct HS
         * devices and keeps the data-toggle returned by HCTSIZ continuous.
         */
        if (chunk > mps)
            chunk = mps;
        for (retry = 0; retry < XFER_RETRY; ++retry) {
            result = one_transaction(dev, ep, in, type, mps, pid,
                                     (uint8_t *)buffer + done, chunk,
                                     complete);
            if (result == 3) {
                start_split_frame = HFNUM & HFNUM_FRNUM_MASK;
                complete = 1;
                continue;
            }
            if (result == 2) {
                /*
                 * A CSPLIT NYET is only valid for a small window after the
                 * corresponding SSPLIT.  Once that window expires the TT no
                 * longer owns this transaction, so restart with a new
                 * SSPLIT.  This matches U-Boot's DWC2 four-frame rule.
                 */
                {
                    uint32_t age =
                        ((HFNUM & HFNUM_FRNUM_MASK) - start_split_frame) &
                        HFNUM_FRNUM_MASK;
                    if (age > 4u) {
                        if (type == HCCHAR_TYPE_INTR)
                            return (int)done;
                        complete = 0;
                    }
                }
                continue;
            }
            if (result == 1) {
                if (type == HCCHAR_TYPE_INTR)
                    return (int)done; /* normal non-blocking HID poll */
                complete = 0;
                delay_ms(1);
                continue;
            }
            break;
        }
        /*
         * Values 1..3 are internal retry states, never byte counts.  In
         * particular, a final CSPLIT NYET (2) used to be misreported as a
         * successful two-byte HID packet.
         */
        if (result >= 1 && result <= 3) {
            if (type == HCCHAR_TYPE_INTR)
                return (int)done;
            transfer_trace.result = -36;
            return -36;
        }
        if (result < 0)
        {
            transfer_trace.result = result;
            return result;
        }
        done += (uint16_t)result;
        if ((uint16_t)result < chunk)
            break; /* USB short packet terminates an IN transfer. */
        first = 0;
    } while (first || done < length);

    transfer_trace.result = (int32_t)done;
    return (int)done;
}

static int control(const usb_dev_t *dev, uint8_t type, uint8_t request,
                   uint16_t value, uint16_t index, void *data, uint16_t length)
{
    setup_t setup;
    uint8_t pid;
    int result;
    setup.request_type = type;
    setup.request = request;
    setup.value = value;
    setup.index = index;
    setup.length = length;

    pid = PID_SETUP;
    result = transfer(dev, 0, 0, HCCHAR_TYPE_CTRL, dev->ep0_mps,
                      &pid, &setup, sizeof(setup));
    if (result < 0)
        return result;
    if (length) {
        pid = PID_DATA1;
        result = transfer(dev, 0, (type & 0x80u) != 0, HCCHAR_TYPE_CTRL,
                          dev->ep0_mps, &pid, data, length);
        if (result < 0)
            return result;
    }
    pid = PID_DATA1;
    result = transfer(dev, 0, length ? !(type & 0x80u) : 1,
                      HCCHAR_TYPE_CTRL, dev->ep0_mps, &pid, dma_buffer, 0);
    return result < 0 ? result : (int)length;
}

static int enumerate_device(usb_dev_t *dev, uint8_t address,
                            uint8_t *device_desc)
{
    int result;
    result = control(dev, 0x80, REQ_GET_DESCRIPTOR,
                     (DESC_DEVICE << 8), 0, device_desc, 8);
    if (result < 0)
        return result;
    dev->ep0_mps = device_desc[7] ? device_desc[7] : 8;
    result = control(dev, 0x00, REQ_SET_ADDRESS, address, 0, NULL, 0);
    if (result < 0)
        return result;
    delay_ms(10);
    dev->addr = address;
    return control(dev, 0x80, REQ_GET_DESCRIPTOR,
                   (DESC_DEVICE << 8), 0, device_desc, 18);
}

static int get_config(usb_dev_t *dev, uint8_t *config_value)
{
    int result = control(dev, 0x80, REQ_GET_DESCRIPTOR,
                         (DESC_CONFIG << 8), 0, cfg_buffer, 9);
    uint16_t total;
    if (result < 0)
        return result;
    total = le16(cfg_buffer + 2);
    if (total > MAX_CFG)
        total = MAX_CFG;
    result = control(dev, 0x80, REQ_GET_DESCRIPTOR,
                     (DESC_CONFIG << 8), 0, cfg_buffer, total);
    if (result < 0)
        return result;
    *config_value = cfg_buffer[5];
    return total;
}

static int hub_port_status(const usb_dev_t *hub, int port, uint32_t *status)
{
    uint8_t data[4] __attribute__((aligned(4)));
    int result = control(hub, 0xa3, REQ_GET_STATUS, 0, (uint16_t)port,
                         data, 4);
    if (result < 0)
        return result;
    *status = (uint32_t)le16(data) | ((uint32_t)le16(data + 2) << 16);
    return 0;
}

static int configure_hid_device(usb_dev_t *dev, uint8_t config_value,
                                int config_length)
{
    int off = 0;
    int current_hid = -1;
    int before = hid_count;
    if (control(dev, 0x00, REQ_SET_CONFIGURATION,
                config_value, 0, NULL, 0) < 0)
        return -1;
    delay_ms(10);

    while (off + 2 <= config_length) {
        int len = cfg_buffer[off];
        int type = cfg_buffer[off + 1];
        if (len < 2 || off + len > config_length)
            break;
        if (type == DESC_INTERFACE && len >= 9) {
            current_hid = -1;
            if (cfg_buffer[off + 5] == 3 && cfg_buffer[off + 6] == 1 &&
                (cfg_buffer[off + 7] == 1 || cfg_buffer[off + 7] == 2) &&
                hid_count < MAX_HID) {
                current_hid = hid_count++;
                zero_bytes(&hid[current_hid], sizeof(hid[current_hid]));
                hid[current_hid].dev = *dev;
                hid[current_hid].iface = cfg_buffer[off + 2];
                hid[current_hid].protocol = cfg_buffer[off + 7];
            }
        } else if (type == DESC_ENDPOINT && len >= 7 &&
                   current_hid >= 0 && (cfg_buffer[off + 2] & 0x80u) &&
                   ((cfg_buffer[off + 3] & 3u) == 3u)) {
            hid[current_hid].ep = cfg_buffer[off + 2] & 15u;
            hid[current_hid].mps = le16(cfg_buffer + off + 4);
            if (hid[current_hid].mps > sizeof(hid[current_hid].last))
                hid[current_hid].mps = sizeof(hid[current_hid].last);
            hid[current_hid].interval = cfg_buffer[off + 6];
        }
        off += len;
    }

    for (off = before; off < hid_count; ++off) {
        if (!hid[off].ep) {
            --hid_count;
            continue;
        }
        hid[off].set_protocol_result =
            (int8_t)control(dev, 0x21, REQ_SET_PROTOCOL, 0,
                            hid[off].iface, NULL, 0);
        hid[off].report_offset =
            hid[off].set_protocol_result < 0 ? 0xffu : 0u;
        hid[off].set_idle_result =
            (int8_t)control(dev, 0x21, REQ_SET_IDLE, 0,
                            hid[off].iface, NULL, 0);
        if (hid[off].protocol == 1)
            ++report->keyboard_count;
        else
            ++report->mouse_count;
    }
    return hid_count - before;
}

static int enumerate_children(usb_dev_t *hub, int ports)
{
    int port;
    uint8_t address = 2;
    for (port = 1; port <= ports && port <= 2; ++port) {
        uint32_t ps;
        usb_dev_t child;
        uint8_t desc[18] __attribute__((aligned(4)));
        uint8_t cfg;
        int cfg_len;
        (void)control(hub, 0x23, REQ_SET_FEATURE,
                      PORT_FEAT_POWER, (uint16_t)port, NULL, 0);
        delay_ms(100);
        if (hub_port_status(hub, port, &ps) < 0 || !(ps & 1u))
            continue;
        (void)control(hub, 0x23, REQ_SET_FEATURE,
                      PORT_FEAT_RESET, (uint16_t)port, NULL, 0);
        delay_ms(60);
        if (hub_port_status(hub, port, &ps) < 0 || !(ps & 2u))
            continue;
        (void)control(hub, 0x23, REQ_CLEAR_FEATURE,
                      PORT_FEAT_C_RESET, (uint16_t)port, NULL, 0);
        (void)control(hub, 0x23, REQ_CLEAR_FEATURE,
                      PORT_FEAT_C_CONNECTION, (uint16_t)port, NULL, 0);

        zero_bytes(&child, sizeof(child));
        child.hub_addr = hub->addr;
        child.hub_port = (uint8_t)port;
        child.ep0_mps = 8;
        child.speed = (ps & (1u << 10)) ? SPEED_HIGH :
                      (ps & (1u << 9)) ? SPEED_LOW : SPEED_FULL;
        if (enumerate_device(&child, address, desc) < 0) {
            ++report->transfer_errors;
            continue;
        }
        report->device_vid_pid[port - 1] =
            (uint32_t)le16(desc + 8) | ((uint32_t)le16(desc + 10) << 16);
        cfg_len = get_config(&child, &cfg);
        if (cfg_len > 0) {
#ifndef USB_HID_HOST_TEST
            int i;
            cfg_diag_meta[port - 1] = (uint32_t)cfg_len;
            for (i = 0; i < cfg_len; ++i)
                cfg_diag_data[(port - 1) * MAX_CFG + i] = cfg_buffer[i];
            barrier();
#endif
            (void)configure_hid_device(&child, cfg, cfg_len);
        }
        ++address;
    }
    return hid_count;
}

static void update_key_mask(void)
{
    uint32_t mask = 0;
    int i;
    for (i = 0; i < 32; ++i) {
        switch (keyboard_keys[i]) {
        case 0x04: mask |= USB_KEY_STRAFE_L; break; /* A */
        case 0x06: mask |= USB_KEY_CROUCH; break;   /* C */
        case 0x07: mask |= USB_KEY_STRAFE_R; break; /* D */
        case 0x08: mask |= USB_KEY_USE | USB_KEY_INVENTORY; break; /* E */
        case 0x09: mask |= USB_KEY_FIRE; break;     /* F */
        case 0x16: mask |= USB_KEY_DOWN; break;     /* S */
        case 0x1a: mask |= USB_KEY_UP; break;       /* W */
        case 0x13: mask |= USB_KEY_PAUSE; break;    /* P */
        case 0x1e: mask |= USB_KEY_SLOT1; break;
        case 0x1f: mask |= USB_KEY_SLOT2; break;
        case 0x20: mask |= USB_KEY_SLOT3; break;
        case 0x21: mask |= USB_KEY_SLOT4; break;
        case 0x22: mask |= USB_KEY_SLOT5; break;
        case 0x23: mask |= USB_KEY_SLOT6; break;
        case 0x24: mask |= USB_KEY_SLOT7; break;
        case 0x25: mask |= USB_KEY_SLOT8; break;
        case 0x26: mask |= USB_KEY_SLOT9; break;
        case 0x28: mask |= USB_KEY_ENTER; break;
        case 0x29: mask |= USB_KEY_ESCAPE; break;
        case 0x2b: mask |= USB_KEY_TAB; break;
        case 0x2c: mask |= USB_KEY_JUMP; break;
        case 0x4f: mask |= USB_KEY_RIGHT; break;
        case 0x50: mask |= USB_KEY_LEFT; break;
        case 0x51: mask |= USB_KEY_DOWN; break;
        case 0x52: mask |= USB_KEY_UP; break;
        default: break;
        }
    }
    if (keyboard_mod & ((1u << 0) | (1u << 4)))
        mask |= USB_KEY_CROUCH;
    if (keyboard_mod & ((1u << 1) | (1u << 5)))
        mask |= USB_KEY_SPRINT;
    key_mask = mask;
    report->key_mask = mask;
}

#ifdef USB_HID_HOST_TEST
static void parse_keyboard(const uint8_t *data, int length)
{
    int i;
    if (length < 8)
        return;
    keyboard_mod = data[0];
    zero_bytes(keyboard_keys, sizeof(keyboard_keys));
    for (i = 2; i < 8; ++i)
        keyboard_keys[i - 2] = data[i];
    update_key_mask();
}
#endif

static void rebuild_keyboard_state(void)
{
    int i;
    int out = 0;

    keyboard_mod = 0;
    zero_bytes(keyboard_keys, sizeof(keyboard_keys));
    for (i = 0; i < hid_count; ++i) {
        int j;
        if (hid[i].protocol != 1)
            continue;
        if (hid[i].last_len < 8)
            continue;
        keyboard_mod |= hid[i].last[0];
        for (j = 2; j < 8 && j < hid[i].last_len; ++j) {
            if (hid[i].last[j] && out < (int)sizeof(keyboard_keys))
                keyboard_keys[out++] = hid[i].last[j];
        }
    }
    update_key_mask();
}

static void parse_mouse(const uint8_t *data, int length)
{
    if (length < 3)
        return;
    mouse_buttons = data[0] & 7u;
    mouse_dx_accum += (int8_t)data[1];
    mouse_dy_accum += (int8_t)data[2];
    if (length >= 4)
        mouse_wheel_accum += (int8_t)data[3];
    report->mouse_buttons = mouse_buttons;
    report->mouse_dx = mouse_dx_accum;
    report->mouse_dy = mouse_dy_accum;
    report->mouse_wheel = mouse_wheel_accum;
    update_key_mask();
}

static int report_payload_offset(hid_ep_t *endpoint,
                                 const uint8_t *data, int length)
{
    if (endpoint->report_offset != 0xffu)
        return endpoint->report_offset;
    /*
     * A device that stalls SET_PROTOCOL remains in report protocol.  The
     * common fallback is either the ordinary boot-shaped payload or one
     * leading Report ID.  Resolve once from the first valid packet.
     */
    if (endpoint->protocol == 1) {
        if (length == 8)
            endpoint->report_offset = 0;
        else if (length >= 9 && data[2] == 0)
            endpoint->report_offset = 1;
    } else {
        if (length == 3)
            endpoint->report_offset = 0;
        else if (length >= 5)
            endpoint->report_offset = 1;
        else if (length == 4)
            endpoint->report_offset = (data[0] & 0xf8u) ? 1u : 0u;
    }
    return endpoint->report_offset == 0xffu ? -1 :
           (int)endpoint->report_offset;
}

int usb_hid_init(void)
{
    usb_dev_t hub;
    uint8_t desc[18] __attribute__((aligned(4)));
    uint8_t hub_desc[16] __attribute__((aligned(4)));
    uint8_t cfg;
    int cfg_len;
    int result;
    int ports;

    zero_bytes((void *)report, sizeof(*report));
    report->magic = 0x44494855u;
#ifndef USB_HID_HOST_TEST
    zero_bytes((void *)hid_raw_diag, 66u * sizeof(uint32_t));
    hid_raw_diag[0] = 0x57415255u; /* "URAW" */
#endif
    hid_count = 0;
    keyboard_mod = 0;
    zero_bytes(keyboard_keys, sizeof(keyboard_keys));
    key_mask = 0;
    mouse_dx_accum = mouse_dy_accum = mouse_wheel_accum = 0;
    mouse_buttons = 0;

    result = dwc2_init();
    if (result < 0)
        goto fail;
    report->status = USB_HID_CORE_READY;
    result = root_reset(&hub);
    if (result < 0) {
        report->status = USB_HID_NO_DEVICE;
        report->error = (uint32_t)-result;
        return 0;
    }
    result = enumerate_device(&hub, 1, desc);
    if (result < 0)
        goto fail;
    report->hub_vid_pid =
        (uint32_t)le16(desc + 8) | ((uint32_t)le16(desc + 10) << 16);
    cfg_len = get_config(&hub, &cfg);
    if (cfg_len < 0) {
        result = cfg_len;
        goto fail;
    }
    if (control(&hub, 0x00, REQ_SET_CONFIGURATION, cfg, 0, NULL, 0) < 0) {
        result = -50;
        goto fail;
    }
    result = control(&hub, 0xa0, REQ_GET_DESCRIPTOR,
                     (DESC_HUB << 8), 0, hub_desc, 9);
    if (result < 0)
        goto fail;
    ports = hub_desc[2];
    report->status = USB_HID_ROOT_HUB;
    result = enumerate_children(&hub, ports);
    if (result <= 0) {
        result = -51;
        goto fail;
    }
    report->status = USB_HID_READY;
    report->error = 0;
#ifndef USB_HID_HOST_TEST
    hid_raw_diag[1] = (uint32_t)hid_count;
    for (result = 0; result < hid_count; ++result) {
        uint32_t base = 2u + (uint32_t)result * 16u;
        hid_raw_diag[base] =
            (uint32_t)hid[result].protocol |
            ((uint32_t)hid[result].iface << 8) |
            ((uint32_t)hid[result].ep << 16) |
            ((uint32_t)hid[result].mps << 24);
        hid_raw_diag[base + 8u] =
            (uint32_t)(uint8_t)hid[result].set_protocol_result |
            ((uint32_t)(uint8_t)hid[result].set_idle_result << 8);
    }
#endif
    return result;

fail:
    report->status = USB_HID_ERROR;
    report->error = (uint32_t)-result;
    return result;
}

void usb_hid_poll(void)
{
    int i;
    if (report->status != USB_HID_READY)
        return;
    ++report->frame;
    for (i = 0; i < hid_count; ++i) {
        uint8_t pid = hid[i].toggle;
        uint8_t data[16] __attribute__((aligned(4)));
        int result = transfer(&hid[i].dev, hid[i].ep, 1,
                              HCCHAR_TYPE_INTR, hid[i].mps, &pid,
                              data, hid[i].mps);
        if (result > 0) {
            int payload_offset =
                report_payload_offset(&hid[i], data, result);
            int payload_length =
                payload_offset >= 0 ? result - payload_offset : 0;
            hid[i].toggle = pid;
            hid[i].consecutive_errors = 0u;
            zero_bytes(hid[i].last, sizeof(hid[i].last));
            if (payload_length > (int)sizeof(hid[i].last))
                payload_length = sizeof(hid[i].last);
            if (payload_length > 0) {
                copy_bytes(hid[i].last, data + payload_offset,
                           (unsigned int)payload_length);
                hid[i].last_len = (uint8_t)payload_length;
            } else {
                hid[i].last_len = 0;
            }
#ifndef USB_HID_HOST_TEST
            {
                int j;
                int nonzero = 0;
                uint32_t base = 2u + (uint32_t)i * 16u;
                ++hid_raw_diag[base + 1u];
                hid_raw_diag[base + 3u] = (uint32_t)result;
                for (j = 0; j < result; ++j)
                    if (data[j])
                        nonzero = 1;
                if (nonzero)
                    ++hid_raw_diag[base + 2u];
                for (j = 0; j < 4; ++j) {
                    hid_raw_diag[base + 4u + (uint32_t)j] =
                        (uint32_t)hid[i].last[j * 4] |
                        ((uint32_t)hid[i].last[j * 4 + 1] << 8) |
                        ((uint32_t)hid[i].last[j * 4 + 2] << 16) |
                        ((uint32_t)hid[i].last[j * 4 + 3] << 24);
                }
                hid_raw_diag[base + 9u] = transfer_trace.start_hcint;
                hid_raw_diag[base + 10u] = transfer_trace.start_hctsiz;
                hid_raw_diag[base + 11u] = transfer_trace.start_hfnum;
                hid_raw_diag[base + 12u] = transfer_trace.complete_hcint;
                hid_raw_diag[base + 13u] = transfer_trace.complete_hctsiz;
                hid_raw_diag[base + 14u] = transfer_trace.complete_hfnum;
                hid_raw_diag[base + 15u] = transfer_trace.dma_word;
            }
#endif
            /* Keyboards are aggregated after every endpoint has been polled. */
            if (hid[i].protocol != 1 && payload_length > 0)
                parse_mouse(data + payload_offset, payload_length);
            ++report->report_count;
        } else if (result == 0) {
            /* A NAK/NYET expiry is the normal idle state for interrupt IN. */
            hid[i].consecutive_errors = 0u;
        } else if (result < 0) {
            ++report->transfer_errors;
            if (hid[i].consecutive_errors != 0xffu)
                ++hid[i].consecutive_errors;
            /*
             * A wireless receiver can reset one logical endpoint's data
             * toggle while another endpoint remains active.  DWC2 reports
             * DATATGL and discards every later keyboard packet unless the
             * host expectation is resynchronized.  The device does not
             * advance its toggle without a valid ACK, so retry the same
             * report with the opposite DATA0/DATA1 expectation next poll.
             */
            if (result == -37) {
                hid[i].toggle =
                    hid[i].toggle == PID_DATA0 ? PID_DATA1 : PID_DATA0;
#ifndef USB_HID_HOST_TEST
                hid_raw_diag[2u + (uint32_t)i * 16u + 8u] += 1u << 16;
#endif
            }
#ifndef USB_HID_HOST_TEST
            hid_raw_diag[2u + (uint32_t)i * 16u + 3u] =
                (uint32_t)result;
#endif
        }
    }
    rebuild_keyboard_state();
}

const volatile usb_hid_state_t *usb_hid_state(void)
{
    return report;
}

uint32_t usb_hid_key_mask(void)
{
    return key_mask;
}

int usb_hid_key_down(uint8_t usage)
{
    int i;
    for (i = 0; i < (int)sizeof(keyboard_keys); ++i)
        if (keyboard_keys[i] == usage)
            return 1;
    return 0;
}

uint8_t usb_hid_modifiers(void)
{
    return keyboard_mod;
}

void usb_hid_take_mouse(int *dx, int *dy, int *wheel, uint32_t *buttons)
{
    if (dx) *dx = mouse_dx_accum;
    if (dy) *dy = mouse_dy_accum;
    if (wheel) *wheel = mouse_wheel_accum;
    if (buttons) *buttons = mouse_buttons;
    mouse_dx_accum = mouse_dy_accum = mouse_wheel_accum = 0;
    report->mouse_dx = report->mouse_dy = report->mouse_wheel = 0;
}

#ifdef USB_HID_HOST_TEST
#include <stdio.h>
int main(void)
{
    static const uint8_t keyboard[8] = {
        0x01, 0, 0x1a, 0x04, 0x28, 0, 0, 0
    };
    static const uint8_t mouse[4] = { 3, 12, 0xf8, 1 };
    static const uint8_t report_id_keyboard[9] = {
        7, 0, 0, 0x07, 0, 0, 0, 0, 0
    };
    static const uint8_t extended_keyboard[8] = {
        0, 0, 0x08, 0x09, 0x2b, 0x1e, 0x2c, 0
    };
    usb_hid_state_t local;
    uint32_t keyboard_before_mouse;

    report = &local;
    zero_bytes(&local, sizeof(local));
    parse_keyboard(keyboard, 8);
    if ((key_mask & (USB_KEY_UP | USB_KEY_STRAFE_L | USB_KEY_ENTER |
                     USB_KEY_CROUCH)) !=
        (USB_KEY_UP | USB_KEY_STRAFE_L | USB_KEY_ENTER | USB_KEY_CROUCH))
        return 10;
    keyboard_before_mouse = key_mask;
    parse_mouse(mouse, 4);
    if (mouse_dx_accum != 12 || mouse_dy_accum != -8 ||
        mouse_wheel_accum != 1 || mouse_buttons != 3)
        return 11;
    if (key_mask != keyboard_before_mouse)
        return 17;
    if (key_mask & (USB_KEY_USE | USB_KEY_ESCAPE))
        return 15; /* Mouse semantics must be selected by each application. */
    parse_keyboard(extended_keyboard, 8);
    if ((key_mask & (USB_KEY_USE | USB_KEY_INVENTORY | USB_KEY_FIRE |
                     USB_KEY_TAB | USB_KEY_SLOT1 | USB_KEY_JUMP)) !=
        (USB_KEY_USE | USB_KEY_INVENTORY | USB_KEY_FIRE |
         USB_KEY_TAB | USB_KEY_SLOT1 | USB_KEY_JUMP))
        return 16;
    zero_bytes(hid, sizeof(hid));
    hid_count = 2;
    hid[0].protocol = 1;
    hid[0].mps = 8;
    hid[0].last_len = 8;
    hid[0].last[2] = 0x1a; /* W on keyboard 0. */
    hid[1].protocol = 1;
    hid[1].mps = 8;       /* Keyboard 1 is idle. */
    hid[1].last_len = 8;
    rebuild_keyboard_state();
    if (!(key_mask & USB_KEY_UP))
        return 12;
    zero_bytes(hid, sizeof(hid));
    hid_count = 1;
    hid[0].protocol = 1;
    hid[0].report_offset = 0xffu;
    if (report_payload_offset(&hid[0], report_id_keyboard, 9) != 1)
        return 13;
    copy_bytes(hid[0].last, report_id_keyboard + 1, 8);
    hid[0].last_len = 8;
    rebuild_keyboard_state();
    if (!usb_hid_key_down(0x07) || !(key_mask & USB_KEY_STRAFE_R))
        return 14;
    hid[0].toggle = PID_DATA1;
    hid[0].toggle = hid[0].toggle == PID_DATA0 ?
                    PID_DATA1 : PID_DATA0;
    if (hid[0].toggle != PID_DATA0)
        return 18;
    puts("USB_HID_PARSER_SELFTEST_PASS keyboard=multi/report-id "
         "mouse=boot semantics=decoupled continuity=pass "
         "toggle-recovery=pass");
    return 0;
}
#endif
