#include <common.h>
#include <blk.h>
#include <mmc.h>
#include <dwmmc.h>

/*
 * DE1-SoC bare-metal UDP whole-TF flasher.
 *
 * Stage0 has already configured the HPS clocks, EMAC1 RGMII pin mux, resets
 * and DDR.  This program runs from DDR with MMU and caches disabled, so the
 * Cortex-A9 and the DesignWare GMAC DMA observe the same descriptor/buffer
 * contents without cache maintenance.
 */

#define MAC_BASE             0xff702000u
#define DMA_BASE             (MAC_BASE + 0x1000u)
#define MAILBOX              0xffd08094u
#define PHY_ADDR             1u

#define RX_DESC_BASE         0x0f000000u
#define TX_DESC_BASE         0x0f001000u
#define RX_BUFFER_BASE       0x0f010000u
#define TX_BUFFER_BASE       0x0f020000u
#define DESC_COUNT           8u
#define BUFFER_SIZE          2048u

#define BOARD_IP             0xc0a80103u /* 192.168.1.3 */
#define LOADER_PORT          4510u

#define TF_IMAGE_ADDRESS     0x10000000u
#define TF_IMAGE_BYTES       0x10000000u
#define TF_SECTOR_BYTES      512u
#define TF_IMAGE_SECTORS     (TF_IMAGE_BYTES / TF_SECTOR_BYTES)
#define TF_IO_BLOCKS         2048u
#define TF_VERIFY_ADDRESS    0x08000000u
#define TF_REPORT_ADDRESS    0x00102000u
#define TF_REPORT_MAGIC      0x54465231u /* "TFR1" */

#define STATUS_BOOT          0x4e455430u /* NET0 */
#define STATUS_LINK          0x4e455431u /* NET1 */
#define STATUS_READY         0x4e455432u /* NET2 */
#define STATUS_RX            0x4e455433u /* NET3 */
#define STATUS_DONE          0x4e455434u /* NET4 */
#define STATUS_ERROR         0x4e455445u /* NETE */
#define STATUS_MMC_READY     0x54464d30u /* TFM0 */
#define STATUS_MMC_INIT      0x54464930u /* TFI0 */
#define STATUS_FLASH_WRITE   0x54465731u /* TFW1 */
#define STATUS_FLASH_VERIFY  0x54465632u /* TFV2 */
#define STATUS_FLASH_PASS    0x54465033u /* TFP3 */

#define DMA_OWN              (1u << 31)
#define TX_LAST              (1u << 29)
#define TX_FIRST             (1u << 28)
#define TX_CHAIN             (1u << 20)
#define RX_ERROR             (1u << 15)
#define RX_FIRST             (1u << 9)
#define RX_LAST              (1u << 8)
#define RX_CHAIN             (1u << 14)

#define FLAG_START           0x0001u
#define FLAG_FINISH          0x0002u
#define FLAG_EXEC            0x0004u

#define ACK_OK               0u
#define ACK_BAD_PACKET       1u
#define ACK_BAD_RANGE        2u
#define ACK_BAD_OFFSET       3u
#define ACK_BAD_CRC          4u
#define ACK_NOT_READY        5u
#define ACK_FLASH_FAILED     6u
#define ACK_VERIFY_FAILED    7u

struct dma_desc {
    volatile uint32_t status;
    volatile uint32_t control;
    volatile uint32_t address;
    volatile uint32_t next;
};

static volatile uint32_t *const mailbox = (volatile uint32_t *)MAILBOX;
static volatile struct dma_desc *const rx_desc =
    (volatile struct dma_desc *)RX_DESC_BASE;
static volatile struct dma_desc *const tx_desc =
    (volatile struct dma_desc *)TX_DESC_BASE;
static uint32_t rx_index;
static uint32_t tx_index;
static const uint8_t board_mac[6] = { 0x02, 0x44, 0x45, 0x31, 0x53, 0x01 };

static uint32_t active_session;
static uint32_t active_destination;
static uint32_t active_total;
static uint32_t active_received;
static uint32_t active_crc;
static uint32_t active;
static struct blk_desc *tf_block;
static uint32_t flash_detail;
static volatile uint32_t *const tf_report =
    (volatile uint32_t *)TF_REPORT_ADDRESS;

static inline uint32_t read32(uint32_t address)
{
    return *(volatile uint32_t *)(uintptr_t)address;
}

