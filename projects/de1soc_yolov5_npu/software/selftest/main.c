#include <stdint.h>

#define REG32(a) (*(volatile uint32_t *)(uintptr_t)(a))
#define NPU_BASE          0xFF200000u
#define RSTMGR_PERMODRST  0xFFD05014u
#define RSTMGR_BRGMODRST  0xFFD0501Cu
#define L3REGS_REMAP      0xFF800000u
#define NPU_ID            0x4E505532u
#define NPU_CAPS          0x091D5700u
#define NPU_PEAK_MAC      261u
#define OUTPUT_CHANNELS   29u
#define GROUPS            17u
#define MAILBOX_PASS      0x4E505550u
#define MAILBOX_FAIL      0x4E505546u

enum {
    R_ID = 0x0000, R_CAPS = 0x0001, R_PEAK_MAC = 0x0002,
    R_CONTROL = 0x0004, R_STATUS = 0x0005, R_K_GROUPS = 0x0006,
    R_CYCLES = 0x0007, R_JOBS = 0x0008, R_MACS = 0x0009,
    R_BIAS = 0x0100, R_RESULT = 0x0140,
    R_ACT_LO = 0x0400, R_ACT_MID = 0x0500, R_ACT_HI = 0x0600,
    R_WEIGHT = 0x1000
};

struct report {
    uint32_t magic;
    uint32_t stage;
    uint32_t id;
    uint32_t caps;
    uint32_t peak_mac;
    uint32_t cycles;
    uint32_t macs;
    uint32_t jobs;
    uint32_t status;
    int32_t first_result;
    int32_t first_expected;
    int32_t last_result;
    int32_t last_expected;
    uint32_t checksum_result;
    uint32_t checksum_expected;
    uint32_t relu_zero_count;
};
volatile struct report mailbox __attribute__((section(".mailbox"), used));

static inline uintptr_t npu_addr(uint32_t word) {
    return (uintptr_t)NPU_BASE + ((uintptr_t)word << 2);
}

static inline void barrier(void) {
    __asm__ volatile ("dsb sy\n\tisb sy" ::: "memory");
}

static void fail(uint32_t stage) {
    mailbox.stage = stage;
    mailbox.status = REG32(npu_addr(R_STATUS));
    mailbox.magic = MAILBOX_FAIL;
    barrier();
    for (;;) __asm__ volatile ("wfi");
}

static int32_t activation(uint32_t group, uint32_t lane) {
    return (int32_t)(((group * 9u + lane) * 7u) % 31u) - 15;
}

static int32_t weight(uint32_t channel, uint32_t group, uint32_t lane) {
    return (int32_t)((channel * 11u + lane * 5u + group * 3u) % 15u) - 7;
}

static uint32_t pack4(int32_t a, int32_t b, int32_t c, int32_t d) {
    return ((uint32_t)(uint8_t)a)
        | ((uint32_t)(uint8_t)b << 8)
        | ((uint32_t)(uint8_t)c << 16)
        | ((uint32_t)(uint8_t)d << 24);
}

static uint32_t pack3(int32_t a, int32_t b, int32_t c) {
    return ((uint32_t)(uint8_t)a)
        | ((uint32_t)(uint8_t)b << 8)
        | ((uint32_t)(uint8_t)c << 16);
}

static void load_tile(void) {
    uint32_t group;
    uint32_t channel;
    uint32_t block;

    for (group = 0; group < GROUPS; ++group) {
        REG32(npu_addr(R_ACT_LO + group)) = pack4(
            activation(group, 0), activation(group, 1),
            activation(group, 2), activation(group, 3));
        REG32(npu_addr(R_ACT_MID + group)) = pack4(
            activation(group, 4), activation(group, 5),
            activation(group, 6), activation(group, 7));
        REG32(npu_addr(R_ACT_HI + group)) =
            (uint32_t)(uint8_t)activation(group, 8);

        for (channel = 0; channel < OUTPUT_CHANNELS; ++channel) {
            for (block = 0; block < 3u; ++block) {
                uint32_t lane = block * 3u;
                uint32_t bank = channel * 3u + block;
                REG32(npu_addr(R_WEIGHT + bank * 0x100u + group)) = pack3(
                    weight(channel, group, lane),
                    weight(channel, group, lane + 1u),
                    weight(channel, group, lane + 2u));
            }
        }
    }
    for (channel = 0; channel < OUTPUT_CHANNELS; ++channel)
        REG32(npu_addr(R_BIAS + channel)) = channel - 14u;
    barrier();
}

