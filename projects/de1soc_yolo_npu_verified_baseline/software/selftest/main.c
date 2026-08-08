#include <stdint.h>

#define REG32(a) (*(volatile uint32_t *)(uintptr_t)(a))
#define NPU_BASE          0xFF200000u
#define RSTMGR_PERMODRST  0xFFD05014u
#define RSTMGR_BRGMODRST  0xFFD0501Cu
#define L3REGS_REMAP      0xFF800000u
#define NPU_ID            0x4E505531u
#define MAILBOX_PASS      0x4E505550u
#define MAILBOX_FAIL      0x4E505546u

enum {
    R_ID = 0, R_CAPS, R_CONTROL, R_STATUS, R_LENGTH, R_BIAS,
    R_RAW, R_OUTPUT, R_CYCLES, R_JOBS, R_ACT = 16, R_WEIGHT = 32
};

struct report {
    uint32_t magic;
    uint32_t stage;
    uint32_t id;
    uint32_t caps;
    int32_t raw_64;
    int32_t expected_64;
    uint32_t cycles_64;
    int32_t raw_13;
    int32_t relu_13;
    uint32_t cycles_13;
    uint32_t jobs;
    uint32_t status;
};
volatile struct report mailbox __attribute__((section(".mailbox"), used));

static inline void barrier(void) {
    __asm__ volatile ("dsb sy\n\tisb sy" ::: "memory");
}

static void fail(uint32_t stage) {
    mailbox.stage = stage;
    mailbox.status = REG32(NPU_BASE + R_STATUS * 4u);
    mailbox.magic = MAILBOX_FAIL;
    barrier();
    for (;;) __asm__ volatile ("wfi");
}

static uint32_t pack4(int32_t a, int32_t b, int32_t c, int32_t d) {
    return ((uint32_t)(uint8_t)a)
        | ((uint32_t)(uint8_t)b << 8)
        | ((uint32_t)(uint8_t)c << 16)
        | ((uint32_t)(uint8_t)d << 24);
}

static void load_vectors(void) {
    uint32_t word;
    int32_t n;
    for (word = 0; word < 16u; ++word) {
        n = (int32_t)(word * 4u) - 32;
        REG32(NPU_BASE + (R_ACT + word) * 4u) =
            pack4(n, n + 1, n + 2, n + 3);
        REG32(NPU_BASE + (R_WEIGHT + word) * 4u) =
            pack4(-3, 5, -3, 5);
    }
    barrier();
}

static int32_t reference(uint32_t length, int32_t bias) {
    uint32_t i;
    int32_t sum = bias;
    for (i = 0; i < length; ++i) {
        int32_t a = (int32_t)i - 32;
        int32_t w = (i & 1u) ? 5 : -3;
        sum += a * w;
    }
    return sum;
}

static void launch(uint32_t opcode) {
    uint32_t timeout = 100000u;
    REG32(NPU_BASE + R_CONTROL * 4u) = (opcode << 8) | 1u;
    barrier();
    while ((REG32(NPU_BASE + R_STATUS * 4u) & 2u) == 0u) {
        if (--timeout == 0u) fail(0xE001u);
    }
}

int main(void) {
    int32_t expected;

    REG32(RSTMGR_PERMODRST) |= (1u << 6) | (1u << 7);
    REG32(RSTMGR_BRGMODRST) = 0u;
    REG32(L3REGS_REMAP) = 0x19u;
    barrier();

    mailbox.magic = 0;
    mailbox.stage = 1;
    mailbox.id = REG32(NPU_BASE + R_ID * 4u);
    mailbox.caps = REG32(NPU_BASE + R_CAPS * 4u);
    if (mailbox.id != NPU_ID || mailbox.caps != 0x00080040u) fail(0xE002u);

    load_vectors();
    mailbox.stage = 2;
    expected = reference(64u, 17);
    REG32(NPU_BASE + R_LENGTH * 4u) = 64u;
    REG32(NPU_BASE + R_BIAS * 4u) = 17u;
    launch(1u);
    mailbox.raw_64 = (int32_t)REG32(NPU_BASE + R_RAW * 4u);
    mailbox.expected_64 = expected;
    mailbox.cycles_64 = REG32(NPU_BASE + R_CYCLES * 4u);
    if (mailbox.raw_64 != expected || mailbox.cycles_64 != 40u) fail(0xE003u);

    mailbox.stage = 3;
    expected = reference(13u, -10000);
    REG32(NPU_BASE + R_LENGTH * 4u) = 13u;
    REG32(NPU_BASE + R_BIAS * 4u) = (uint32_t)-10000;
    launch(2u);
    mailbox.raw_13 = (int32_t)REG32(NPU_BASE + R_RAW * 4u);
    mailbox.relu_13 = (int32_t)REG32(NPU_BASE + R_OUTPUT * 4u);
    mailbox.cycles_13 = REG32(NPU_BASE + R_CYCLES * 4u);
    mailbox.jobs = REG32(NPU_BASE + R_JOBS * 4u);
    mailbox.status = REG32(NPU_BASE + R_STATUS * 4u);
    if (mailbox.raw_13 != expected || mailbox.relu_13 != 0
            || mailbox.cycles_13 != 10u || mailbox.jobs != 2u) fail(0xE004u);

    mailbox.stage = 4;
    mailbox.magic = MAILBOX_PASS;
    barrier();
    for (;;) __asm__ volatile ("wfi");
}