static inline void write32(uint32_t address, uint32_t value)
{
    *(volatile uint32_t *)(uintptr_t)address = value;
}

static inline void io_barrier(void)
{
    __asm__ volatile("dsb sy" ::: "memory");
}

static uint16_t get_be16(const uint8_t *p)
{
    const volatile uint8_t *bytes = p;
    return (uint16_t)(((uint16_t)bytes[0] << 8) | bytes[1]);
}

static uint32_t get_be32(const uint8_t *p)
{
    const volatile uint8_t *bytes = p;
    return ((uint32_t)bytes[0] << 24) | ((uint32_t)bytes[1] << 16)
         | ((uint32_t)bytes[2] << 8) | bytes[3];
}

static void put_be16(uint8_t *p, uint16_t value)
{
    volatile uint8_t *bytes = p;
    bytes[0] = (uint8_t)(value >> 8);
    bytes[1] = (uint8_t)value;
}

static void put_be32(uint8_t *p, uint32_t value)
{
    volatile uint8_t *bytes = p;
    bytes[0] = (uint8_t)(value >> 24);
    bytes[1] = (uint8_t)(value >> 16);
    bytes[2] = (uint8_t)(value >> 8);
    bytes[3] = (uint8_t)value;
}

static void copy_bytes(uint8_t *destination, const uint8_t *source,
                       uint32_t length)
{
    while (length-- != 0u) {
        *destination++ = *source++;
    }
}

static uint32_t crc32_update(uint32_t crc, const uint8_t *data,
                             uint32_t length)
{
    uint32_t i;

    while (length-- != 0u) {
        crc ^= *data++;
        for (i = 0; i < 8u; ++i) {
            uint32_t mask = 0u - (crc & 1u);
            crc = (crc >> 1) ^ (0xedb88320u & mask);
        }
    }
    return crc;
}

static uint16_t ipv4_checksum(const uint8_t *header, uint32_t length)
{
    uint32_t sum = 0;

    while (length > 1u) {
        sum += get_be16(header);
        header += 2;
        length -= 2;
    }
    if (length != 0u) {
        sum += (uint16_t)((uint16_t)header[0] << 8);
    }
    while ((sum >> 16) != 0u) {
        sum = (sum & 0xffffu) + (sum >> 16);
    }
    return (uint16_t)~sum;
}

static int destination_allowed(uint32_t destination, uint32_t total)
{
    return destination == TF_IMAGE_ADDRESS && total == TF_IMAGE_BYTES;
}

static int tf_card_init(void)
{
    struct mmc *mmc;
    struct dwmci_host *host;
    int ret;

    mailbox[0] = STATUS_MMC_INIT;
    mailbox[1] = 1u;
    mailbox[2] = 0u;
    ret = mmc_initialize(NULL);
    if (ret != 0) {
        flash_detail = 0x10000000u | (uint32_t)(-ret & 0xffff);
        return -1;
    }
    mailbox[1] = 2u;
    mmc = find_mmc_device(0);
    if (mmc == NULL) {
        flash_detail = 0x10010000u;
        return -1;
    }

    /*
     * In the warm-attach path U-Boot may already have initialized the card.
     * Do not force that live session back to the 400 kHz identification
     * clock: mmc_init() returns immediately when has_init is set and would
     * otherwise leave all whole-card I/O running at 400 kHz.
     *
     * A genuinely uninitialized JTAG entry still needs the DesignWare
     * software clock cache invalidated before card identification.
     */
    mailbox[1] = 3u;
    host = (struct dwmci_host *)mmc->priv;
    if (host == NULL) {
        flash_detail = 0x10018000u;
        return -1;
    }
    if (!mmc->has_init) {
        mailbox[1] = 4u;
        host->clock = 0u;
        ret = mmc_set_clock(mmc, mmc->cfg->f_min, MMC_CLK_ENABLE);
        if (ret != 0) {
            flash_detail = 0x10018000u | (uint32_t)(-ret & 0x7fff);
            return -1;
        }
    }

    mailbox[1] = 5u;
    ret = mmc_init(mmc);
    if (ret != 0) {
        flash_detail = 0x10020000u | (uint32_t)(-ret & 0xffff);
        return -1;
    }
    mailbox[1] = 6u;
    ret = mmc_set_clock(mmc,
                        mmc->tran_speed != 0u
                            ? mmc->tran_speed : mmc->cfg->f_max,
                        MMC_CLK_ENABLE);
    if (ret != 0) {
        flash_detail = 0x10028000u | (uint32_t)(-ret & 0x7fff);
        return -1;
    }
    mailbox[1] = 7u;
    tf_block = mmc_get_blk_desc(mmc);
    if (tf_block == NULL || tf_block->blksz != TF_SECTOR_BYTES
        || tf_block->lba < TF_IMAGE_SECTORS) {
        flash_detail = tf_block == NULL ? 0x10030000u
                     : (uint32_t)tf_block->blksz;
        return -1;
    }
    tf_report[0] = TF_REPORT_MAGIC;
    tf_report[1] = STATUS_MMC_READY;
    tf_report[2] = (uint32_t)tf_block->lba;
    tf_report[3] = (uint32_t)tf_block->blksz;
    tf_report[4] = 0u;
    tf_report[5] = TF_IMAGE_SECTORS;
    tf_report[6] = 0u;
    tf_report[7] = 0u;
    mailbox[0] = STATUS_MMC_READY;
    mailbox[1] = (uint32_t)tf_block->lba;
    mailbox[2] = (uint32_t)tf_block->blksz;
    return 0;
}

