#include <stdint.h>
#include <stddef.h>

#include "doomgeneric.h"
#include "doomkeys.h"
#include "i_video.h"

#define CSR_BASE          0xff200000u
#define SYSMGR_MAILBOX    0xffd08094u
#define GLOBAL_TIMER_BASE 0xfffec200u
#define FB0_ADDR          0x20000000u
#define FB1_ADDR          0x20100000u

#define REG_CONTROL       4u
#define REG_FAULT         5u
#define REG_FRONT_BUF    16u
#define REG_FRAME_COUNT  19u
#define REG_INPUT_STATE  52u

#define IN_FORWARD        (1u << 0)
#define IN_BACKWARD       (1u << 1)
#define IN_TURN_LEFT      (1u << 2)
#define IN_TURN_RIGHT     (1u << 3)
#define IN_FIRE           (1u << 4)
#define IN_USE            (1u << 5)

#define L1_SECTION_NORMAL_WBWA  0x00011c0eu
#define L1_SECTION_NORMAL_NC_XN 0x00011c12u
#define L1_SECTION_DEVICE_XN    0x00010c16u

static volatile uint32_t *const csr = (volatile uint32_t *)CSR_BASE;
static volatile uint32_t *const timer =
    (volatile uint32_t *)GLOBAL_TIMER_BASE;
static volatile uint32_t *const mailbox =
    (volatile uint32_t *)SYSMGR_MAILBOX;
static uint32_t l1_table[4096] __attribute__((aligned(16384)));
static uint32_t back_buffer = FB1_ADDR;
static uint32_t frames;
static uint32_t previous_inputs;
static uint32_t pending_inputs;
static uint32_t pending_snapshot;
static int scanout_armed;

static inline void dsb(void)
{
    __asm__ volatile("dsb sy" ::: "memory");
}

static inline void isb(void)
{
    __asm__ volatile("isb sy" ::: "memory");
}

static void enable_memory_system(void)
{
    uint32_t i;
    uint32_t ttbr0;
    uint32_t sctlr;

    for (i = 0; i < 4096u; ++i)
    {
        uint32_t descriptor = (i << 20) | L1_SECTION_DEVICE_XN;

        if (i < 0x400u)
        {
            descriptor = (i << 20) | L1_SECTION_NORMAL_WBWA;
        }
        if (i == (FB0_ADDR >> 20) || i == (FB1_ADDR >> 20))
        {
            descriptor = (i << 20) | L1_SECTION_NORMAL_NC_XN;
        }
        l1_table[i] = descriptor;
    }

    dsb();
    __asm__ volatile(
        "mov r0, #0\n"
        "mcr p15, 0, r0, c7, c5, 0\n"
        "mcr p15, 0, r0, c7, c5, 6\n"
        "mcr p15, 0, r0, c8, c7, 0\n"
        ::: "r0", "memory");
    dsb();
    isb();

    ttbr0 = ((uint32_t)l1_table & 0xffffc000u) | 0x4au;
    __asm__ volatile(
        "mcr p15, 0, %0, c2, c0, 0\n"
        "mov r0, #0\n"
        "mcr p15, 0, r0, c2, c0, 2\n"
        "mov r0, #3\n"
        "mcr p15, 0, r0, c3, c0, 0\n"
        :: "r"(ttbr0) : "r0", "memory");
    dsb();
    isb();

    __asm__ volatile("mrc p15, 0, %0, c1, c0, 0" : "=r"(sctlr));
    sctlr |= (1u << 12) | (1u << 2) | 1u;
    __asm__ volatile("mcr p15, 0, %0, c1, c0, 0"
                     :: "r"(sctlr) : "memory");
    isb();
}

static uint64_t timer_ticks(void)
{
    uint32_t hi0;
    uint32_t lo;
    uint32_t hi1;

    do
    {
        hi0 = timer[1];
        lo = timer[0];
        hi1 = timer[1];
    } while (hi0 != hi1);
    return ((uint64_t)hi1 << 32) | lo;
}