static int32_t reference(uint32_t channel, uint32_t groups, int32_t bias) {
    uint32_t group;
    uint32_t lane;
    int32_t sum = bias;
    for (group = 0; group < groups; ++group)
        for (lane = 0; lane < 9u; ++lane)
            sum += activation(group, lane) * weight(channel, group, lane);
    return sum;
}

static void launch(uint32_t opcode) {
    uint32_t timeout = 100000u;
    REG32(npu_addr(R_CONTROL)) = (opcode << 8) | 1u;
    barrier();
    while ((REG32(npu_addr(R_STATUS)) & 2u) == 0u)
        if (--timeout == 0u) fail(0xE001u);
}

int main(void) {
    uint32_t channel;
    uint32_t actual_checksum = 0;
    uint32_t expected_checksum = 0;

    REG32(RSTMGR_PERMODRST) |= (1u << 6) | (1u << 7);
    REG32(RSTMGR_BRGMODRST) = 0u;
    REG32(L3REGS_REMAP) = 0x19u;
    barrier();

    mailbox.magic = 0;
    mailbox.stage = 1;
    mailbox.id = REG32(npu_addr(R_ID));
    mailbox.caps = REG32(npu_addr(R_CAPS));
    mailbox.peak_mac = REG32(npu_addr(R_PEAK_MAC));
    if (mailbox.id != NPU_ID || mailbox.caps != NPU_CAPS ||
            mailbox.peak_mac != NPU_PEAK_MAC)
        fail(0xE002u);

    mailbox.stage = 2;
    load_tile();
    REG32(npu_addr(R_K_GROUPS)) = GROUPS;
    launch(1u);

    for (channel = 0; channel < OUTPUT_CHANNELS; ++channel) {
        int32_t actual = (int32_t)REG32(npu_addr(R_RESULT + channel));
        int32_t expected = reference(channel, GROUPS, (int32_t)channel - 14);
        if (channel == 0u) {
            mailbox.first_result = actual;
            mailbox.first_expected = expected;
        }
        if (channel == OUTPUT_CHANNELS - 1u) {
            mailbox.last_result = actual;
            mailbox.last_expected = expected;
        }
        actual_checksum = actual_checksum * 16777619u ^ (uint32_t)actual;
        expected_checksum = expected_checksum * 16777619u ^ (uint32_t)expected;
        if (actual != expected) fail(0xE100u + channel);
    }
    mailbox.cycles = REG32(npu_addr(R_CYCLES));
    mailbox.macs = REG32(npu_addr(R_MACS));
    mailbox.jobs = REG32(npu_addr(R_JOBS));
    mailbox.status = REG32(npu_addr(R_STATUS));
    mailbox.checksum_result = actual_checksum;
    mailbox.checksum_expected = expected_checksum;
    if (mailbox.cycles != GROUPS + 4u ||
            mailbox.macs != GROUPS * NPU_PEAK_MAC ||
            mailbox.jobs != 1u)
        fail(0xE003u);

    mailbox.stage = 3;
    for (channel = 0; channel < OUTPUT_CHANNELS; ++channel)
        REG32(npu_addr(R_BIAS + channel)) = (uint32_t)-1000000;
    REG32(npu_addr(R_K_GROUPS)) = 1u;
    launch(2u);
    mailbox.relu_zero_count = 0u;
    for (channel = 0; channel < OUTPUT_CHANNELS; ++channel)
        if (REG32(npu_addr(R_RESULT + channel)) == 0u)
            ++mailbox.relu_zero_count;
    mailbox.cycles = REG32(npu_addr(R_CYCLES));
    mailbox.jobs = REG32(npu_addr(R_JOBS));
    mailbox.status = REG32(npu_addr(R_STATUS));
    if (mailbox.relu_zero_count != OUTPUT_CHANNELS ||
            mailbox.cycles != 5u || mailbox.jobs != 2u)
        fail(0xE004u);

    mailbox.stage = 4;
    mailbox.magic = MAILBOX_PASS;
    barrier();
    for (;;) __asm__ volatile ("wfi");
}