static int tf_flash_and_verify(uint32_t expected_crc)
{
    const uint8_t *image = (const uint8_t *)(uintptr_t)TF_IMAGE_ADDRESS;
    uint8_t *verify = (uint8_t *)(uintptr_t)TF_VERIFY_ADDRESS;
    uint32_t readback_crc = 0xffffffffu;
    uint32_t block;

    for (block = 0; block < TF_IMAGE_SECTORS; block += TF_IO_BLOCKS) {
        uint32_t count = TF_IMAGE_SECTORS - block;

        if (count > TF_IO_BLOCKS)
            count = TF_IO_BLOCKS;
        if (blk_dwrite(tf_block, block, count,
                       image + block * TF_SECTOR_BYTES) != count) {
            flash_detail = block;
            return -1;
        }
        mailbox[0] = STATUS_FLASH_WRITE;
        mailbox[1] = block + count;
        mailbox[2] = TF_IMAGE_SECTORS;
        tf_report[1] = STATUS_FLASH_WRITE;
        tf_report[4] = block + count;
    }

    for (block = 0; block < TF_IMAGE_SECTORS; block += TF_IO_BLOCKS) {
        uint32_t count = TF_IMAGE_SECTORS - block;
        uint32_t bytes;
        uint32_t i;

        if (count > TF_IO_BLOCKS)
            count = TF_IO_BLOCKS;
        if (blk_dread(tf_block, block, count, verify) != count) {
            flash_detail = block;
            return -2;
        }
        bytes = count * TF_SECTOR_BYTES;
        for (i = 0; i < bytes; ++i) {
            if (verify[i] != image[block * TF_SECTOR_BYTES + i]) {
                flash_detail = block * TF_SECTOR_BYTES + i;
                return -2;
            }
        }
        readback_crc = crc32_update(readback_crc, verify, bytes);
        mailbox[0] = STATUS_FLASH_VERIFY;
        mailbox[1] = block + count;
        mailbox[2] = TF_IMAGE_SECTORS;
        tf_report[1] = STATUS_FLASH_VERIFY;
        tf_report[4] = block + count;
    }

    readback_crc ^= 0xffffffffu;
    if (readback_crc != expected_crc) {
        flash_detail = readback_crc;
        return -2;
    }
    mailbox[0] = STATUS_FLASH_PASS;
    mailbox[1] = TF_IMAGE_BYTES;
    mailbox[2] = readback_crc;
    tf_report[1] = STATUS_FLASH_PASS;
    tf_report[4] = TF_IMAGE_SECTORS;
    tf_report[6] = 0u;
    tf_report[7] = readback_crc;
    return 0;
}

static int mdio_wait(void)
{
    uint32_t timeout = 1000000u;

    while ((read32(MAC_BASE + 0x10u) & 1u) != 0u) {
        if (--timeout == 0u) {
            return -1;
        }
    }
    return 0;
}

static uint16_t mdio_read(uint32_t reg)
{
    if (mdio_wait() != 0) {
        return 0xffffu;
    }
    write32(MAC_BASE + 0x10u,
            (PHY_ADDR << 11) | ((reg & 31u) << 6) | 0x11u);
    if (mdio_wait() != 0) {
        return 0xffffu;
    }
    return (uint16_t)read32(MAC_BASE + 0x14u);
}