void DG_Init(void)
{
    csr[REG_CONTROL] = 4u;
    timer[2] = 0;
    timer[0] = 0;
    timer[1] = 0;
    timer[2] = 1;
    mailbox[0] = 0x444f4f31u; /* DOO1 */
    mailbox[1] = 0;
    mailbox[2] = 0;
}

void DG_DrawFrame(void)
{
    uint32_t *out = (uint32_t *)(uintptr_t)back_buffer;
    uint32_t sy = 0;
    uint32_t error = 0;
    uint32_t y;

    for (y = 0; y < 480u; ++y)
    {
        const uint8_t *in = DG_ScreenBuffer + sy * 320u;
        uint32_t x;

        for (x = 0; x < 320u; ++x)
        {
            struct color c = colors[in[x]];
            uint32_t pixel = ((uint32_t)(c.r & 0xf8u) << 8)
                           | ((uint32_t)(c.g & 0xfcu) << 3)
                           | ((uint32_t)c.b >> 3);

            *out++ = pixel | (pixel << 16);
        }
        error += 200u;
        if (error >= 480u)
        {
            error -= 480u;
            ++sy;
        }
    }

    dsb();
    csr[REG_FRONT_BUF] = back_buffer;
    if (!scanout_armed)
    {
        csr[REG_CONTROL] = 2u;
        scanout_armed = 1;
    }
    else
    {
        uint32_t frame_before = csr[REG_FRAME_COUNT];
        while (csr[REG_FRAME_COUNT] == frame_before && csr[REG_FAULT] == 0)
        {
        }
    }
    back_buffer = back_buffer == FB0_ADDR ? FB1_ADDR : FB0_ADDR;
    mailbox[1] = ++frames;
    mailbox[2] = csr[REG_FAULT];
}

void DG_SleepMs(uint32_t ms)
{
    uint64_t deadline = timer_ticks() + (uint64_t)ms * 200000u;

    while (timer_ticks() < deadline)
    {
    }
}

uint32_t DG_GetTicksMs(void)
{
    return (uint32_t)(timer_ticks() / 200000u);
}

int DG_GetKey(int *pressed, unsigned char *key)
{
    static const uint32_t masks[6] = {
        IN_FORWARD, IN_BACKWARD, IN_TURN_LEFT,
        IN_TURN_RIGHT, IN_FIRE, IN_USE
    };
    static const unsigned char keys[6] = {
        KEY_UPARROW, KEY_DOWNARROW, KEY_LEFTARROW,
        KEY_RIGHTARROW, KEY_FIRE, KEY_USE
    };
    uint32_t current;
    uint32_t i;

    if (pending_inputs == 0)
    {
        current = csr[REG_INPUT_STATE] & 0x3fu;
        if (current & IN_FIRE)
        {
            current &= ~(IN_FORWARD | IN_BACKWARD);
        }
        if (current & IN_USE)
        {
            current &= ~(IN_TURN_LEFT | IN_TURN_RIGHT);
        }
        pending_inputs = current ^ previous_inputs;
        pending_snapshot = current;
        previous_inputs = current;
    }
    for (i = 0; i < 6u; ++i)
    {
        if (pending_inputs & masks[i])
        {
            pending_inputs &= ~masks[i];
            *pressed = (pending_snapshot & masks[i]) != 0;
            *key = keys[i];
            return 1;
        }
    }
    return 0;
}

void DG_SetWindowTitle(const char *title)
{
    (void)title;
}

void doom_baremetal_main(void)
{
    static char *argv[] = {
        "doom",
        "-iwad", "freedoom1.wad",
        "-warp", "1", "1",
        "-skill", "3",
        "-nosound", "-nomusic", "-nogui",
        "-mb", "24"
    };
    int argc = (int)(sizeof(argv) / sizeof(argv[0]));

    enable_memory_system();
    doomgeneric_Create(argc, argv);
    for (;;)
    {
        doomgeneric_Tick();
    }
}