static int mdio_write(uint32_t reg, uint16_t value)
{
    if (mdio_wait() != 0) {
        return -1;
    }
    write32(MAC_BASE + 0x14u, value);
    write32(MAC_BASE + 0x10u,
            (PHY_ADDR << 11) | ((reg & 31u) << 6) | 0x13u);
    return mdio_wait();
}

static int ksz9021_extended_write(uint16_t reg, uint16_t value)
{
    if (mdio_write(11u, (uint16_t)(reg | 0x8000u)) != 0) {
        return -1;
    }
    return mdio_write(12u, value);
}

static int configure_phy_skew(void)
{
    /*
     * Exact Terasic DE1-SoC values from the official U-Boot board DTS:
     * RXD[3:0]=420 ps -> 3, TXEN=0, TXC=1860 ps -> 15,
     * RXDV=420 ps -> 3, RXC=1680 ps -> 14. KSZ9021 step is 120 ps.
     */
    if (ksz9021_extended_write(0x105u, 0x3333u) != 0
        || ksz9021_extended_write(0x104u, 0xe3f0u) != 0) {
        return -1;
    }
    return 0;
}

static int wait_for_link(uint32_t *mac_configuration)
{
    uint32_t timeout = 300000000u;
    uint16_t phy_status = 0;

    while (timeout-- != 0u) {
        if ((mdio_read(1u) & 0x0004u) != 0u) {
            phy_status = mdio_read(31u);
            break;
        }
    }
    if ((phy_status & 0x0070u) == 0u) {
        return -1;
    }

    *mac_configuration = (1u << 21) | (1u << 13);
    if ((phy_status & (1u << 6)) == 0u) {
        *mac_configuration |= (1u << 15);
    }
    if ((phy_status & (1u << 5)) != 0u) {
        *mac_configuration |= (1u << 14);
    }
    if ((phy_status & (1u << 3)) != 0u) {
        *mac_configuration |= (1u << 11);
    }
    mailbox[2] = phy_status;
    return 0;
}

static int gmac_init(void)
{
    uint32_t i;
    uint32_t timeout;
    uint32_t configuration;

    write32(DMA_BASE + 0x00u, read32(DMA_BASE + 0x00u) | 1u);
    timeout = 10000000u;
    while ((read32(DMA_BASE + 0x00u) & 1u) != 0u) {
        if (--timeout == 0u) {
            return -1;
        }
    }

    write32(MAC_BASE + 0x40u,
            (uint32_t)board_mac[4] | ((uint32_t)board_mac[5] << 8));
    write32(MAC_BASE + 0x44u,
            (uint32_t)board_mac[0] | ((uint32_t)board_mac[1] << 8)
          | ((uint32_t)board_mac[2] << 16)
          | ((uint32_t)board_mac[3] << 24));
    write32(MAC_BASE + 0x04u, 0u);

    for (i = 0; i < DESC_COUNT; ++i) {
        rx_desc[i].address = RX_BUFFER_BASE + i * BUFFER_SIZE;
        rx_desc[i].next = RX_DESC_BASE
                        + ((i + 1u) % DESC_COUNT) * sizeof(struct dma_desc);
        rx_desc[i].control = RX_CHAIN | 1600u;
        rx_desc[i].status = DMA_OWN;

        tx_desc[i].address = TX_BUFFER_BASE + i * BUFFER_SIZE;
        tx_desc[i].next = TX_DESC_BASE
                        + ((i + 1u) % DESC_COUNT) * sizeof(struct dma_desc);
        tx_desc[i].control = 0u;
        tx_desc[i].status = TX_CHAIN;
    }
    io_barrier();
    write32(DMA_BASE + 0x0cu, RX_DESC_BASE);
    write32(DMA_BASE + 0x10u, TX_DESC_BASE);
    write32(DMA_BASE + 0x00u, (1u << 16) | (3u << 14) | (8u << 8));
    write32(DMA_BASE + 0x18u, (1u << 20) | (1u << 21));

    if (configure_phy_skew() != 0) {
        return -3;
    }
    if (wait_for_link(&configuration) != 0) {
        return -2;
    }
    mailbox[0] = STATUS_LINK;
    write32(MAC_BASE + 0x00u, configuration | (1u << 3) | (1u << 2));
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

    while ((descriptor->status & DMA_OWN) != 0u) {
        if (--timeout == 0u) {
            return -1;
        }
    }
    if (length < 60u) {
        copy_bytes(buffer, frame, length);
        while (length < 60u) {
            buffer[length++] = 0;
        }
    } else {
        copy_bytes(buffer, frame, length);
    }
    descriptor->control = length & 0x1fffu;
    io_barrier();
    descriptor->status = DMA_OWN | TX_CHAIN | TX_FIRST | TX_LAST;
    io_barrier();
    write32(DMA_BASE + 0x04u, 0xffffffffu);
    tx_index = (tx_index + 1u) % DESC_COUNT;
    return 0;
}

static void send_ack(const uint8_t *request, uint32_t session,
                     uint32_t destination, uint32_t next_offset,
                     uint32_t total, uint16_t status, uint16_t flags,
                     uint32_t value)
{
    uint8_t frame[14u + 20u + 8u + 28u];
    uint8_t *ip = frame + 14u;
    uint8_t *udp = ip + 20u;
    uint8_t *ack = udp + 8u;
    uint32_t i;
    uint16_t source_port = get_be16(request + 14u + 20u);
    uint32_t source_ip = get_be32(request + 14u + 12u);

    for (i = 0; i < 6u; ++i) {
        frame[i] = request[6u + i];
        frame[6u + i] = board_mac[i];
    }
    put_be16(frame + 12u, 0x0800u);
    ip[0] = 0x45u;
    ip[1] = 0u;
    put_be16(ip + 2u, 20u + 8u + 28u);
    put_be16(ip + 4u, (uint16_t)active_received);
    put_be16(ip + 6u, 0x4000u);
    ip[8] = 64u;
    ip[9] = 17u;
    put_be16(ip + 10u, 0u);
    put_be32(ip + 12u, BOARD_IP);
    put_be32(ip + 16u, source_ip);
    put_be16(ip + 10u, ipv4_checksum(ip, 20u));

    put_be16(udp, LOADER_PORT);
    put_be16(udp + 2u, source_port);
    put_be16(udp + 4u, 8u + 28u);
    put_be16(udp + 6u, 0u);

    ack[0] = 'D'; ack[1] = 'W'; ack[2] = 'A'; ack[3] = '1';
    put_be32(ack + 4u, session);
    put_be32(ack + 8u, destination);
    put_be32(ack + 12u, next_offset);
    put_be32(ack + 16u, total);
    put_be16(ack + 20u, status);
    put_be16(ack + 22u, flags);
    put_be32(ack + 24u, value);
    (void)gmac_send(frame, sizeof(frame));
}

static void process_udp(uint8_t *frame, uint32_t frame_length)
{
    uint8_t *ip;
    uint8_t *udp;
    uint8_t *payload;
    uint32_t ip_length;
    uint32_t udp_length;
    uint32_t payload_length;
    uint32_t session;
    uint32_t destination;
    uint32_t offset;
    uint32_t total;
    uint32_t chunk_crc;
    uint16_t chunk_length;
    uint16_t flags;
    uint16_t status = ACK_OK;
    uint32_t value = 0u;

    if (frame_length < 14u + 20u + 8u + 28u
        || get_be16(frame + 12u) != 0x0800u) {
        return;
    }
    ip = frame + 14u;
    ip_length = (uint32_t)(ip[0] & 15u) * 4u;
    if ((ip[0] >> 4) != 4u || ip_length < 20u || ip[9] != 17u
        || frame_length < 14u + ip_length + 8u + 28u) {
        return;
    }
    udp = ip + ip_length;
    udp_length = get_be16(udp + 4u);
    if (get_be16(udp + 2u) != LOADER_PORT || udp_length < 36u
        || 14u + ip_length + udp_length > frame_length) {
        return;
    }
    payload = udp + 8u;
    payload_length = udp_length - 8u;
    if (payload[0] != 'D' || payload[1] != 'W'
        || payload[2] != 'L' || payload[3] != '1') {
        return;
    }

    session = get_be32(payload + 4u);
    destination = get_be32(payload + 8u);
    offset = get_be32(payload + 12u);
    total = get_be32(payload + 16u);
    chunk_length = get_be16(payload + 20u);
    flags = get_be16(payload + 22u);
    chunk_crc = get_be32(payload + 24u);

    if ((uint32_t)chunk_length + 28u != payload_length) {
        status = ACK_BAD_PACKET;
    } else if (!destination_allowed(destination, total)) {
        status = ACK_BAD_RANGE;
    } else if ((flags & FLAG_START) != 0u) {
        active_session = session;
        active_destination = destination;
        active_total = total;
        active_received = 0u;
        active_crc = 0xffffffffu;
        active = 1u;
    }

    if (status == ACK_OK
        && (!active || session != active_session
            || destination != active_destination || total != active_total)) {
        status = ACK_NOT_READY;
    }
    if (status == ACK_OK && offset > active_received) {
        status = ACK_BAD_OFFSET;
    }
    if (status == ACK_OK && offset == active_received && chunk_length != 0u) {
        if (offset + chunk_length > total
            || (crc32_update(0xffffffffu, payload + 28u,
                             chunk_length) ^ 0xffffffffu) != chunk_crc) {
            status = ACK_BAD_CRC;
        } else {
            copy_bytes((uint8_t *)(uintptr_t)(destination + offset),
                       payload + 28u, chunk_length);
            active_crc = crc32_update(active_crc, payload + 28u,
                                      chunk_length);
            active_received += chunk_length;
            mailbox[0] = STATUS_RX;
            mailbox[1] = active_received;
        }
    }
    if (status == ACK_OK && (flags & FLAG_FINISH) != 0u) {
        value = active_crc ^ 0xffffffffu;
        if (active_received != total || value != chunk_crc) {
            status = ACK_BAD_CRC;
        } else {
            int flash_status = tf_flash_and_verify(value);

            if (flash_status == -1) {
                tf_report[1] = STATUS_ERROR;
                tf_report[6] = flash_detail;
                status = ACK_FLASH_FAILED;
                value = flash_detail;
            } else if (flash_status == -2) {
                tf_report[1] = STATUS_ERROR;
                tf_report[6] = flash_detail;
                status = ACK_VERIFY_FAILED;
                value = flash_detail;
            } else {
                mailbox[0] = STATUS_DONE;
                mailbox[1] = active_received;
                mailbox[2] = value;
            }
        }
    }

    send_ack(frame, session, destination, active_received, total,
             status, flags, value);

    if (status == ACK_OK && (flags & (FLAG_FINISH | FLAG_EXEC))
        == (FLAG_FINISH | FLAG_EXEC)) {
        void (*entry)(void) = (void (*)(void))(uintptr_t)destination;
        io_barrier();
        entry();
    }
}

void tf_flasher_main(void)
{
    mailbox[0] = STATUS_BOOT;
    mailbox[1] = read32(MAC_BASE + 0x20u);
    mailbox[2] = 0u;

    if (tf_card_init() != 0) {
        tf_report[0] = TF_REPORT_MAGIC;
        tf_report[1] = STATUS_ERROR;
        tf_report[6] = flash_detail;
        mailbox[0] = STATUS_ERROR;
        mailbox[1] = 2u;
        mailbox[2] = flash_detail;
        for (;;) {
            __asm__ volatile("wfi");
        }
    }
    if (gmac_init() != 0) {
        mailbox[0] = STATUS_ERROR;
        mailbox[1] = 1u;
        for (;;) {
            __asm__ volatile("wfi");
        }
    }
    mailbox[0] = STATUS_READY;
    mailbox[1] = BOARD_IP;

    for (;;) {
        volatile struct dma_desc *descriptor = &rx_desc[rx_index];
        uint32_t descriptor_status = descriptor->status;

        if ((descriptor_status & DMA_OWN) == 0u) {
            uint32_t length = (descriptor_status >> 16) & 0x3fffu;
            uint8_t *frame = (uint8_t *)(uintptr_t)descriptor->address;

            if ((descriptor_status & RX_ERROR) == 0u
                && (descriptor_status & (RX_FIRST | RX_LAST))
                   == (RX_FIRST | RX_LAST)
                && length >= 4u) {
                process_udp(frame, length);
            }
            io_barrier();
            descriptor->status = DMA_OWN;
            io_barrier();
            rx_index = (rx_index + 1u) % DESC_COUNT;
            write32(DMA_BASE + 0x08u, 0xffffffffu);
        }
    }
}
